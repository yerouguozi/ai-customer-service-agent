import json

from sqlalchemy import select

from app.core.security import hash_password
from app.models import (
    Conversation,
    EvalResult,
    Message,
    MessageRole,
    Ticket,
    TicketStatus,
    User,
    UserRole,
    utcnow,
)
from app.services.evaluation.metrics import compute_metrics
from app.services.evaluation.offline import run_offline_eval


class FakeEvalLLM:
    """按问题返回固定意图,回答固定文本。"""

    def __init__(self, intents: dict[str, str], answer: str = "好的,已为您处理。"):
        self.intents = intents
        self.answer = answer

    def chat_json(self, prompt):
        line = [l for l in prompt.splitlines() if l.startswith("用户消息: ")][-1]
        question = line.split("用户消息: ", 1)[1].strip()
        return {"intent": self.intents.get(question, "fallback"), "confidence": 0.9}

    def chat(self, prompt):
        return self.answer


def _auth(token: str) -> dict:
    return {"Authorization": f"Bearer {token}"}


def _make_admin(db_session) -> User:
    admin = User(
        username="evaladmin",
        hashed_password=hash_password("secret123"),
        role=UserRole.admin,
    )
    db_session.add(admin)
    db_session.commit()
    return admin


def _admin_token(client) -> str:
    resp = client.post(
        "/api/auth/login", json={"username": "evaladmin", "password": "secret123"}
    )
    return resp.json()["access_token"]


def test_offline_eval_metrics(tmp_path, db_session):
    """定义类预检上线后,"退货政策是什么"确定性路由到 rag_qa,三题全对。"""
    dataset = tmp_path / "mini.jsonl"
    lines = [
        {"question": "你好", "intent": "greet", "keywords": [], "expect_escalation": False},
        {"question": "退货政策是什么", "intent": "rag_qa", "keywords": ["退货"], "expect_escalation": False},
        {"question": "我要投诉", "intent": "escalate", "keywords": [], "expect_escalation": True},
    ]
    dataset.write_text(
        "\n".join(json.dumps(x, ensure_ascii=False) for x in lines), encoding="utf-8"
    )

    fake = FakeEvalLLM(intents={"你好": "greet"}, answer="退货:七天无理由。")
    run = run_offline_eval(db_session, "ecommerce", llm=fake, dataset_path=str(dataset))

    assert run.dataset_size == 3
    assert run.intent_accuracy == 1.0
    assert run.resolution_rate == 1.0
    assert run.escalation_precision == 1.0
    assert run.escalation_recall == 1.0

    result_rows = db_session.scalars(
        select(EvalResult).where(EvalResult.run_id == run.id)
    ).all()
    assert len(result_rows) == 3


def test_rating_endpoint(client):
    resp = client.post(
        "/api/auth/register", json={"username": "rateuser", "password": "secret123"}
    )
    token = resp.json()["access_token"]
    headers = _auth(token)
    sid = client.post("/api/sessions", json={}, headers=headers).json()["id"]
    msgs = client.post(
        f"/api/sessions/{sid}/messages", json={"content": "你好"}, headers=headers
    ).json()
    assistant_id = msgs[1]["id"]

    ok = client.post(
        f"/api/sessions/{sid}/messages/{assistant_id}/rating",
        json={"rating": 1, "resolved": True},
        headers=headers,
    )
    assert ok.status_code == 200
    assert ok.json()["rating"] == 1
    assert ok.json()["resolved"] is True

    user_msg_id = msgs[0]["id"]
    bad = client.post(
        f"/api/sessions/{sid}/messages/{user_msg_id}/rating",
        json={"rating": 1},
        headers=headers,
    )
    assert bad.status_code == 400


def test_rating_requires_owner(client):
    r1 = client.post(
        "/api/auth/register", json={"username": "owner1", "password": "secret123"}
    ).json()["access_token"]
    r2 = client.post(
        "/api/auth/register", json={"username": "owner2", "password": "secret123"}
    ).json()["access_token"]
    sid = client.post("/api/sessions", json={}, headers=_auth(r1)).json()["id"]
    msgs = client.post(
        f"/api/sessions/{sid}/messages", json={"content": "你好"}, headers=_auth(r1)
    ).json()

    resp = client.post(
        f"/api/sessions/{sid}/messages/{msgs[1]['id']}/rating",
        json={"rating": -1},
        headers=_auth(r2),
    )
    assert resp.status_code == 404


def test_metrics_computation(db_session):
    admin = _make_admin(db_session)
    conv = Conversation(user_id=admin.id, industry="ecommerce")
    db_session.add(conv)
    db_session.flush()
    db_session.add_all(
        [
            Message(
                conversation_id=conv.id,
                role=MessageRole.assistant,
                content="a",
                rating=1,
                resolved=True,
            ),
            Message(
                conversation_id=conv.id,
                role=MessageRole.assistant,
                content="b",
                rating=-1,
                resolved=False,
            ),
            Message(conversation_id=conv.id, role=MessageRole.assistant, content="c"),
        ]
    )
    db_session.add(
        Ticket(
            conversation_id=conv.id,
            user_id=admin.id,
            status=TicketStatus.resolved,
            resolved_at=utcnow(),
        )
    )
    db_session.commit()

    data = compute_metrics(db_session, "ecommerce")
    assert data["rating_positive"] == 1
    assert data["rating_negative"] == 1
    assert data["rating_total"] == 2
    assert data["avg_rating"] == 0.0
    assert data["resolved_count"] == 1
    assert data["message_total"] == 3
    assert data["online_resolution_rate"] == round(1 / 3, 4)
    assert data["ticket_total"] == 1
    assert data["ticket_resolution_rate"] == 1.0
    assert data["avg_resolution_hours"] is not None


def test_metrics_and_run_admin_only(client, db_session):
    _make_admin(db_session)
    token = _admin_token(client)

    resp = client.get("/api/evaluation/metrics?industry=ecommerce", headers=_auth(token))
    assert resp.status_code == 200
    assert resp.json()["industry"] == "ecommerce"

    run = client.post(
        "/api/evaluation/run", json={"industry": "ecommerce"}, headers=_auth(token)
    )
    assert run.status_code == 200
    assert run.json()["dataset_size"] == 10


def test_evaluation_customer_forbidden(client):
    resp = client.post(
        "/api/auth/register", json={"username": "evalcust", "password": "secret123"}
    )
    token = resp.json()["access_token"]
    headers = _auth(token)
    assert (
        client.get("/api/evaluation/metrics?industry=ecommerce", headers=headers).status_code
        == 403
    )
    assert (
        client.post(
            "/api/evaluation/run", json={"industry": "ecommerce"}, headers=headers
        ).status_code
        == 403
    )