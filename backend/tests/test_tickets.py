from app.core.security import hash_password
from app.models import Conversation, ConversationStatus, Message, MessageRole, User, UserRole


def _auth(token: str) -> dict:
    return {"Authorization": f"Bearer {token}"}


def _register_customer(client, username: str) -> str:
    resp = client.post(
        "/api/auth/register", json={"username": username, "password": "secret123"}
    )
    assert resp.status_code == 201
    return resp.json()["access_token"]


def _create_agent(db_session, username: str) -> User:
    agent = User(
        username=username,
        hashed_password=hash_password("secret123"),
        role=UserRole.agent,
    )
    db_session.add(agent)
    db_session.commit()
    return agent


def _agent_token(client, username: str) -> str:
    resp = client.post(
        "/api/auth/login", json={"username": username, "password": "secret123"}
    )
    assert resp.status_code == 200
    return resp.json()["access_token"]


def _make_session(client, token: str, industry: str = "hr") -> str:
    resp = client.post(
        "/api/sessions", json={"industry": industry}, headers=_auth(token)
    )
    assert resp.status_code == 201
    return resp.json()["id"]


def test_manual_escalate_creates_ticket(client):
    token = _register_customer(client, "cust1")
    sid = _make_session(client, token)

    resp = client.post(f"/api/sessions/{sid}/escalate", headers=_auth(token))
    assert resp.status_code == 200
    assert resp.json()["ticket_id"]
    assert resp.json()["status"] == "escalated"

    dup = client.post(f"/api/sessions/{sid}/escalate", headers=_auth(token))
    assert dup.status_code == 409


def test_escalate_other_users_session_404(client):
    token_a = _register_customer(client, "cust2")
    token_b = _register_customer(client, "cust3")
    sid = _make_session(client, token_a)
    assert client.post(f"/api/sessions/{sid}/escalate", headers=_auth(token_b)).status_code == 404


def test_agent_claim_unclaim_resolve_close_flow(client, db_session):
    agent = _create_agent(db_session, "agent1")
    token = _register_customer(client, "cust4")
    sid = _make_session(client, token)
    ticket_id = client.post(
        f"/api/sessions/{sid}/escalate", headers=_auth(token)
    ).json()["ticket_id"]
    atoken = _agent_token(client, "agent1")

    queue = client.get("/api/tickets", headers=_auth(atoken))
    assert queue.status_code == 200
    assert any(t["id"] == ticket_id for t in queue.json())

    claimed = client.post(f"/api/tickets/{ticket_id}/claim", headers=_auth(atoken))
    assert claimed.status_code == 200
    assert claimed.json()["status"] == "in_progress"
    assert claimed.json()["assignee_id"] == str(agent.id)

    unclaimed = client.post(f"/api/tickets/{ticket_id}/unclaim", headers=_auth(atoken))
    assert unclaimed.status_code == 200
    assert unclaimed.json()["status"] == "open"
    assert unclaimed.json()["assignee_id"] is None

    client.post(f"/api/tickets/{ticket_id}/claim", headers=_auth(atoken))
    resolved = client.post(
        f"/api/tickets/{ticket_id}/resolve",
        json={"note": "已为客户补发商品"},
        headers=_auth(atoken),
    )
    assert resolved.status_code == 200
    assert resolved.json()["status"] == "resolved"
    assert resolved.json()["resolution_note"] == "已为客户补发商品"

    closed = client.post(f"/api/tickets/{ticket_id}/close", headers=_auth(atoken))
    assert closed.status_code == 200
    assert closed.json()["status"] == "closed"

    detail = client.get(f"/api/sessions/{sid}", headers=_auth(token)).json()
    assert detail["status"] == "closed"


def test_customer_cannot_access_workbench(client):
    token = _register_customer(client, "cust5")
    assert client.get("/api/tickets", headers=_auth(token)).status_code == 403
    assert (
        client.post(
            "/api/tickets/00000000-0000-0000-0000-000000000000/claim",
            headers=_auth(token),
        ).status_code
        == 403
    )


def test_invalid_transition_returns_409(client, db_session):
    _create_agent(db_session, "agent2")
    token = _register_customer(client, "cust6")
    sid = _make_session(client, token)
    ticket_id = client.post(
        f"/api/sessions/{sid}/escalate", headers=_auth(token)
    ).json()["ticket_id"]
    atoken = _agent_token(client, "agent2")

    # 未接单直接 resolve → 403(权限:只能操作自己接的工单)
    resp = client.post(
        f"/api/tickets/{ticket_id}/resolve",
        json={"note": "x"},
        headers=_auth(atoken),
    )
    assert resp.status_code == 403

    # 接单后 resolve → 200;再 resolve → 409(状态机拒绝重复解决)
    client.post(f"/api/tickets/{ticket_id}/claim", headers=_auth(atoken))
    ok = client.post(
        f"/api/tickets/{ticket_id}/resolve",
        json={"note": "x"},
        headers=_auth(atoken),
    )
    assert ok.status_code == 200
    again = client.post(
        f"/api/tickets/{ticket_id}/resolve",
        json={"note": "y"},
        headers=_auth(atoken),
    )
    assert again.status_code == 409


def test_other_agent_cannot_resolve(client, db_session):
    _create_agent(db_session, "agent3")
    _create_agent(db_session, "agent4")
    token = _register_customer(client, "cust7")
    sid = _make_session(client, token)
    ticket_id = client.post(
        f"/api/sessions/{sid}/escalate", headers=_auth(token)
    ).json()["ticket_id"]
    a3 = _agent_token(client, "agent3")
    a4 = _agent_token(client, "agent4")

    client.post(f"/api/tickets/{ticket_id}/claim", headers=_auth(a3))
    resp = client.post(
        f"/api/tickets/{ticket_id}/resolve", json={"note": "x"}, headers=_auth(a4)
    )
    assert resp.status_code == 403


def test_agent_conversation_view(client, db_session):
    _create_agent(db_session, "agent5")
    token = _register_customer(client, "cust8")
    sid = _make_session(client, token)
    # 发投诉消息 → 自动建单,会话 escalated
    client.post(
        f"/api/sessions/{sid}/messages",
        json={"content": "我要投诉发货太慢"},
        headers=_auth(token),
    )
    atoken = _agent_token(client, "agent5")
    queue = client.get("/api/tickets", headers=_auth(atoken)).json()
    ticket_id = next(t["id"] for t in queue if t["category"] == "escalate")

    conv = client.get(f"/api/tickets/{ticket_id}/conversation", headers=_auth(atoken))
    assert conv.status_code == 200
    assert conv.json()["conversation"]["status"] == "escalated"
    assert any(m["content"] == "我要投诉发货太慢" for m in conv.json()["messages"])


def test_auto_escalate_on_complaint(client, db_session):
    """关键词预检命中投诉 → Agent 自动建单(无需 LLM Key)。"""
    _create_agent(db_session, "agent6")
    token = _register_customer(client, "cust9")
    sid = _make_session(client, token, industry="ecommerce")

    resp = client.post(
        f"/api/sessions/{sid}/messages",
        json={"content": "我要投诉,客服一直不理我"},
        headers=_auth(token),
    )
    assert resp.status_code == 201
    msgs = resp.json()
    assert msgs[1]["intent"] == "escalate"

    detail = client.get(f"/api/sessions/{sid}", headers=_auth(token)).json()
    assert detail["status"] == "escalated"

    atoken = _agent_token(client, "agent6")
    queue = client.get("/api/tickets", headers=_auth(atoken)).json()
    assert any(t["category"] == "escalate" for t in queue)