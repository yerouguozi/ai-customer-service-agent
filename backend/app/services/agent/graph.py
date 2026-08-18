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