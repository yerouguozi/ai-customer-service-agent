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