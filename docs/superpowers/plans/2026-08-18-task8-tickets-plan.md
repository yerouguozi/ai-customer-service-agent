# Task 8 实施计划:转人工 + 工单状态机 + 客服工作台

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** 转人工闭环 + 状态机 + 工作台 API + 迁移 0002,提交 `feat: escalation and ticket workflow`。

## Task 8.1:模型 + 迁移

- Modify: `backend/app/models.py`(+resolution_note)
- Create: `backend/alembic/versions/0002_ticket_resolution_note.py`

## Task 8.2:状态机服务

- Create: `backend/app/services/tickets.py`

## Task 8.3:工作台 API + 手动转人工

- Create: `backend/app/schemas/ticket.py`、`backend/app/api/tickets.py`
- Modify: `backend/app/api/sessions.py`、`backend/app/main.py`

## Task 8.4:自动转人工接线

- Modify: `backend/app/services/sessions.py`

## Task 8.5:测试 + 冒烟 + 提交

- Modify: `backend/tests/test_migrations.py`(断言 resolution_note 列)
- Create: `backend/tests/test_tickets.py`
- 补丁脚本:pytest(离线)→ PG 尽力复跑 → git commit → 留档

---

## 状态

- [x] 用户确认 spec
- [x] 生成补丁脚本 `task8-tickets.ps1`
- [ ] 用户运行脚本,测试全绿,提交成功