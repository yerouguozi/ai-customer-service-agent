# task10-fix-rag.ps1
# 修复:检索丢失标题语义,导致"利润是什么"这类问题答不出来
#
# 根因:向量化只嵌入正文,标题没进向量;老项目文档正文简短,
#      标题含关键词但正文不含时,检索完全匹配不到。
# 修复:嵌入时使用"标题 + 正文"(Title-Enhanced Retrieval)。
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task10-fix-rag.ps1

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
Write-Host " 修复:检索标题增强"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1。"
}
$backend = Join-Path $root "backend"
if (-not (Test-Path (Join-Path $backend "app\rag\retriever.py"))) {
    throw "未找到 retriever.py,请先运行 task5-rag.ps1。"
}

# 1. 写修复后的文件
Write-Host "==> 写入修复..."

Write-File "backend\app\rag\retriever.py" @'
from __future__ import annotations

import math
from dataclasses import dataclass
from pathlib import Path
from typing import Protocol

from app.rag.chunking import chunk_by_headings
from app.rag.embedder import Embedder


@dataclass
class RetrievalResult:
    text: str
    title: str
    source: str
    score: float


class Retriever(Protocol):
    def add_documents(self, docs: list[dict], embedder: Embedder | None = None) -> None: ...

    def retrieve(self, query: str, top_k: int = 5) -> list[RetrievalResult]: ...


def _cosine(a: list[float], b: list[float]) -> float:
    dot = sum(x * y for x, y in zip(a, b))
    na = math.sqrt(sum(x * x for x in a)) or 1.0
    nb = math.sqrt(sum(x * x for x in b)) or 1.0
    return dot / (na * nb)


def load_knowledge_docs(knowledge_dir: str) -> list[dict]:
    """读取目录下所有 md 文档并做标题分块,返回检索器可接收的文档列表。"""
    docs: list[dict] = []
    for path in sorted(Path(knowledge_dir).glob("*.md")):
        text = path.read_text(encoding="utf-8")
        for chunk in chunk_by_headings(text, source=path.name):
            docs.append(
                {"text": chunk.content, "title": chunk.title, "source": chunk.source}
            )
    return docs


class MemoryRetriever:
    """进程内向量检索:embedding + 余弦相似度,适合中小知识库。"""

    def __init__(self, embedder: Embedder):
        self.embedder = embedder
        self._items: list[dict] = []

    def add_documents(
        self, docs: list[dict], embedder: Embedder | None = None
    ) -> None:
        emb = embedder or self.embedder
        if emb is None:
            raise ValueError("需要提供 embedder")
        texts = [d["text"] for d in docs]
        if not texts:
            return
        # 标题增强:嵌入"标题 + 正文",避免"标题含关键词但正文不含"导致检索不到
        embed_texts = [f"{d.get('title', '')}\n{d['text']}" for d in docs]
        vectors = emb.embed_texts(embed_texts)
        for doc, vec in zip(docs, vectors):
            self._items.append(
                {
                    "text": doc["text"],
                    "title": doc.get("title", ""),
                    "source": doc.get("source", ""),
                    "vector": vec,
                }
            )

    def retrieve(self, query: str, top_k: int = 5) -> list[RetrievalResult]:
        if not self._items:
            return []
        query_vec = self.embedder.embed_texts([query])[0]
        scored: list[tuple[float, dict]] = []
        for item in self._items:
            scored.append((_cosine(query_vec, item["vector"]), item))
        scored.sort(key=lambda pair: pair[0], reverse=True)
        return [
            RetrievalResult(
                text=item["text"],
                title=item["title"],
                source=item["source"],
                score=round(score, 4),
            )
            for score, item in scored[:top_k]
        ]
'@

Write-File "backend\app\services\agent\graph.py" @'
from __future__ import annotations

from typing import TypedDict

from langgraph.graph import END, START, StateGraph

from app.rag.pipeline import get_pipeline
from app.services.agent.llm import LLM, get_llm
from app.services.industry.registry import get_industry
from app.tools.registry import get_tool_registry

# 身份类问题:直接自我介绍,优先级最高
IDENTITY_PATTERNS = (
    "你是谁",
    "你叫什么",
    "你是机器人",
    "你是人",
    "你是人工",
    "你是真人",
    "是不是机器人",
    "你是什么",
    "你做什么的",
    "你是干嘛的",
)

# 定义/解释类问题:确定性进入知识问答,避免 LLM 误判为 fallback
DEFINITION_PATTERNS = (
    "是什么",
    "什么是",
    "是什么意思",
    "啥是",
    "是啥",
    "怎么算",
    "怎么计算",
    "如何计算",
    "解释一下",
    "解释下",
)


class AgentState(TypedDict, total=False):
    industry: str
    user_message: str
    history: list[dict]
    intent: str
    confidence: float
    reply: str
    sources: list[dict]
    tool_calls: list[dict]
    needs_escalation: bool
    retries: int
    decision: str


def _build_route_prompt(cfg, user_message: str, history: list[dict]) -> str:
    lines = ["你是客服意图识别器。请判断用户最新消息属于哪个意图:", ""]
    for key, spec in cfg.intents.items():
        lines.append(f"- {key}: {spec.description}")
    lines.append("")
    lines.append("行业示例:")
    for key, spec in cfg.intents.items():
        for ex in spec.examples:
            lines.append(f'  "{ex}" -> {key}')
    lines.append("")
    if history:
        lines.append("最近对话:")
        for item in history[-4:]:
            lines.append(f'  {item["role"]}: {item["content"]}')
        lines.append("")
    lines.append(f"用户消息: {user_message}")
    lines.append('输出 JSON: {"intent": "...", "confidence": 0.0-1.0}')
    return "\n".join(lines)


def _build_rag_prompt(cfg, state: AgentState, sources: list[dict]) -> str:
    lines = [
        f"你是{cfg.display_name}。请基于下面的参考资料回答用户问题。",
        "规则:只依据资料回答,不要编造;资料不足时明确说明并建议转人工;",
        "回答简洁、礼貌,引用来源时标注 [序号]。",
        "",
        "参考资料:",
    ]
    for i, src in enumerate(sources, start=1):
        lines.append(f"[{i}] 标题:{src['title']}")
        lines.append(src["content"])
    lines.append("")
    if state.get("history"):
        lines.append("最近对话:")
        for item in state["history"][-4:]:
            lines.append(f'  {item["role"]}: {item["content"]}')
        lines.append("")
    lines.append(f"用户问题: {state['user_message']}")
    return "\n".join(lines)


def _build_tool_plan_prompt(cfg, state: AgentState) -> str:
    registry = get_tool_registry(cfg.key)
    lines = [
        "你是工具调用规划器。根据用户消息选择工具并填写参数。",
        "",
        "可用工具:",
    ]
    for name in registry.list():
        spec = registry.get(name)
        lines.append(f"- {spec.name}: {spec.description};参数: {spec.args_schema}")
    lines.append("")
    lines.append(f"用户消息: {state['user_message']}")
    lines.append('只输出 JSON: {"tool": "...", "args": {...}}')
    return "\n".join(lines)


def _build_tool_answer_prompt(cfg, state: AgentState, tool_name: str, result: dict) -> str:
    lines = [
        f"你是{cfg.display_name}。下面是一次只读工具查询返回的真实数据,请据此回答用户,不要编造。",
        f"工具: {tool_name}",
        f"返回数据: {result}",
        "",
        "回答要求:简洁、礼貌;若返回数据包含 error 字段,礼貌说明需要补充什么信息;",
        "引用状态值时使用返回数据中的原文。",
        "",
        f"用户消息: {state['user_message']}",
    ]
    return "\n".join(lines)


def build_graph(industry: str, llm: LLM | None = None):
    cfg = get_industry(industry)

    def route(state: AgentState) -> dict:
        text = state["user_message"]
        # 1) 身份预检:直接自我介绍,优先于一切
        if any(p in text for p in IDENTITY_PATTERNS):
            return {"intent": "greet", "confidence": 1.0}
        # 2) 定义/解释类预检:"利润是什么"这类问题直接进知识问答
        if any(p in text for p in DEFINITION_PATTERNS):
            return {"intent": "rag_qa", "confidence": 0.9}
        # 3) 确定性预检:命中转人工关键词,不花 LLM 调用
        if any(kw in text for kw in cfg.escalation_keywords):
            return {"intent": "escalate", "confidence": 1.0}
        if llm is None:
            return {"intent": "fallback", "confidence": 0.0}
        try:
            data = llm.chat_json(_build_route_prompt(cfg, text, state.get("history", [])))
            intent = str(data.get("intent", "fallback"))
            confidence = float(data.get("confidence", 0.0))
        except Exception:
            intent, confidence = "fallback", 0.0
        if intent not in cfg.intents:
            intent = "fallback"
        if confidence < 0.5:
            intent = "fallback"
        return {"intent": intent, "confidence": confidence}

    def greet(state: AgentState) -> dict:
        if any(p in state["user_message"] for p in IDENTITY_PATTERNS):
            return {"reply": cfg.self_introduction}
        return {"reply": cfg.greeting}

    def rag(state: AgentState) -> dict:
        if llm is None:
            return {"reply": cfg.fallback, "sources": []}
        pipeline = get_pipeline(state["industry"])
        results = pipeline.search(state["user_message"], top_k=5)
        sources = [
            {"title": r.title, "content": r.text, "source": r.source, "score": r.score}
            for r in results
        ]
        if not sources:
            return {"reply": cfg.fallback, "sources": []}
        try:
            reply = llm.chat(_build_rag_prompt(cfg, state, sources))
        except Exception:
            reply = ""
        return {"reply": reply, "sources": sources}

    def tool(state: AgentState) -> dict:
        """工具节点:LLM 规划 → 执行 handler(事实来源)→ LLM 格式化回答。"""
        if llm is None:
            return {"reply": cfg.fallback, "tool_calls": []}
        try:
            plan = llm.chat_json(_build_tool_plan_prompt(cfg, state))
            tool_name = str(plan.get("tool", ""))
            args = plan.get("args") or {}
        except Exception:
            return {
                "reply": "抱歉,暂时无法处理该查询,建议转人工客服。",
                "tool_calls": [],
                "needs_escalation": True,
            }
        registry = get_tool_registry(cfg.key)
        spec = registry.get(tool_name)
        if spec is None:
            return {
                "reply": "抱歉,该查询类型暂不支持,建议转人工客服。",
                "tool_calls": [{"tool": tool_name, "error": "unknown_tool"}],
                "needs_escalation": True,
            }
        try:
            result = spec.handler(args)
        except Exception:
            result = {"error": "工具执行失败,请稍后再试。"}
        tool_call = {"tool": spec.name, "args": args, "result": result}
        try:
            reply = llm.chat(_build_tool_answer_prompt(cfg, state, spec.name, result))
        except Exception:
            reply = ""
        return {"reply": reply, "tool_calls": [tool_call]}

    def fallback(state: AgentState) -> dict:
        return {"reply": cfg.fallback}

    def escalate(state: AgentState) -> dict:
        # 审查员判定转人工时已给出兜底回复,保留它;直接路由过来则用默认文案
        reply = state.get("reply") or "正在为您转接人工客服,请稍候。"
        return {"reply": reply, "needs_escalation": True}

    def review(state: AgentState) -> dict:
        """确定性审查:回复非空、rag_qa 必须有引用、tool_query 必须有工具调用且状态值入回答。"""
        reply = (state.get("reply") or "").strip()
        bad = (not reply) or ("【" in reply)
        intent = state.get("intent")
        if intent == "rag_qa" and not (state.get("sources") or []):
            bad = True
        if intent == "tool_query":
            tool_calls = state.get("tool_calls") or []
            if not tool_calls:
                bad = True
            else:
                result = tool_calls[-1].get("result") or {}
                status = result.get("status")
                if status and status not in reply:
                    bad = True
        if not bad:
            return {"decision": "pass"}
        retries = state.get("retries", 0) + 1
        if retries >= 2:
            return {
                "decision": "escalate",
                "retries": retries,
                "reply": cfg.fallback,
                "needs_escalation": True,
            }
        return {"decision": "retry", "retries": retries, "reply": ""}

    def route_next(state: AgentState) -> str:
        return state["intent"]

    def review_next(state: AgentState) -> str:
        decision = state["decision"]
        if decision == "escalate":
            return "escalate"
        if decision == "retry":
            return "tool" if state.get("intent") == "tool_query" else "rag"
        return "pass"

    builder = StateGraph(AgentState)
    builder.add_node("route", route)
    builder.add_node("greet", greet)
    builder.add_node("rag", rag)
    builder.add_node("tool", tool)
    builder.add_node("fallback", fallback)
    builder.add_node("escalate", escalate)
    builder.add_node("review", review)

    builder.add_edge(START, "route")
    builder.add_conditional_edges(
        "route",
        route_next,
        {
            "greet": "greet",
            "rag_qa": "rag",
            "tool_query": "tool",
            "escalate": "escalate",
            "fallback": "fallback",
        },
    )
    builder.add_edge("greet", END)
    builder.add_edge("fallback", END)
    builder.add_edge("escalate", END)
    builder.add_edge("rag", "review")
    builder.add_edge("tool", "review")
    builder.add_conditional_edges(
        "review",
        review_next,
        {"pass": END, "escalate": "escalate", "rag": "rag", "tool": "tool"},
    )
    return builder.compile()


def run_agent(
    industry: str,
    user_message: str,
    history: list[dict] | None = None,
    llm: LLM | None = None,
) -> AgentState:
    """跑一遍客服链路,返回最终状态(含 reply / sources / tool_calls / intent)。"""
    llm = llm if llm is not None else get_llm()
    graph = build_graph(industry, llm)
    initial: AgentState = {
        "industry": industry,
        "user_message": user_message,
        "history": history or [],
        "retries": 0,
    }
    return graph.invoke(initial)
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
        return "根据知识库,利润由收入减成本构成。[1]"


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
    """定义类问题('利润是什么')确定性进知识问答,即使 LLM 误判 fallback。"""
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


def test_title_enhanced_retrieval():
    """标题含关键词但正文不含时,靠标题增强也能检索到(利润是什么的回归测试)。"""
    docs = [
        {"text": "毛利、净利、各项费用占比等。", "title": "商业-利润结构", "source": "商业-利润结构.md"},
        {"text": "发票:订单完成后可申请电子发票。", "title": "客服-发票开具", "source": "客服-发票开具.md"},
        {"text": "库存周转天数越低越好。", "title": "指标-库存周转天数", "source": "指标-库存周转天数.md"},
    ]
    retriever = MemoryRetriever(embedder=DeterministicEmbedder())
    retriever.add_documents(docs)
    results = retriever.retrieve("利润是什么", top_k=3)
    assert results[0].title == "商业-利润结构"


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


def test_pipeline_finds_profit_docs():
    """利润是什么:标题增强后应命中 商业-利润结构 等文档。"""
    pipeline = RetrievalPipeline(
        "ecommerce", embedder=DeterministicEmbedder(), reranker=NoopReranker()
    )
    pipeline.build()
    results = pipeline.search("利润是什么", top_k=5)
    assert results
    assert any("利润" in r.title for r in results[:5])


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

# 2. 脚本留档
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task10-fix-rag.ps1") -Force

# 3. 后端测试(离线)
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

# 4. git 提交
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
        git commit -m "fix: title-enhanced retrieval"
        if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
    }
}
finally {
    Pop-Location
}

# 5. 摘要
Write-Host ""
Write-Host "=============================================="
Write-Host " 修复完成!"
Write-Host "=============================================="
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "重启后端后验证:问'利润是什么'应命中《商业-利润结构》等文档并给出定义。"
