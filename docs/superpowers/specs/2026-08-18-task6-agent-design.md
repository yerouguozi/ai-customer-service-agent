# Task 6 设计:LangGraph 客服链路

> 日期:2026-08-18 · 状态:已确认

## 1. 目标

占位回复 → 多 Agent 链路:路由(关键词预检 + LLM 分类)→ RAG 回答 / 兜底 / 转人工 → 确定性审查(重试 ≤2 → 转人工)。
接口行为不变,同步回复,SSE 留 Task 10。

## 2. 关键设计

- 关键词预检免费确定,LLM 分类灵活,confidence < 0.5 → fallback;
- 审查员只做确定性检查(回复非空 / rag_qa 必有引用 / 无占位标记),不用 LLM 审 LLM;
- LLM 抽象:DeepSeekLLM(超时 + 指数退避),无 Key → get_llm()=None → 兜底;
- add_message_with_agent 替换占位,历史注入最近 6 条,回复带 intent/sources 落库;
- needs_escalation 标记本 Task 写入,工单创建在 Task 8。

## 3. 测试

关键词预检 / 路由分发 / RAG 带引用 / 审查重试后通过 / 审查耗尽转人工 /
无 Key 兜底 / 工具占位 / API 集成(FakeLLM monkeypatch)。

## 4. 验收

pytest 全绿(离线);配 Key 可真实聊天;提交 feat: multi-agent chat pipeline。