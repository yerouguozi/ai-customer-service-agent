# Task 6 实施计划:LangGraph 客服链路

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** 路由 / RAG / 审查 / 转人工,替换占位回复,提交 `feat: multi-agent chat pipeline`。

## Task 6.1:LLM 抽象

- Modify: `backend/app/core/config.py` / `backend/.env.example` / `backend/pyproject.toml`(+langgraph)
- Create: `backend/app/services/agent/{__init__,llm}.py`

## Task 6.2:LangGraph 图

- Create: `backend/app/services/agent/graph.py`(7 节点 + 条件边 + run_agent)

## Task 6.3:接入消息接口

- Modify: `backend/app/services/sessions.py`(add_message_with_agent)
- Modify: `backend/app/api/sessions.py`(换函数)
- Modify: `backend/tests/test_sessions.py`(消息测试改兜底断言)

## Task 6.4:测试 + 冒烟 + 提交

- Create: `backend/tests/test_agent.py`
- 补丁脚本:pip install -e → pytest(离线)→ PG 尽力复跑 → git commit → 留档

---

## 状态

- [x] 用户确认 spec
- [x] 生成补丁脚本 `task6-agent.ps1`
- [ ] 用户运行脚本,测试全绿,提交成功