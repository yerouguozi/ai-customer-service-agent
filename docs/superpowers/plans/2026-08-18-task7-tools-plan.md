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