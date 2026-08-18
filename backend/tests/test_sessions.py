from app.services.agent.llm import DeepSeekLLM


class FakeStreamingDeepSeek(DeepSeekLLM):
    """模拟 DeepSeek 流式:逐 token 回调,不联网。"""

    def __init__(self):
        super().__init__(api_key="test-key")

    def chat_json(self, prompt):
        return {"intent": "rag_qa", "confidence": 0.9}

    def stream_chat(self, prompt, on_chunk):
        for tok in ["您好", ",", "我是", "电商客服。"]:
            on_chunk(tok)
        return "您好,我是电商客服。"


def _auth(token: str) -> dict:
    return {"Authorization": f"Bearer {token}"}


def _register(client, username: str) -> str:
    resp = client.post(
        "/api/auth/register", json={"username": username, "password": "secret123"}
    )
    assert resp.status_code == 201
    return resp.json()["access_token"]


def test_create_session_defaults(client):
    token = _register(client, "alice")
    resp = client.post("/api/sessions", json={}, headers=_auth(token))
    assert resp.status_code == 201
    body = resp.json()
    assert body["title"] == "新会话"
    assert body["industry"] == "ecommerce"
    assert body["status"] == "active"
    assert body["id"]


def test_create_session_with_override(client):
    token = _register(client, "bob")
    resp = client.post(
        "/api/sessions",
        json={"title": "售后咨询", "industry": "retail"},
        headers=_auth(token),
    )
    assert resp.status_code == 201
    body = resp.json()
    assert body["title"] == "售后咨询"
    assert body["industry"] == "retail"


def test_list_sessions_only_own(client):
    token_a = _register(client, "alice2")
    token_b = _register(client, "bob2")
    client.post("/api/sessions", json={"title": "A的会话"}, headers=_auth(token_a))
    client.post("/api/sessions", json={"title": "B的会话"}, headers=_auth(token_b))

    resp = client.get("/api/sessions", headers=_auth(token_a))
    assert resp.status_code == 200
    titles = [s["title"] for s in resp.json()]
    assert titles == ["A的会话"]


def test_other_users_session_is_404(client):
    token_a = _register(client, "alice3")
    token_b = _register(client, "bob3")
    sid = client.post("/api/sessions", json={}, headers=_auth(token_a)).json()["id"]

    assert (
        client.get(f"/api/sessions/{sid}", headers=_auth(token_b)).status_code == 404
    )
    assert (
        client.delete(f"/api/sessions/{sid}", headers=_auth(token_b)).status_code == 404
    )


def test_delete_own_session(client):
    token = _register(client, "carol")
    sid = client.post("/api/sessions", json={}, headers=_auth(token)).json()["id"]

    assert client.delete(f"/api/sessions/{sid}", headers=_auth(token)).status_code == 204
    assert client.get(f"/api/sessions/{sid}", headers=_auth(token)).status_code == 404


def test_send_message_returns_user_and_fallback(client):
    token = _register(client, "dave")
    sid = client.post("/api/sessions", json={}, headers=_auth(token)).json()["id"]

    resp = client.post(
        f"/api/sessions/{sid}/messages",
        json={"content": "你好,订单还没到"},
        headers=_auth(token),
    )
    assert resp.status_code == 201
    msgs = resp.json()
    assert len(msgs) == 2
    assert msgs[0]["role"] == "user"
    assert msgs[0]["content"] == "你好,订单还没到"
    assert msgs[1]["role"] == "assistant"
    assert msgs[1]["intent"] == "fallback"
    assert msgs[1]["content"]


def test_title_from_first_message(client):
    token = _register(client, "erin")
    sid = client.post("/api/sessions", json={}, headers=_auth(token)).json()["id"]
    long_text = "这是一条非常长的第一条消息,用来测试标题截断到三十个字符" * 3

    client.post(
        f"/api/sessions/{sid}/messages",
        json={"content": long_text},
        headers=_auth(token),
    )

    detail = client.get(f"/api/sessions/{sid}", headers=_auth(token)).json()
    assert detail["title"] == long_text[:30]


def test_message_history_order(client):
    token = _register(client, "frank")
    sid = client.post("/api/sessions", json={}, headers=_auth(token)).json()["id"]
    client.post(
        f"/api/sessions/{sid}/messages",
        json={"content": "第一条"},
        headers=_auth(token),
    )
    client.post(
        f"/api/sessions/{sid}/messages",
        json={"content": "第二条"},
        headers=_auth(token),
    )

    hist = client.get(f"/api/sessions/{sid}/messages", headers=_auth(token)).json()
    assert [m["role"] for m in hist] == ["user", "assistant", "user", "assistant"]
    assert hist[2]["content"] == "第二条"


def test_requires_auth(client):
    assert client.get("/api/sessions").status_code == 401
    assert client.post("/api/sessions", json={}).status_code == 401
    assert (
        client.get("/api/sessions/00000000-0000-0000-0000-000000000000").status_code
        == 401
    )


def test_cors_preflight(client):
    resp = client.options(
        "/api/sessions",
        headers={
            "Origin": "http://localhost:5173",
            "Access-Control-Request-Method": "POST",
        },
    )
    assert resp.status_code == 200
    assert resp.headers.get("access-control-allow-origin") == "http://localhost:5173"


def test_stream_message_events(client):
    """降级(无 Key):整段回复作为单个 delta 下发。"""
    token = _register(client, "streamuser")
    sid = client.post("/api/sessions", json={}, headers=_auth(token)).json()["id"]

    with client.stream(
        "POST",
        f"/api/sessions/{sid}/messages/stream",
        json={"content": "你好"},
        headers=_auth(token),
    ) as resp:
        assert resp.status_code == 200
        assert resp.headers["content-type"].startswith("text/event-stream")
        body = resp.read().decode("utf-8")

    assert "event: start" in body
    assert "event: delta" in body
    assert "event: done" in body


def test_stream_message_real_tokens(client, monkeypatch):
    """配 Key(模拟):逐 token 推送,≥2 个 delta,done 带元数据。"""
    from app.api import sessions as sessions_mod

    fake = FakeStreamingDeepSeek()
    monkeypatch.setattr(sessions_mod, "get_llm", lambda: fake)

    token = _register(client, "streamuser2")
    sid = client.post("/api/sessions", json={}, headers=_auth(token)).json()["id"]

    with client.stream(
        "POST",
        f"/api/sessions/{sid}/messages/stream",
        json={"content": "退货政策是什么"},
        headers=_auth(token),
    ) as resp:
        assert resp.status_code == 200
        body = resp.read().decode("utf-8")

    assert body.count("event: delta") >= 2
    assert "event: done" in body
    assert '"intent": "rag_qa"' in body
    assert '"sources"' in body

    # 消息确实落库
    hist = client.get(f"/api/sessions/{sid}/messages", headers=_auth(token)).json()
    assert len(hist) == 2
    assert hist[1]["intent"] == "rag_qa"