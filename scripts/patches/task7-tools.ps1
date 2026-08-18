# task7-tools.ps1
# Task 7:工具系统(订单查询 / 假期余额 / 报销进度 + 种子数据)
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task7-tools.ps1
#
# 前置条件:Task 1-6 已提交。
# 脚本会自动:写工具注册表 + 行业工具 + 种子数据 → 升级 Agent 工具节点
# → 跑测试(离线)→ 尽力 PG 复跑 → git 提交。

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
Write-Host " Task 7:工具系统"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1。"
}
$backend = Join-Path $root "backend"
if (-not (Test-Path (Join-Path $backend "app\services\agent\graph.py"))) {
    throw "未检测到 Task 6 代码,请先运行 task6-agent.ps1。"
}
$log = git -C $root log --oneline
if (-not ($log -match "multi-agent chat")) {
    throw "未检测到 Task 6 提交,请先运行 task6-agent.ps1。"
}

# 1. 写全部文件
Write-Host "==> 写入工具系统代码..."

Write-File "backend\app\tools\__init__.py" @'
"""Tool system: registry + industry tools."""
'@

Write-File "backend\app\tools\base.py" @'
from dataclasses import dataclass
from typing import Callable


@dataclass
class ToolSpec:
    """一个只读工具的声明:名称 / 描述 / 参数说明 / 执行函数。"""

    name: str
    description: str
    args_schema: dict
    handler: Callable[[dict], dict]


class ToolRegistry:
    """按名称注册与获取工具。"""

    def __init__(self) -> None:
        self._tools: dict[str, ToolSpec] = {}

    def register(self, spec: ToolSpec) -> None:
        self._tools[spec.name] = spec

    def get(self, name: str) -> ToolSpec | None:
        return self._tools.get(name)

    def list(self) -> list[str]:
        return sorted(self._tools)
'@

Write-File "backend\app\tools\registry.py" @'
import importlib.util
from functools import lru_cache
from pathlib import Path

from app.tools.base import ToolRegistry

# backend/industry_configs 目录
# registry.py -> tools -> app -> backend
_INDUSTRY_ROOT = Path(__file__).resolve().parents[2] / "industry_configs"


@lru_cache
def get_tool_registry(industry_key: str) -> ToolRegistry:
    """加载指定行业目录下的 tools.py 并注册全部工具(进程级缓存)。"""
    registry = ToolRegistry()
    tools_file = _INDUSTRY_ROOT / industry_key / "tools.py"
    if not tools_file.is_file():
        return registry
    spec = importlib.util.spec_from_file_location(
        f"industry_tools_{industry_key}", tools_file
    )
    if spec is None or spec.loader is None:
        raise ImportError(f"无法加载工具模块: {tools_file}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    for tool in module.TOOLS:
        registry.register(tool)
    return registry
'@

Write-File "backend\industry_configs\ecommerce\tools.py" @'
"""电商行业工具(只读查询)+ 演示种子数据。"""

from app.tools.base import ToolSpec

ORDERS = {
    "20260817001": {
        "status": "已发货",
        "carrier": "顺丰速运",
        "tracking_no": "SF1234567890",
        "estimated_delivery": "预计明天送达",
    },
    "20260817002": {
        "status": "已签收",
        "carrier": "中通快递",
        "tracking_no": "ZT9876543210",
        "estimated_delivery": "已签收",
    },
    "20260817003": {
        "status": "待发货",
        "carrier": "",
        "tracking_no": "",
        "estimated_delivery": "预计 48 小时内发货",
    },
}


def query_order(args: dict) -> dict:
    order_id = str(args.get("order_id", "")).strip()
    order = ORDERS.get(order_id)
    if not order:
        return {"error": f"未找到订单 {order_id},请核对订单号。"}
    return {"order_id": order_id, **order}


TOOLS = [
    ToolSpec(
        name="query_order",
        description="按订单号查询订单状态与物流信息",
        args_schema={
            "order_id": {
                "type": "string",
                "required": True,
                "description": "订单号,如 20260817001",
            }
        },
        handler=query_order,
    ),
]
'@

Write-File "backend\industry_configs\hr\tools.py" @'
"""HR 行业工具(只读查询)+ 演示种子数据。"""

from app.tools.base import ToolSpec

LEAVE_BALANCES = {
    "E1001": {
        "annual_leave_remaining": 5,
        "sick_leave_remaining": 3,
        "overtime_hours": 8,
    },
    "E1002": {
        "annual_leave_remaining": 0,
        "sick_leave_remaining": 2,
        "overtime_hours": 0,
    },
}

REIMBURSEMENTS = {
    "R20260801001": {"amount": 1280, "type": "差旅费", "status": "审核中"},
    "R20260801002": {"amount": 360, "type": "办公用品", "status": "已打款"},
}


def query_leave_balance(args: dict) -> dict:
    employee_id = str(args.get("employee_id", "")).strip()
    balance = LEAVE_BALANCES.get(employee_id)
    if not balance:
        return {"error": f"未找到员工 {employee_id},请核对工号。"}
    return {"employee_id": employee_id, **balance}


def query_reimbursement_status(args: dict) -> dict:
    reimbursement_id = str(args.get("reimbursement_id", "")).strip()
    item = REIMBURSEMENTS.get(reimbursement_id)
    if not item:
        return {"error": f"未找到报销单 {reimbursement_id},请核对单号。"}
    return {"reimbursement_id": reimbursement_id, **item}


TOOLS = [
    ToolSpec(
        name="query_leave_balance",
        description="按工号查询年假、病假余额与加班小时数",
        args_schema={
            "employee_id": {
                "type": "string",
                "required": True,
                "description": "员工工号,如 E1001",
            }
        },
        handler=query_leave_balance,
    ),
    ToolSpec(
        name="query_reimbursement_status",
        description="按报销单号查询报销进度",
        args_schema={
            "reimbursement_id": {
                "type": "string",
                "required": True,
                "description": "报销单号,如 R20260801001",
            }
        },
        handler=query_reimbursement_status,
    ),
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
        # 确定性预检:命中转人工关键词,不花 LLM 调用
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

Write-File "backend\app\services\sessions.py" @'
from datetime import timedelta
from uuid import UUID

from fastapi import HTTPException, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.models import Conversation, Message, MessageRole, utcnow
from app.services.agent.graph import run_agent


def get_owned_conversation_or_404(
    db: Session, conversation_id: UUID, user_id: UUID
) -> Conversation:
    """按属主查询会话;不存在或不属于该用户一律 404(不泄露资源存在性)。"""
    conv = db.scalar(
        select(Conversation).where(
            Conversation.id == conversation_id,
            Conversation.user_id == user_id,
        )
    )
    if conv is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND, detail="会话不存在"
        )
    return conv


def _recent_history(db: Session, conversation_id: UUID, limit: int = 6) -> list[dict]:
    rows = db.scalars(
        select(Message)
        .where(Message.conversation_id == conversation_id)
        .order_by(Message.created_at.desc(), Message.id.desc())
        .limit(limit)
    ).all()
    return [{"role": m.role.value, "content": m.content} for m in reversed(rows)]


def add_message_with_agent(
    db: Session, conv: Conversation, content: str, llm=None
) -> tuple[Message, Message]:
    """写入用户消息,跑 Agent 链路生成回复(intent / sources / tool_calls 一并落库)。"""
    now = utcnow()
    history = _recent_history(db, conv.id)

    user_msg = Message(
        conversation_id=conv.id,
        role=MessageRole.user,
        content=content,
        created_at=now,
    )
    db.add(user_msg)

    if conv.title == "新会话":
        conv.title = content[:30]

    result = run_agent(conv.industry, content, history=history, llm=llm)
    assistant_msg = Message(
        conversation_id=conv.id,
        role=MessageRole.assistant,
        content=result.get("reply") or "抱歉,暂时无法回复,请稍后再试。",
        intent=result.get("intent"),
        sources=result.get("sources"),
        tool_calls=result.get("tool_calls"),
        # 回复比用户消息晚 1 微秒,保证按时间排序时顺序确定
        created_at=now + timedelta(microseconds=1),
    )
    db.add(assistant_msg)

    conv.updated_at = now
    db.commit()
    db.refresh(user_msg)
    db.refresh(assistant_msg)
    return user_msg, assistant_msg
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


def test_hr_tool_registry():
    reg = get_tool_registry("hr")
    assert reg.list() == ["query_leave_balance", "query_reimbursement_status"]


def test_query_order_known():
    reg = get_tool_registry("ecommerce")
    result = reg.get("query_order").handler({"order_id": "20260817001"})
    assert result["status"] == "已发货"
    assert result["tracking_no"] == "SF1234567890"


def test_query_order_unknown():
    reg = get_tool_registry("ecommerce")
    result = reg.get("query_order").handler({"order_id": "999"})
    assert "error" in result


def test_query_leave_balance():
    reg = get_tool_registry("hr")
    result = reg.get("query_leave_balance").handler({"employee_id": "E1001"})
    assert result["annual_leave_remaining"] == 5
    missing = reg.get("query_leave_balance").handler({"employee_id": "X1"})
    assert "error" in missing


def test_query_reimbursement_status():
    reg = get_tool_registry("hr")
    result = reg.get("query_reimbursement_status").handler(
        {"reimbursement_id": "R20260801002"}
    )
    assert result["status"] == "已打款"
'@

Write-File "backend\tests\conftest.py" @'
import os

# 必须在导入 app 模块之前设置,让测试默认跑在 SQLite 内存库上
os.environ.setdefault("DATABASE_URL", "sqlite+pysqlite:///:memory:")

# 测试与开发者机器上的密钥无关:强制关闭外部 LLM/向量服务。
# 需要 Key 的测试通过 monkeypatch 显式注入 FakeLLM / DeterministicEmbedder。
os.environ["DEEPSEEK_API_KEY"] = ""
os.environ["SILICONFLOW_API_KEY"] = ""

import pytest
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool


def _make_test_engine():
    url = os.environ["DATABASE_URL"]
    if url.startswith("sqlite"):
        return create_engine(
            url,
            connect_args={"check_same_thread": False},
            poolclass=StaticPool,
        )
    return create_engine(url, pool_pre_ping=True)


@pytest.fixture()
def db_session():
    from app.models import Base

    engine = _make_test_engine()
    Base.metadata.create_all(engine)
    testing_session = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)
    session = testing_session()
    try:
        yield session
    finally:
        session.close()
        Base.metadata.drop_all(engine)
        engine.dispose()


@pytest.fixture()
def client(db_session):
    from fastapi.testclient import TestClient

    from app.core.db import get_db
    from app.main import app

    def override_get_db():
        yield db_session

    app.dependency_overrides[get_db] = override_get_db
    with TestClient(app) as c:
        yield c
    app.dependency_overrides.clear()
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


def test_keyword_precheck_escalates_without_llm():
    result = run_agent("hr", "我要转人工!", llm=None)
    assert result["intent"] == "escalate"
    assert result["needs_escalation"] is True
    assert "转接人工" in result["reply"]


def test_route_to_greet():
    fake = FakeLLM(route={"intent": "greet", "confidence": 0.9})
    result = run_agent("hr", "你好", llm=fake)
    assert result["intent"] == "greet"
    assert result["reply"] == get_industry("hr").greeting


def test_rag_answer_with_sources():
    fake = FakeLLM(route={"intent": "rag_qa", "confidence": 0.9})
    result = run_agent("hr", "年假怎么算", llm=fake)
    assert result["intent"] == "rag_qa"
    assert result["sources"]
    assert result["reply"]
    assert result["reply"] != get_industry("hr").fallback


def test_reviewer_retries_then_passes():
    fake = FakeLLM(
        route={"intent": "rag_qa", "confidence": 0.9},
        replies=["", "根据知识库,年假五天。[1]"],
    )
    result = run_agent("hr", "年假几天", llm=fake)
    assert fake.chat_calls == 2
    assert result["retries"] == 1
    assert "年假五天" in result["reply"]


def test_reviewer_escalates_after_two_failures():
    fake = FakeLLM(
        route={"intent": "rag_qa", "confidence": 0.9},
        replies=["", ""],
    )
    result = run_agent("hr", "年假几天", llm=fake)
    assert result["retries"] >= 2
    assert result["needs_escalation"] is True
    assert result["reply"] == get_industry("hr").fallback


def test_fallback_without_llm():
    result = run_agent("hr", "随便聊聊", llm=None)
    assert result["intent"] == "fallback"
    assert result["reply"] == get_industry("hr").fallback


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
        "/api/sessions", json={"industry": "hr"}, headers=headers
    ).json()["id"]
    msg = client.post(
        f"/api/sessions/{sid}/messages",
        json={"content": "年假几天"},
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
            {"tool": "query_leave_balance", "args": {"employee_id": "E1001"}},
        ],
        replies=["您当前剩余年假 5 天,病假 3 天。"],
    )
    monkeypatch.setattr(graph_mod, "get_llm", lambda: fake)

    resp = client.post(
        "/api/auth/register", json={"username": "tooluser", "password": "secret123"}
    )
    token = resp.json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}

    sid = client.post(
        "/api/sessions", json={"industry": "hr"}, headers=headers
    ).json()["id"]
    msg = client.post(
        f"/api/sessions/{sid}/messages",
        json={"content": "我还有几天年假"},
        headers=headers,
    )
    assert msg.status_code == 201
    msgs = msg.json()
    assert msgs[1]["intent"] == "tool_query"
    assert msgs[1]["tool_calls"]
    assert msgs[1]["tool_calls"][0]["tool"] == "query_leave_balance"
'@

Write-File "docs\superpowers\specs\2026-08-18-task7-tools-design.md" @'
# Task 7 设计:工具系统

> 日期:2026-08-18 · 状态:已确认

## 1. 目标

工具注册表(每行业可插拔)+ 三个只读工具(query_order / query_leave_balance / query_reimbursement_status)
+ 种子数据 + Agent 工具节点(规划 → 执行 → 格式化)+ 审查升级。

## 2. 关键设计

- ToolSpec(name / description / args_schema / handler);ToolRegistry 按行业 importlib 加载,进程级缓存;
- 工具 = 纯函数,LLM 只"调用"不"执行",安全且可单测;
- 工具节点三步:规划器选工具填参数 → handler 返回真实数据 → 格式化器说人话;
- 审查:tool_query 必须有 tool_calls;结果含 status 时状态值必须出现在回答;重试回 tool 节点;
- 种子数据:订单 3 条 / 员工 2 人 / 报销 2 笔,确定性可测。

## 3. 文件

- app/tools/{base,registry}.py
- industry_configs/{ecommerce,hr}/tools.py
- graph.py(tool 节点 + 审查 + 重试目标)
- tests/test_tools.py + test_agent.py 更新(FakeLLM 脚本化)

## 4. 验收

pytest 全绿(离线);配 Key 后问订单/年假返回真实数据;提交 feat: tool agents with seed data。
'@

Write-File "docs\superpowers\plans\2026-08-18-task7-tools-plan.md" @'
# Task 7 实施计划:工具系统

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** 工具注册表 + 三工具 + 种子数据 + Agent 工具节点,提交 `feat: tool agents with seed data`。

## Task 7.1:工具基座

- Create: `backend/app/tools/{__init__,base,registry}.py`

## Task 7.2:行业工具 + 种子数据

- Create: `backend/industry_configs/ecommerce/tools.py`
- Create: `backend/industry_configs/hr/tools.py`

## Task 7.3:Agent 工具节点 + 审查升级

- Modify: `backend/app/services/agent/graph.py`
- Modify: `backend/app/services/sessions.py`(落库 tool_calls)

## Task 7.4:测试 + 冒烟 + 提交

- Create: `backend/tests/test_tools.py`
- Modify: `backend/tests/test_agent.py`
- 补丁脚本:pytest(离线)→ PG 尽力复跑 → git commit → 留档

---

## 状态

- [x] 用户确认 spec
- [x] 生成补丁脚本 `task7-tools.ps1`
- [ ] 用户运行脚本,测试全绿,提交成功
'@

# 2. 脚本留档(在 git add 前复制)
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task7-tools.ps1") -Force

# 3. SQLite 测试(离线)
$python = Join-Path $backend ".venv\Scripts\python.exe"
if (-not (Test-Path $python)) {
    throw "未找到虚拟环境 $python,请先运行 task1-scaffold.ps1"
}
Write-Host "==> 运行测试(SQLite 内存库,无网络依赖)..."
Push-Location $backend
try {
    & $python -m pytest tests
    if ($LASTEXITCODE -ne 0) { throw "SQLite 测试失败,已中止,不提交 git" }
}
finally {
    Pop-Location
}

# 4. PostgreSQL 全量复跑(尽力而为)
Write-Host "==> 尝试 PostgreSQL 全量复跑..."
$pgOk = $false
Push-Location $root
try {
    docker compose up -d postgres 2>$null
    if ($LASTEXITCODE -ne 0) { throw "docker compose 启动失败" }

    $ready = $false
    for ($i = 0; $i -lt 30; $i++) {
        docker compose exec -T postgres pg_isready -U agent -d agent_db 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { $ready = $true; break }
        Start-Sleep -Seconds 2
    }
    if (-not $ready) { throw "PostgreSQL 60 秒内未就绪" }
    Write-Host "  PostgreSQL 已就绪"

    $exists = docker compose exec -T postgres psql -U agent -d agent_db -tAc "SELECT 1 FROM pg_database WHERE datname='agent_test'"
    if ($exists -notmatch "1") {
        docker compose exec -T postgres psql -U agent -d agent_db -c "CREATE DATABASE agent_test"
        if ($LASTEXITCODE -ne 0) { throw "创建 agent_test 库失败" }
    }

    Push-Location $backend
    try {
        $env:DATABASE_URL = "postgresql+psycopg://agent:agent@localhost:5432/agent_test"
        & $python -m pytest tests
        if ($LASTEXITCODE -eq 0) { $pgOk = $true }
    }
    finally {
        Remove-Item Env:DATABASE_URL -ErrorAction SilentlyContinue
        Pop-Location
    }
}
catch {
    Write-Warning "PostgreSQL 复跑未执行(Docker 未运行或启动失败):$_"
}
if ($pgOk) {
    Write-Host "  PostgreSQL 全量复跑通过(agent_test 库)"
}
else {
    Write-Warning "跳过 PostgreSQL 复跑(SQLite 测试已通过)。Docker 可用后手动执行:docker compose up -d postgres"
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
    git commit -m "feat: tool agents with seed data"
    if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
}
finally {
    Pop-Location
}

# 6. 摘要 + 演示
Write-Host ""
Write-Host "=============================================="
Write-Host " Task 7 完成!"
Write-Host "=============================================="
Write-Host "项目目录: $root"
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "演示(配置 DEEPSEEK_API_KEY 后):"
Write-Host '  HR 会话发:我还有几天年假 → 工具返回 5 天并落库 tool_calls'
Write-Host '  电商会话发:我的订单 20260817001 到哪了 → 返回已发货 + 顺丰单号'
Write-Host "  未配 Key:依旧兜底降级,不影响其它功能。"
Write-Host ""
Write-Host "下一步:Task 8 转人工 + 工单状态机 + 客服工作台 API。"
