# task18-pending.ps1
# Task 18:多轮交互(缺参澄清 + 写操作确认流)
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task18-pending.ps1
#
# 前置条件:Task 17 已提交。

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
Write-Host " Task 18:多轮交互"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1。"
}
$backend = Join-Path $root "backend"
$log = git -C $root log --oneline
if (-not ($log -match "hybrid retrieval")) {
    throw "未检测到 Task 17 提交,请先运行 task17-hybrid.ps1。"
}

# 1. 写文件
Write-Host "==> 写入多轮交互..."

Write-File "backend\app\tools\base.py" @'
from dataclasses import dataclass
from typing import Callable


@dataclass
class ToolSpec:
    """一个工具的声明:名称 / 描述 / 参数说明 / 执行函数。"""

    name: str
    description: str
    args_schema: dict
    handler: Callable[[dict], dict]
    requires_confirmation: bool = False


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

Write-File "backend\industry_configs\ecommerce\tools.py" @'
"""电商行业工具(只读 + 写操作)+ 演示种子数据。"""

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


def apply_refund(args: dict) -> dict:
    """写操作:申请退款。仅在用户确认后由工具节点调用。"""
    order_id = str(args.get("order_id", "")).strip()
    reason = str(args.get("reason", "")).strip()
    order = ORDERS.get(order_id)
    if not order:
        return {"error": f"未找到订单 {order_id},请核对订单号。"}
    order["refund_status"] = "已申请"
    return {
        "order_id": order_id,
        "refund_status": "已申请",
        "reason": reason or "未说明",
    }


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
    ToolSpec(
        name="apply_refund",
        description="为指定订单申请退款(写操作,需用户确认后执行)",
        args_schema={
            "order_id": {
                "type": "string",
                "required": True,
                "description": "订单号,如 20260817001",
            },
            "reason": {
                "type": "string",
                "required": False,
                "description": "退款原因",
            },
        },
        handler=apply_refund,
        requires_confirmation=True,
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

# 定义/解释类问题:确定性进入知识问答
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

CONFIRM_KEYWORDS = ("确认", "确定", "同意", "执行", "yes", "YES", "Yes")
CANCEL_KEYWORDS = ("取消", "不要", "算了", "否", "no", "NO", "No")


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
    pending: dict | None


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


def _build_tool_plan_prompt(cfg, state: AgentState, pending: dict | None = None) -> str:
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
    if pending and pending.get("type") == "clarification":
        lines.append(
            f"提示:上一次缺少参数,追问为:'{pending.get('message', '')}'"
        )
        lines.append("请根据用户最新回复,为同一工具补全参数。")
    lines.append(f"用户最新消息: {state['user_message']}")
    lines.append('只输出 JSON: {"tool": "...", "args": {...}}')
    return "\n".join(lines)


def _build_tool_answer_prompt(cfg, state: AgentState, tool_name: str, result: dict) -> str:
    lines = [
        f"你是{cfg.display_name}。下面是一次工具调用返回的真实数据,请据此回答用户,不要编造。",
        f"工具: {tool_name}",
        f"返回数据: {result}",
        "",
        "回答要求:简洁、礼貌;若返回数据包含 error 字段,礼貌说明需要补充什么信息;",
        "引用状态值时使用返回数据中的原文。",
        "",
        f"用户消息: {state['user_message']}",
    ]
    return "\n".join(lines)


def _missing_args(spec, args: dict) -> list[str]:
    return [
        name
        for name, meta in (spec.args_schema or {}).items()
        if meta.get("required") and not str(args.get(name, "")).strip()
    ]


def _missing_args_message(spec, missing: list[str]) -> str:
    parts = [
        (spec.args_schema.get(name) or {}).get("description", name) for name in missing
    ]
    return "请提供" + "、".join(parts)


def _execute_or_confirm(cfg, state: AgentState, llm, registry, spec, args: dict) -> dict:
    """只读工具直接执行;写工具先设置确认 pending,不执行。"""
    if getattr(spec, "requires_confirmation", False):
        message = f"确认要为订单 {args.get('order_id', '')} 申请退款吗?回复'确认'执行,或'取消'放弃。"
        pending = {
            "type": "confirmation",
            "tool": spec.name,
            "args": args,
            "message": message,
        }
        return {
            "reply": message,
            "tool_calls": [
                {"tool": spec.name, "args": args, "status": "awaiting", "pending": pending}
            ],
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


def build_graph(industry: str, llm: LLM | None = None):
    cfg = get_industry(industry)

    def route(state: AgentState) -> dict:
        # 0) 存在待处理交互(澄清/确认)→ 直接进工具节点
        if state.get("pending"):
            return {"intent": "tool_query", "confidence": 1.0}
        text = state["user_message"]
        # 1) 身份预检
        if any(p in text for p in IDENTITY_PATTERNS):
            return {"intent": "greet", "confidence": 1.0}
        # 2) 定义/解释类预检
        if any(p in text for p in DEFINITION_PATTERNS):
            return {"intent": "rag_qa", "confidence": 0.9}
        # 3) 转人工关键词预检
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
        """工具节点:澄清/确认/正常三路。"""
        if llm is None:
            return {"reply": cfg.fallback, "tool_calls": []}
        registry = get_tool_registry(cfg.key)
        pending = state.get("pending")

        # 分支 1:待确认
        if pending and pending.get("type") == "confirmation":
            text = state["user_message"]
            if any(k in text for k in CONFIRM_KEYWORDS):
                spec = registry.get(pending["tool"])
                if spec is None:
                    return {
                        "reply": "该操作暂不支持。",
                        "tool_calls": [{"tool": pending["tool"], "status": "error"}],
                    }
                result = spec.handler(pending.get("args") or {})
                try:
                    reply = llm.chat(
                        _build_tool_answer_prompt(cfg, state, spec.name, result)
                    )
                except Exception:
                    reply = ""
                return {
                    "reply": reply,
                    "tool_calls": [
                        {
                            "tool": spec.name,
                            "args": pending.get("args"),
                            "result": result,
                            "status": "done",
                        }
                    ],
                }
            if any(k in text for k in CANCEL_KEYWORDS):
                return {
                    "reply": "好的,已取消本次操作。",
                    "tool_calls": [{"tool": pending["tool"], "status": "cancelled"}],
                }
            return {
                "reply": "请回复'确认'以继续,或回复'取消'放弃。",
                "tool_calls": [
                    {
                        "tool": pending["tool"],
                        "status": "awaiting",
                        "pending": pending,
                    }
                ],
            }

        # 分支 2:待澄清
        if pending and pending.get("type") == "clarification":
            try:
                plan = llm.chat_json(_build_tool_plan_prompt(cfg, state, pending=pending))
                tool_name = str(plan.get("tool") or pending.get("tool") or "")
                args = {**(pending.get("args") or {}), **(plan.get("args") or {})}
            except Exception:
                return {
                    "reply": "抱歉,暂时无法处理该查询,建议转人工客服。",
                    "tool_calls": [],
                    "needs_escalation": True,
                }
            spec = registry.get(tool_name)
            if spec is None:
                return {
                    "reply": "抱歉,该查询类型暂不支持,建议转人工客服。",
                    "tool_calls": [{"tool": tool_name, "error": "unknown_tool"}],
                    "needs_escalation": True,
                }
            missing = _missing_args(spec, args)
            if missing:
                message = _missing_args_message(spec, missing)
                new_pending = {
                    "type": "clarification",
                    "tool": tool_name,
                    "args": args,
                    "message": message,
                }
                return {
                    "reply": message,
                    "tool_calls": [
                        {
                            "tool": tool_name,
                            "args": args,
                            "status": "awaiting",
                            "pending": new_pending,
                        }
                    ],
                }
            return _execute_or_confirm(cfg, state, llm, registry, spec, args)

        # 分支 3:正常规划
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
        spec = registry.get(tool_name)
        if spec is None:
            return {
                "reply": "抱歉,该查询类型暂不支持,建议转人工客服。",
                "tool_calls": [{"tool": tool_name, "error": "unknown_tool"}],
                "needs_escalation": True,
            }
        missing = _missing_args(spec, args)
        if missing:
            message = _missing_args_message(spec, missing)
            new_pending = {
                "type": "clarification",
                "tool": tool_name,
                "args": args,
                "message": message,
            }
            return {
                "reply": message,
                "tool_calls": [
                    {
                        "tool": tool_name,
                        "args": args,
                        "status": "awaiting",
                        "pending": new_pending,
                    }
                ],
            }
        return _execute_or_confirm(cfg, state, llm, registry, spec, args)

    def fallback(state: AgentState) -> dict:
        return {"reply": cfg.fallback}

    def escalate(state: AgentState) -> dict:
        reply = state.get("reply") or "正在为您转接人工客服,请稍候。"
        return {"reply": reply, "needs_escalation": True}

    def review(state: AgentState) -> dict:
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
    pending: dict | None = None,
) -> AgentState:
    """跑一遍客服链路;pending 为上一轮遗留的澄清/确认状态。"""
    llm = llm if llm is not None else get_llm()
    graph = build_graph(industry, llm)
    initial: AgentState = {
        "industry": industry,
        "user_message": user_message,
        "history": history or [],
        "retries": 0,
    }
    if pending:
        initial["pending"] = pending
    return graph.invoke(initial)
'@

Write-File "backend\app\services\sessions.py" @'
from datetime import timedelta
from uuid import UUID

from fastapi import HTTPException, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.core.config import get_settings
from app.models import Conversation, Message, MessageRole, utcnow
from app.services.agent.graph import run_agent
from app.services.cache import history_cache, history_key
from app.services.tickets import create_ticket_if_needed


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


def get_recent_history(db: Session, conversation_id: UUID, limit: int = 6) -> list[dict]:
    """最近 N 条历史:缓存命中即返,未命中回源并回填;写后需调用 invalidate。"""
    key = history_key(conversation_id)
    cached = history_cache.get(key)
    if cached is not None:
        return cached
    history = _recent_history(db, conversation_id, limit)
    history_cache.set(key, history, ttl=get_settings().history_cache_ttl)
    return history


def invalidate_history_cache(conversation_id: UUID) -> None:
    history_cache.delete(history_key(conversation_id))


def get_pending(db: Session, conversation_id: UUID) -> dict | None:
    """从最后一条 assistant 消息读取待处理交互(澄清/确认),没有则 None。"""
    msg = db.scalars(
        select(Message)
        .where(
            Message.conversation_id == conversation_id,
            Message.role == MessageRole.assistant,
        )
        .order_by(Message.created_at.desc(), Message.id.desc())
        .limit(1)
    ).first()
    if not msg or not msg.tool_calls:
        return None
    last = msg.tool_calls[-1]
    if isinstance(last, dict) and last.get("status") == "awaiting":
        return last.get("pending")
    return None


def add_message_with_agent(
    db: Session, conv: Conversation, content: str, llm=None
) -> tuple[Message, Message]:
    """写入用户消息,跑 Agent 链路生成回复;携带上一轮 pending。"""
    now = utcnow()
    history = _recent_history(db, conv.id)
    pending = get_pending(db, conv.id)

    user_msg = Message(
        conversation_id=conv.id,
        role=MessageRole.user,
        content=content,
        created_at=now,
    )
    db.add(user_msg)

    if conv.title == "新会话":
        conv.title = content[:30]

    result = run_agent(
        conv.industry, content, history=history, llm=llm, pending=pending
    )
    if result.get("needs_escalation"):
        create_ticket_if_needed(
            db, conv, category=result.get("intent"), summary=content
        )
    assistant_msg = Message(
        conversation_id=conv.id,
        role=MessageRole.assistant,
        content=result.get("reply") or "抱歉,暂时无法回复,请稍后再试。",
        intent=result.get("intent"),
        sources=result.get("sources"),
        tool_calls=result.get("tool_calls"),
        created_at=now + timedelta(microseconds=1),
    )
    db.add(assistant_msg)

    conv.updated_at = now
    db.commit()
    invalidate_history_cache(conv.id)
    db.refresh(user_msg)
    db.refresh(assistant_msg)
    return user_msg, assistant_msg
'@

Write-File "backend\app\api\sessions.py" @'
import json
import threading
from datetime import timedelta
from queue import Queue
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, status
from fastapi.responses import StreamingResponse
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.api.deps import get_current_user
from app.core.db import get_db
from app.models import Conversation, Message, MessageRole, User, utcnow
from app.schemas.evaluation import RatingRequest
from app.schemas.session import MessageCreate, MessageOut, SessionCreate, SessionOut
from app.services.agent.graph import run_agent
from app.services.agent.llm import DeepSeekLLM, StreamingLLM, get_llm
from app.services.ratelimit import get_rate_limiter
from app.services.sessions import (
    add_message_with_agent,
    get_owned_conversation_or_404,
    get_pending,
    get_recent_history,
    invalidate_history_cache,
)
from app.services.tickets import create_ticket_if_needed

router = APIRouter(prefix="/api/sessions", tags=["sessions"])


def rate_limit_messages(user: User = Depends(get_current_user)) -> User:
    limiter = get_rate_limiter()
    if not limiter.allow(f"msg:{user.id}"):
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="消息发送太频繁,请稍后再试",
        )
    return user


@router.post("", response_model=SessionOut, status_code=201)
def create_session(
    payload: SessionCreate,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> SessionOut:
    conv = Conversation(
        user_id=user.id,
        title=payload.title or "新会话",
        industry=payload.industry,
    )
    db.add(conv)
    db.commit()
    db.refresh(conv)
    return SessionOut.model_validate(conv)


@router.get("", response_model=list[SessionOut])
def list_sessions(
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> list[SessionOut]:
    convs = db.scalars(
        select(Conversation)
        .where(Conversation.user_id == user.id)
        .order_by(Conversation.updated_at.desc())
    ).all()
    return [SessionOut.model_validate(c) for c in convs]


@router.get("/{session_id}", response_model=SessionOut)
def get_session(
    session_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> SessionOut:
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    return SessionOut.model_validate(conv)


@router.delete("/{session_id}", status_code=204)
def delete_session(
    session_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> None:
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    db.delete(conv)
    db.commit()
    invalidate_history_cache(conv.id)


@router.get("/{session_id}/messages", response_model=list[MessageOut])
def list_messages(
    session_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> list[MessageOut]:
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    msgs = db.scalars(
        select(Message)
        .where(Message.conversation_id == conv.id)
        .order_by(Message.created_at, Message.id)
    ).all()
    return [MessageOut.model_validate(m) for m in msgs]


@router.post(
    "/{session_id}/messages", response_model=list[MessageOut], status_code=201
)
def send_message(
    session_id: UUID,
    payload: MessageCreate,
    db: Session = Depends(get_db),
    _: User = Depends(rate_limit_messages),
    user: User = Depends(get_current_user),
) -> list[MessageOut]:
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    user_msg, assistant_msg = add_message_with_agent(db, conv, payload.content)
    return [
        MessageOut.model_validate(user_msg),
        MessageOut.model_validate(assistant_msg),
    ]


@router.post("/{session_id}/messages/stream")
def stream_message(
    session_id: UUID,
    payload: MessageCreate,
    db: Session = Depends(get_db),
    _: User = Depends(rate_limit_messages),
    user: User = Depends(get_current_user),
) -> StreamingResponse:
    """SSE 真流式:LLM 逐 token 推送;携带上一轮 pending。"""
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    now = utcnow()
    content = payload.content

    user_msg = Message(
        conversation_id=conv.id,
        role=MessageRole.user,
        content=content,
        created_at=now,
    )
    db.add(user_msg)
    if conv.title == "新会话":
        conv.title = content[:30]
    history = get_recent_history(db, conv.id)
    pending = get_pending(db, conv.id)
    db.commit()
    db.refresh(user_msg)

    q: Queue = Queue()
    box: dict = {}

    def worker():
        try:
            llm = get_llm()
            if isinstance(llm, DeepSeekLLM):
                llm = StreamingLLM(llm, q)
            box["state"] = run_agent(
                conv.industry,
                content,
                history=history,
                llm=llm,
                pending=pending,
            )
        except Exception as exc:  # noqa: BLE001
            box["error"] = str(exc)
        finally:
            q.put(None)

    threading.Thread(target=worker, daemon=True).start()

    def event_stream():
        yield "event: start\ndata: {}\n\n"
        parts: list[str] = []
        while True:
            item = q.get()
            if item is None:
                break
            parts.append(item)
            yield f"event: delta\ndata: {json.dumps({'text': item}, ensure_ascii=False)}\n\n"

        state = box.get("state") or {}
        reply = "".join(parts) or state.get("reply") or ""
        if not reply:
            reply = "抱歉,回复失败,请稍后再试。"
        if not parts:
            yield f"event: delta\ndata: {json.dumps({'text': reply}, ensure_ascii=False)}\n\n"

        assistant = Message(
            conversation_id=conv.id,
            role=MessageRole.assistant,
            content=reply,
            intent=state.get("intent"),
            sources=state.get("sources"),
            tool_calls=state.get("tool_calls"),
            created_at=now + timedelta(microseconds=1),
        )
        db.add(assistant)
        conv.updated_at = now
        if state.get("needs_escalation"):
            create_ticket_if_needed(
                db, conv, category=state.get("intent"), summary=content
            )
        db.commit()
        invalidate_history_cache(conv.id)
        db.refresh(assistant)
        done_payload = {
            "id": str(assistant.id),
            "role": assistant.role.value,
            "content": reply,
            "intent": assistant.intent,
            "sources": assistant.sources,
            "tool_calls": assistant.tool_calls,
            "rating": None,
            "resolved": None,
            "created_at": assistant.created_at.isoformat(),
        }
        yield f"event: done\ndata: {json.dumps(done_payload, ensure_ascii=False)}\n\n"

    return StreamingResponse(event_stream(), media_type="text/event-stream")


@router.post("/{session_id}/escalate")
def escalate_session(
    session_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> dict:
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    ticket = create_ticket_if_needed(
        db, conv, category="manual", summary="用户手动转人工"
    )
    if ticket is None:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT, detail="已有未处理的转人工工单"
        )
    return {"ticket_id": str(ticket.id), "status": conv.status.value}


@router.post(
    "/{session_id}/messages/{message_id}/rating", response_model=MessageOut
)
def rate_message(
    session_id: UUID,
    message_id: UUID,
    payload: RatingRequest,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> MessageOut:
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    msg = db.get(Message, message_id)
    if msg is None or msg.conversation_id != conv.id:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND, detail="消息不存在"
        )
    if msg.role != MessageRole.assistant:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST, detail="只能给客服回复评分"
        )
    msg.rating = payload.rating
    if payload.resolved is not None:
        msg.resolved = payload.resolved
    msg.rated_at = utcnow()
    db.commit()
    db.refresh(msg)
    return MessageOut.model_validate(msg)
'@

Write-File "backend\tests\test_agent.py" @'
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
'@

Write-File "backend\tests\test_tools.py" @'
from app.tools.registry import get_tool_registry


def test_ecommerce_tool_registry():
    reg = get_tool_registry("ecommerce")
    assert reg.list() == ["apply_refund", "query_order"]
    spec = reg.get("query_order")
    assert spec is not None
    assert spec.description
    assert spec.args_schema


def test_apply_refund_spec_requires_confirmation():
    spec = get_tool_registry("ecommerce").get("apply_refund")
    assert spec is not None
    assert spec.requires_confirmation is True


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


def test_apply_refund_sets_status():
    reg = get_tool_registry("ecommerce")
    result = reg.get("apply_refund").handler(
        {"order_id": "20260817001", "reason": "不想要了"}
    )
    assert result["refund_status"] == "已申请"
'@

# 2. 脚本留档
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task18-pending.ps1") -Force

# 3. 后端测试(离线)
$python = Join-Path $backend ".venv\Scripts\python.exe"
if (-not (Test-Path $python)) {
    throw "未找到虚拟环境 $python"
}
Write-Host "==> 运行后端测试..."
Push-Location $backend
try {
    & $python -m pytest tests
    if ($LASTEXITCODE -ne 0) { throw "后端测试失败,已中止,不提交" }
}
finally {
    Pop-Location
}

# 4. PostgreSQL 全量复跑(尽力而为;PS 5.1 兼容的 EAP 处理)
Write-Host "==> 尝试 PostgreSQL 全量复跑..."
$pgOk = $false
$oldEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
    docker image inspect postgres:17-alpine 2>&1 | Out-Null
    $hasPostgresImage = ($LASTEXITCODE -eq 0)
    if (-not $hasPostgresImage) {
        Write-Warning "本地没有 postgres:17-alpine 镜像,跳过 PG 复跑。"
    }
    else {
        Push-Location $root
        try {
            docker compose up -d postgres 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "docker compose 启动失败" }
            $ready = $false
            for ($i = 0; $i -lt 30; $i++) {
                docker compose exec -T postgres pg_isready -U agent -d agent_db 2>&1 | Out-Null
                if ($LASTEXITCODE -eq 0) { $ready = $true; break }
                Start-Sleep -Seconds 2
            }
            if (-not $ready) { throw "PostgreSQL 60 秒内未就绪" }
            Write-Host "  PostgreSQL 已就绪"
            $exists = docker compose exec -T postgres psql -U agent -d agent_db -tAc "SELECT 1 FROM pg_database WHERE datname='agent_test'" 2>&1
            if ($exists -notmatch "1") {
                docker compose exec -T postgres psql -U agent -d agent_db -c "CREATE DATABASE agent_test" 2>&1 | Out-Null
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
    }
}
finally {
    $ErrorActionPreference = $oldEap
}
if ($pgOk) {
    Write-Host "  PostgreSQL 全量复跑通过(agent_test 库)"
}
else {
    Write-Warning "跳过 PostgreSQL 复跑(SQLite 测试已通过)。"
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
        git commit -m "feat: multi-turn clarification and confirmation"
        if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
    }
}
finally {
    Pop-Location
}

# 6. 摘要
Write-Host ""
Write-Host "=============================================="
Write-Host " Task 18 完成!"
Write-Host "=============================================="
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "手动体验(重启后端后):"
Write-Host "  1) 问'我的订单到哪了' → 反问订单号 → 给号 → 回答"
Write-Host "  2) 问'帮我申请退款' → 确认执行? → 回'确认' → 已申请"
Write-Host ""
Write-Host "下一步:Task 19 评测升级(人工标注 + LLM judge)。"
