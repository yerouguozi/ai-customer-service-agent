from __future__ import annotations

from typing import TypedDict

from langgraph.graph import END, START, StateGraph

from app.rag.pipeline import get_pipeline
from app.services.agent.llm import LLM, get_llm
from app.services.industry.registry import get_industry


class AgentState(TypedDict, total=False):
    industry: str
    user_message: str
    history: list[dict]
    intent: str
    confidence: float
    reply: str
    sources: list[dict]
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

    def tool_placeholder(state: AgentState) -> dict:
        return {
            "reply": "订单/数据查询功能正在接入中(Task 7),请稍后再试,或转人工处理。",
            "needs_escalation": True,
        }

    def fallback(state: AgentState) -> dict:
        return {"reply": cfg.fallback}

    def escalate(state: AgentState) -> dict:
        # 审查员判定转人工时已给出兜底回复,保留它;直接路由过来则用默认文案
        reply = state.get("reply") or "正在为您转接人工客服,请稍候。"
        return {"reply": reply, "needs_escalation": True}

    def review(state: AgentState) -> dict:
        """确定性审查:回复非空、rag_qa 必须有引用、无占位标记。"""
        reply = (state.get("reply") or "").strip()
        sources = state.get("sources") or []
        bad = (not reply) or ("【" in reply)
        if state.get("intent") == "rag_qa" and not sources:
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
        return state["decision"]

    builder = StateGraph(AgentState)
    builder.add_node("route", route)
    builder.add_node("greet", greet)
    builder.add_node("rag", rag)
    builder.add_node("tool", tool_placeholder)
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
        {"pass": END, "retry": "rag", "escalate": "escalate"},
    )
    return builder.compile()


def run_agent(
    industry: str,
    user_message: str,
    history: list[dict] | None = None,
    llm: LLM | None = None,
) -> AgentState:
    """跑一遍客服链路,返回最终状态(含 reply / sources / intent)。"""
    llm = llm if llm is not None else get_llm()
    graph = build_graph(industry, llm)
    initial: AgentState = {
        "industry": industry,
        "user_message": user_message,
        "history": history or [],
        "retries": 0,
    }
    return graph.invoke(initial)