from app.services.agent.graph import run_agent
from app.services.agent.llm import get_llm
from app.services.industry.registry import get_industry
from app.tools.registry import get_tool_registry


class FakeLLM:
    """脚本化假 LLM:按顺序返回 chat_json / chat 结果,便于测多轮链路。"""

    def __init__(self, route=None, replies=None, json_replies=None):
        self.route_result = route or {"intent": "rag_qa", "confidence": 0.9}
        self.replies = list(replies or [])
        self.json_replies = list(json_replies or [])
        self.chat_calls = 0
        self.chat_json_calls = 0

    def chat_json(self, prompt):
        self.chat_json_calls += 1
        if self.json_replies:
            return self.json_replies.pop(0)
        return dict(self.route_result)

    def chat(self, prompt):
        self.chat_calls += 1
        if self.replies:
            return self.replies.pop(0)
        return "根据知识库,利润由收入减成本构成。[1]"


def _order_status(order_id: str) -> str:
    result = get_tool_registry("ecommerce").get("query_order").handler(
        {"order_id": order_id}
    )
    return result.get("status", "")


def test_get_llm_without_key_returns_none():
    assert get_llm() is None


def test_identity_question_gets_introduction():
    fake = FakeLLM(route={"intent": "escalate", "confidence": 0.9})
    result = run_agent("ecommerce", "你是谁", llm=fake)
    assert result["intent"] == "greet"
    assert result["reply"] == get_industry("ecommerce").self_introduction


def test_are_you_human_not_escalate():
    fake = FakeLLM(route={"intent": "escalate", "confidence": 0.9})
    result = run_agent("ecommerce", "你是人工吗", llm=fake)
    assert result["intent"] == "greet"
    assert result["reply"] == get_industry("ecommerce").self_introduction


def test_definition_question_routes_to_rag():
    fake = FakeLLM(route={"intent": "fallback", "confidence": 0.2})
    result = run_agent("ecommerce", "利润是什么", llm=fake)
    assert result["intent"] == "rag_qa"
    assert result["sources"]
    assert result["reply"]


def test_keyword_precheck_escalates_without_llm():
    result = run_agent("ecommerce", "我要转人工!", llm=None)
    assert result["intent"] == "escalate"
    assert result["needs_escalation"] is True
    assert "转接人工" in result["reply"]


def test_route_to_greet():
    fake = FakeLLM(route={"intent": "greet", "confidence": 0.9})
    result = run_agent("ecommerce", "你好", llm=fake)
    assert result["intent"] == "greet"
    assert result["reply"] == get_industry("ecommerce").greeting


def test_rag_answer_with_sources():
    fake = FakeLLM(route={"intent": "rag_qa", "confidence": 0.9})
    result = run_agent("ecommerce", "退货政策是什么", llm=fake)
    assert result["intent"] == "rag_qa"
    assert result["sources"]
    assert result["reply"]
    assert result["reply"] != get_industry("ecommerce").fallback


def test_reviewer_retries_then_passes():
    fake = FakeLLM(
        route={"intent": "rag_qa", "confidence": 0.9},
        replies=["", "根据知识库,七天无理由退货可退。[1]"],
    )
    result = run_agent("ecommerce", "退货怎么退", llm=fake)
    assert fake.chat_calls == 2
    assert result["retries"] == 1
    assert "七天无理由" in result["reply"]


def test_reviewer_escalates_after_two_failures():
    fake = FakeLLM(
        route={"intent": "rag_qa", "confidence": 0.9},
        replies=["", ""],
    )
    result = run_agent("ecommerce", "退货怎么退", llm=fake)
    assert result["retries"] >= 2
    assert result["needs_escalation"] is True
    assert result["reply"] == get_industry("ecommerce").fallback


def test_fallback_without_llm():
    result = run_agent("ecommerce", "随便聊聊", llm=None)
    assert result["intent"] == "fallback"
    assert result["reply"] == get_industry("ecommerce").fallback


def test_tool_query_flow():
    fake = FakeLLM(
        json_replies=[
            {"intent": "tool_query", "confidence": 0.9},
            {"tool": "query_order", "args": {"order_id": "20260817001"}},
        ],
        replies=["您的订单 20260817001 已发货,顺丰速运,单号 SF1234567890。"],
    )
    result = run_agent("ecommerce", "我的订单到哪了", llm=fake)
    assert result["intent"] == "tool_query"
    assert result["tool_calls"]
    assert result["tool_calls"][0]["tool"] == "query_order"
    assert "已发货" in result["reply"]


def test_tool_reviewer_retries():
    fake = FakeLLM(
        json_replies=[
            {"intent": "tool_query", "confidence": 0.9},
            {"tool": "query_order", "args": {"order_id": "20260817001"}},
            {"tool": "query_order", "args": {"order_id": "20260817001"}},
        ],
        replies=["", "您的订单 20260817001 已发货。"],
    )
    result = run_agent("ecommerce", "订单呢", llm=fake)
    assert fake.chat_calls == 2
    assert result["retries"] == 1
    assert "已发货" in result["reply"]


def test_tool_unknown_tool_escalates():
    fake = FakeLLM(
        json_replies=[
            {"intent": "tool_query", "confidence": 0.9},
            {"tool": "query_magic", "args": {}},
        ],
    )
    result = run_agent("ecommerce", "帮我查一下魔法", llm=fake)
    assert result["needs_escalation"] is True
    assert "暂不支持" in result["reply"]


def test_tool_without_llm_falls_back():
    result = run_agent("ecommerce", "我的订单到哪了", llm=None)
    assert result["intent"] == "fallback"
    assert result["reply"] == get_industry("ecommerce").fallback


def test_clarification_then_success():
    """缺参澄清:反问订单号 → 补齐后重试工具成功。"""
    fake1 = FakeLLM(
        json_replies=[
            {"intent": "tool_query", "confidence": 0.9},
            {"tool": "query_order", "args": {}},
        ],
    )
    r1 = run_agent("ecommerce", "我的订单到哪了", llm=fake1)
    assert r1["intent"] == "tool_query"
    assert "订单号" in r1["reply"]
    assert r1["tool_calls"][-1]["status"] == "awaiting"
    pending = r1["tool_calls"][-1]["pending"]
    assert pending["type"] == "clarification"

    fake2 = FakeLLM(
        json_replies=[{"tool": "query_order", "args": {"order_id": "20260817001"}}],
        replies=["您的订单 20260817001 已发货,顺丰速运。"],
    )
    r2 = run_agent("ecommerce", "20260817001", llm=fake2, pending=pending)
    assert "已发货" in r2["reply"]
    assert r2["tool_calls"][-1]["result"]["status"] == "已发货"


def test_write_tool_confirmation_flow():
    """写工具:先确认,确认后执行,种子数据生效。"""
    fake1 = FakeLLM(
        json_replies=[
            {"intent": "tool_query", "confidence": 0.9},
            {"tool": "apply_refund", "args": {"order_id": "20260817002"}},
        ],
    )
    r1 = run_agent("ecommerce", "帮我申请退款", llm=fake1)
    assert "确认" in r1["reply"]
    assert r1["tool_calls"][-1]["status"] == "awaiting"
    pending = r1["tool_calls"][-1]["pending"]
    assert pending["type"] == "confirmation"

    fake2 = FakeLLM(replies=["已为订单 20260817002 提交退款申请。"])
    r2 = run_agent("ecommerce", "确认", llm=fake2, pending=pending)
    assert "退款" in r2["reply"]
    assert r2["tool_calls"][-1]["status"] == "done"
    assert _order_status("20260817002") == "已签收"
    refunded = get_tool_registry("ecommerce").get("query_order").handler(
        {"order_id": "20260817002"}
    )
    assert refunded["refund_status"] == "已申请"


def test_write_tool_cancel():
    """取消:不执行写操作。"""
    fake1 = FakeLLM(
        json_replies=[
            {"intent": "tool_query", "confidence": 0.9},
            {"tool": "apply_refund", "args": {"order_id": "20260817003"}},
        ],
    )
    r1 = run_agent("ecommerce", "申请退款", llm=fake1)
    pending = r1["tool_calls"][-1]["pending"]

    r2 = run_agent("ecommerce", "取消", llm=FakeLLM(), pending=pending)
    assert "取消" in r2["reply"]
    order = get_tool_registry("ecommerce").get("query_order").handler(
        {"order_id": "20260817003"}
    )
    assert "refund_status" not in order


def test_confirmation_reask():
    """无关回复:继续询问确认。"""
    fake1 = FakeLLM(
        json_replies=[
            {"intent": "tool_query", "confidence": 0.9},
            {"tool": "apply_refund", "args": {"order_id": "20260817001"}},
        ],
    )
    r1 = run_agent("ecommerce", "申请退款", llm=fake1)
    pending = r1["tool_calls"][-1]["pending"]

    r2 = run_agent("ecommerce", "随便聊聊", llm=FakeLLM(), pending=pending)
    assert "确认" in r2["reply"]
    assert r2["tool_calls"][-1]["status"] == "awaiting"


def test_api_rag_message_with_fake_llm(client, monkeypatch):
    from app.services.agent import graph as graph_mod

    fake = FakeLLM(route={"intent": "rag_qa", "confidence": 0.9})
    monkeypatch.setattr(graph_mod, "get_llm", lambda: fake)

    resp = client.post(
        "/api/auth/register", json={"username": "agentuser", "password": "secret123"}
    )
    token = resp.json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}

    sid = client.post(
        "/api/sessions", json={"industry": "ecommerce"}, headers=headers
    ).json()["id"]
    msg = client.post(
        f"/api/sessions/{sid}/messages",
        json={"content": "退货政策"},
        headers=headers,
    )
    assert msg.status_code == 201
    msgs = msg.json()
    assert msgs[1]["role"] == "assistant"
    assert msgs[1]["intent"] == "rag_qa"
    assert msgs[1]["sources"]


def test_api_tool_message_with_fake_llm(client, monkeypatch):
    from app.services.agent import graph as graph_mod

    fake = FakeLLM(
        json_replies=[
            {"intent": "tool_query", "confidence": 0.9},
            {"tool": "query_order", "args": {"order_id": "20260817001"}},
        ],
        replies=["您的订单 20260817001 已发货,顺丰速运。"],
    )
    monkeypatch.setattr(graph_mod, "get_llm", lambda: fake)

    resp = client.post(
        "/api/auth/register", json={"username": "tooluser", "password": "secret123"}
    )
    token = resp.json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}

    sid = client.post(
        "/api/sessions", json={"industry": "ecommerce"}, headers=headers
    ).json()["id"]
    msg = client.post(
        f"/api/sessions/{sid}/messages",
        json={"content": "我的订单到哪了"},
        headers=headers,
    )
    assert msg.status_code == 201
    msgs = msg.json()
    assert msgs[1]["intent"] == "tool_query"
    assert msgs[1]["tool_calls"]
    assert msgs[1]["tool_calls"][0]["tool"] == "query_order"