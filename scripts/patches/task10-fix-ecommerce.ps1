# task10-fix-ecommerce.ps1
# 产品收窄为电商客服:彻底删除 HR 行业 + 前端去掉行业选择器
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task10-fix-ecommerce.ps1
#
# 删除内容(均在 git 历史中,可随时找回):
#   - backend/industry_configs/hr/(配置 + 24 篇知识 + 工具)
#   - backend/eval_datasets/hr.jsonl
# 修改内容:测试全部切到 ecommerce;前端聊天页去掉行业选择器、固定电商。

$ErrorActionPreference = "Stop"

# 中文控制台显示(Windows PowerShell 5.1 兼容;本文件必须保持 UTF-8 带 BOM)
try { & chcp 65001 | Out-Null } catch { }
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$root = "C:\Users\huiyi\project_agent\ai-customer-service-agent"
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Write-File {
    param([string]$Path, [string]$Content)
    $full = Join-Path $root $Path
    $dir = Split-Path $full -Parent
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    [System.IO.File]::WriteAllText($full, $Content, $utf8NoBom)
    Write-Host "  created: $Path"
}

Write-Host "=============================================="
Write-Host " 产品收窄:电商客服(删除 HR)"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1。"
}
$backend = Join-Path $root "backend"
$log = git -C $root log --oneline
if (-not ($log -match "identity questions")) {
    throw "未检测到身份修复提交,请先运行 task10-fix-chat.ps1。"
}

# 1. 删除 HR 相关文件(带路径越界保护)
Write-Host "==> 删除 HR 文件..."
$rootFull = [System.IO.Path]::GetFullPath($root)
$targets = @(
    (Join-Path $root "backend\industry_configs\hr"),
    (Join-Path $root "backend\eval_datasets\hr.jsonl")
)
foreach ($target in $targets) {
    $full = [System.IO.Path]::GetFullPath($target)
    if (-not $full.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "删除路径越界,已中止: $full"
    }
    if (Test-Path -LiteralPath $full) {
        Remove-Item -LiteralPath $full -Recurse -Force
        Write-Host "  已删除: $full"
    }
    else {
        Write-Host "  不存在,跳过: $full"
    }
}

# 2. 写修改后的测试(全部切到电商)
Write-Host "==> 更新测试与前端..."

Write-File "backend\tests\test_industry.py" @'
from pathlib import Path

import pytest

from app.services.industry.registry import get_industry, get_registry, list_industries

REQUIRED_INTENTS = {"greet", "rag_qa", "tool_query", "escalate", "fallback"}


def test_registry_loads_ecommerce():
    assert set(get_registry()) == {"ecommerce"}


def test_config_completeness():
    for cfg in list_industries():
        assert cfg.display_name
        assert cfg.greeting
        assert cfg.fallback
        assert cfg.self_introduction
        assert cfg.escalation_keywords
        assert REQUIRED_INTENTS <= set(cfg.intents)
        for spec in cfg.intents.values():
            assert spec.description
            assert spec.examples


def test_knowledge_dir_exist_with_docs():
    cfg = get_registry()["ecommerce"]
    assert cfg.knowledge_dir
    docs = list(Path(cfg.knowledge_dir).glob("*.md"))
    assert len(docs) >= 170


def test_docs_have_title_header():
    cfg = get_registry()["ecommerce"]
    for doc in Path(cfg.knowledge_dir).glob("*.md"):
        first_line = doc.read_text(encoding="utf-8").splitlines()[0]
        assert first_line.startswith("# "), f"{doc.name} 缺少标题"


def test_unknown_industry_raises():
    with pytest.raises(KeyError):
        get_industry("hr")


def test_industries_api(client):
    resp = client.get("/api/industries")
    assert resp.status_code == 200
    keys = {i["key"] for i in resp.json()}
    assert keys == {"ecommerce"}
'@

Write-File "backend\tests\test_rag.py" @'
import math

from app.rag.embedder import DeterministicEmbedder, get_embedder
from app.rag.pipeline import RetrievalPipeline
from app.rag.reranker import NoopReranker
from app.rag.retriever import MemoryRetriever


def test_deterministic_embedder():
    emb = DeterministicEmbedder()
    v1 = emb.embed_texts(["退货政策"])[0]
    v2 = emb.embed_texts(["退货政策"])[0]
    v3 = emb.embed_texts(["报销流程"])[0]
    assert v1 == v2
    assert v1 != v3
    norm = math.sqrt(sum(x * x for x in v1))
    assert abs(norm - 1.0) < 1e-6


def test_get_embedder_without_key_degrades():
    assert isinstance(get_embedder(), DeterministicEmbedder)


def test_memory_retriever_relevant_first():
    docs = [
        {"text": "七天无理由退货:签收后 7 天内可退。", "title": "客服-售后政策总览", "source": "客服-售后政策总览.md"},
        {"text": "发票:订单完成后可申请电子发票。", "title": "客服-发票开具", "source": "客服-发票开具.md"},
    ]
    retriever = MemoryRetriever(embedder=DeterministicEmbedder())
    retriever.add_documents(docs)
    results = retriever.retrieve("退货政策", top_k=2)
    assert results[0].source == "客服-售后政策总览.md"
    assert results[0].score > 0


def test_noop_reranker_keeps_order():
    docs = [
        {"text": "A 内容", "title": "a", "source": "a.md"},
        {"text": "B 内容", "title": "b", "source": "b.md"},
    ]
    retriever = MemoryRetriever(embedder=DeterministicEmbedder())
    retriever.add_documents(docs)
    results = retriever.retrieve("A", top_k=2)
    reranked = NoopReranker().rerank("A", results)
    assert [r.source for r in reranked] == [r.source for r in results]


def test_pipeline_ecommerce_search():
    pipeline = RetrievalPipeline(
        "ecommerce", embedder=DeterministicEmbedder(), reranker=NoopReranker()
    )
    pipeline.build()
    results = pipeline.search("退货", top_k=5)
    assert results
    assert any("退货" in r.title or "退货" in r.text for r in results[:3])


def test_rag_search_api(client):
    resp = client.post(
        "/api/auth/register", json={"username": "raguser", "password": "secret123"}
    )
    token = resp.json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}

    ok = client.get("/api/rag/search?industry=ecommerce&q=退货", headers=headers)
    assert ok.status_code == 200
    assert ok.json()

    bad = client.get("/api/rag/search?industry=hr&q=退货", headers=headers)
    assert bad.status_code == 404
'@

Write-File "backend\tests\test_agent.py" @'
from app.services.agent.graph import run_agent
from app.services.agent.llm import get_llm
from app.services.industry.registry import get_industry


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
        return "根据知识库,连续工作满一年可享受带薪年假。[1]"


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
'@

Write-File "backend\tests\test_tickets.py" @'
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


def _make_session(client, token: str) -> str:
    resp = client.post(
        "/api/sessions", json={"industry": "ecommerce"}, headers=_auth(token)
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

    resp = client.post(
        f"/api/tickets/{ticket_id}/resolve",
        json={"note": "x"},
        headers=_auth(atoken),
    )
    assert resp.status_code == 403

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
    _create_agent(db_session, "agent6")
    token = _register_customer(client, "cust9")
    sid = _make_session(client, token)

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
'@

Write-File "backend\tests\test_evaluation.py" @'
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
    assert run.intent_accuracy == round(2 / 3, 4)
    assert run.resolution_rate == round(2 / 3, 4)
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
'@

Write-File "backend\tests\test_sessions.py" @'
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
'@

Write-File "backend\tests\test_tools.py" @'
from app.tools.registry import get_tool_registry


def test_ecommerce_tool_registry():
    reg = get_tool_registry("ecommerce")
    assert reg.list() == ["query_order"]
    spec = reg.get("query_order")
    assert spec is not None
    assert spec.description
    assert spec.args_schema


def test_unknown_industry_has_no_tools():
    # HR 已移除,注册表为空
    assert get_tool_registry("hr").list() == []


def test_query_order_known():
    reg = get_tool_registry("ecommerce")
    result = reg.get("query_order").handler({"order_id": "20260817001"})
    assert result["status"] == "已发货"
    assert result["tracking_no"] == "SF1234567890"


def test_query_order_unknown():
    reg = get_tool_registry("ecommerce")
    result = reg.get("query_order").handler({"order_id": "999"})
    assert "error" in result
'@

Write-File "frontend\src\pages\ChatPage.tsx" @'
import { type FormEvent, useCallback, useEffect, useRef, useState } from 'react'
import { api, streamMessage } from '../api'
import type { Conversation, Message, Source } from '../types'

const INDUSTRY_LABEL = '电商客服'

function intentLabel(intent: string | null): string | null {
  switch (intent) {
    case 'greet':
      return '寒暄'
    case 'rag_qa':
      return '知识问答'
    case 'tool_query':
      return '工具查询'
    case 'escalate':
      return '转人工'
    case 'fallback':
      return '未识别'
    default:
      return null
  }
}

export default function ChatPage() {
  const [sessions, setSessions] = useState<Conversation[]>([])
  const [activeId, setActiveId] = useState<string | null>(null)
  const [messages, setMessages] = useState<Message[]>([])
  const [input, setInput] = useState('')
  const [sending, setSending] = useState(false)
  const [error, setError] = useState('')
  const [openSources, setOpenSources] = useState<string | null>(null)
  const bottomRef = useRef<HTMLDivElement>(null)

  const refreshSessions = useCallback(() => {
    api
      .listSessions()
      .then(setSessions)
      .catch((e) => setError(e.message))
  }, [])

  useEffect(() => {
    refreshSessions()
  }, [refreshSessions])

  useEffect(() => {
    if (!activeId) {
      setMessages([])
      return
    }
    setMessages([]) // 立即清空旧会话消息,避免闪烁
    api
      .listMessages(activeId)
      .then(setMessages)
      .catch((e) => setError(e.message))
  }, [activeId])

  useEffect(() => {
    bottomRef.current?.scrollIntoView({ behavior: 'smooth' })
  }, [messages])

  const createSession = async () => {
    try {
      const conv = await api.createSession('ecommerce')
      setSessions((prev) => [conv, ...prev])
      setActiveId(conv.id)
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e))
    }
  }

  const send = (e: FormEvent) => {
    e.preventDefault()
    if (!activeId || !input.trim() || sending) return
    const content = input.trim()
    setInput('')
    setSending(true)

    const userMsg: Message = {
      id: `temp-user-${Date.now()}`,
      role: 'user',
      content,
      intent: null,
      sources: null,
      tool_calls: null,
      rating: null,
      resolved: null,
      created_at: new Date().toISOString(),
    }
    const pendingId = `temp-assist-${Date.now()}`
    const pending: Message = {
      id: pendingId,
      role: 'assistant',
      content: '',
      intent: null,
      sources: null,
      tool_calls: null,
      rating: null,
      resolved: null,
      created_at: new Date().toISOString(),
    }
    setMessages((prev) => [...prev, userMsg, pending])

    streamMessage(activeId, content, {
      onDelta: (text) => {
        setMessages((prev) =>
          prev.map((m) =>
            m.id === pendingId ? { ...m, content: m.content + text } : m,
          ),
        )
      },
      onDone: (full) => {
        setMessages((prev) =>
          prev.map((m) => (m.id === pendingId ? full : m)),
        )
        setSending(false)
        refreshSessions()
      },
      onError: (msg) => {
        setMessages((prev) =>
          prev.map((m) =>
            m.id === pendingId
              ? { ...m, content: m.content || '抱歉,回复失败。' }
              : m,
          ),
        )
        setError(msg)
        setSending(false)
      },
    })
  }

  const rate = async (
    msg: Message,
    rating: number,
    resolved: boolean | null,
  ) => {
    if (!activeId) return
    try {
      const updated = await api.rateMessage(activeId, msg.id, rating, resolved)
      setMessages((prev) =>
        prev.map((m) => (m.id === msg.id ? updated : m)),
      )
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e))
    }
  }

  const escalate = async () => {
    if (!activeId) return
    try {
      await api.escalate(activeId)
      setSessions((prev) =>
        prev.map((s) =>
          s.id === activeId ? { ...s, status: 'escalated' as const } : s,
        ),
      )
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e))
    }
  }

  const removeSession = async (id: string) => {
    try {
      await api.deleteSession(id)
      if (id === activeId) setActiveId(null)
      setSessions((prev) => prev.filter((s) => s.id !== id))
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e))
    }
  }

  const active = sessions.find((s) => s.id === activeId) ?? null
  const closed = active?.status === 'closed'

  return (
    <div className="chat-page">
      <aside className="session-list">
        <div className="session-head">
          <span>会话</span>
          <button className="primary small" onClick={createSession}>
            新建
          </button>
        </div>
        <div className="industry-row">
          <span className="badge">电商客服</span>
        </div>
        {sessions.map((s) => (
          <div
            key={s.id}
            className={`session-item ${s.id === activeId ? 'active' : ''}`}
            onClick={() => setActiveId(s.id)}
          >
            <div className="session-title">{s.title}</div>
            <div className="session-meta">
              <span className={`badge ${s.status}`}>{s.status}</span>
              <button
                className="link-btn danger"
                onClick={(e) => {
                  e.stopPropagation()
                  void removeSession(s.id)
                }}
              >
                删除
              </button>
            </div>
          </div>
        ))}
      </aside>

      <section className="chat-main">
        {!active ? (
          <div className="empty">选择或新建一个会话开始聊天</div>
        ) : (
          <>
            <header className="chat-header">
              <span className="badge">{INDUSTRY_LABEL}</span>
              <span className="chat-title">{active.title}</span>
              <span className={`badge ${active.status}`}>{active.status}</span>
              {!closed && (
                <button
                  className="link-btn"
                  onClick={() => void escalate()}
                  disabled={active.status === 'escalated'}
                >
                  {active.status === 'escalated' ? '已转人工' : '转人工'}
                </button>
              )}
            </header>
            <div className="messages">
              {messages.map((m) => (
                <MessageRow
                  key={m.id}
                  msg={m}
                  openSources={openSources}
                  setOpenSources={setOpenSources}
                  onRate={rate}
                />
              ))}
              <div ref={bottomRef} />
            </div>
            <form className="composer" onSubmit={send}>
              <input
                value={input}
                onChange={(e) => setInput(e.target.value)}
                placeholder={closed ? '会话已关闭' : '输入消息…'}
                disabled={sending || closed}
              />
              <button
                className="primary"
                disabled={sending || !input.trim() || closed}
              >
                {sending ? '回复中…' : '发送'}
              </button>
            </form>
          </>
        )}
        {error && (
          <div className="toast error" onClick={() => setError('')}>
            {error}
          </div>
        )}
      </section>
    </div>
  )
}

function MessageRow({
  msg,
  openSources,
  setOpenSources,
  onRate,
}: {
  msg: Message
  openSources: string | null
  setOpenSources: (id: string | null) => void
  onRate: (msg: Message, rating: number, resolved: boolean | null) => void
}) {
  const isUser = msg.role === 'user'
  const streamed = msg.id.startsWith('temp-')
  const label = intentLabel(msg.intent)
  return (
    <div className={`msg-row ${isUser ? 'user' : 'assistant'}`}>
      <div className="bubble">
        {!isUser && label && <span className="badge">{label}</span>}
        <div className="msg-content">{msg.content || '…'}</div>
        {msg.sources && msg.sources.length > 0 && (
          <div className="sources">
            <button
              className="link-btn"
              onClick={() =>
                setOpenSources(openSources === msg.id ? null : msg.id)
              }
            >
              {openSources === msg.id
                ? '收起引用'
                : `引用来源 (${msg.sources.length})`}
            </button>
            {openSources === msg.id && (
              <ul className="source-list">
                {msg.sources.map((s: Source, i: number) => (
                  <li key={i}>
                    <div className="source-title">{s.title}</div>
                    <div className="source-body">{s.content}</div>
                  </li>
                ))}
              </ul>
            )}
          </div>
        )}
        {msg.tool_calls && msg.tool_calls.length > 0 && (
          <div className="tool-note">
            已调用工具:{msg.tool_calls.map((t) => t.tool).join('、')}
          </div>
        )}
        {!isUser && !streamed && (
          <div className="rating">
            <button
              className={msg.rating === 1 ? 'rate on' : 'rate'}
              onClick={() => onRate(msg, 1, msg.resolved)}
            >
              👍
            </button>
            <button
              className={msg.rating === -1 ? 'rate on' : 'rate'}
              onClick={() => onRate(msg, -1, msg.resolved)}
            >
              👎
            </button>
            <button
              className={msg.resolved ? 'rate on' : 'rate'}
              onClick={() => onRate(msg, msg.rating, !msg.resolved)}
            >
              已解决
            </button>
          </div>
        )}
      </div>
    </div>
  )
}
'@

# 3. 脚本留档
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task10-fix-ecommerce.ps1") -Force

# 4. 后端测试(离线)
$python = Join-Path $backend ".venv\Scripts\python.exe"
if (-not (Test-Path $python)) {
    throw "未找到虚拟环境 $python"
}
Write-Host "==> 运行后端测试..."
Push-Location $backend
try {
    & $python -m pytest tests -q
    if ($LASTEXITCODE -ne 0) { throw "后端测试失败,已中止,不提交" }
}
finally {
    Pop-Location
}

# 5. git 提交
Write-Host "==> git 提交..."
Push-Location $root
try {
    $email = git config user.email
    if (-not $email) {
        Write-Warning "未检测到 git 身份,将在本仓库设置本地身份:Codex <codex@local>"
        git config user.name "Codex"
        git config user.email "codex@local"
    }
    git add -A
    if ($LASTEXITCODE -ne 0) { throw "git add 失败" }
    $staged = git status --porcelain
    if (-not $staged) {
        Write-Host "  没有需要提交的改动,跳过提交"
    }
    else {
        git commit -m "refactor: remove hr industry, ecommerce only"
        if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
    }
}
finally {
    Pop-Location
}

# 6. 摘要
Write-Host ""
Write-Host "=============================================="
Write-Host " 完成!"
Write-Host "=============================================="
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "已删除(可从 git 历史找回):"
Write-Host "  - backend/industry_configs/hr/(配置 + 24 篇知识 + 工具)"
Write-Host "  - backend/eval_datasets/hr.jsonl"
Write-Host ""
Write-Host "前端变化:新建会话固定电商;聊天头部显示'电商客服';助手消息带意图标签。"
Write-Host "重启后端 + 刷新页面即可看到效果。"
