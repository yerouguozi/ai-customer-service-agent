# Task 8 设计:转人工 + 工单状态机 + 客服工作台

> 日期:2026-08-18 · 状态:已确认

## 1. 目标

转人工闭环:自动/手动建单 → 会话 escalated → 工作台接单/退回/解决/关闭/重开;
首次增量迁移(Alembic 0002,tickets.resolution_note)。

## 2. 状态机(纯代码)

open → in_progress(claim)→ resolved(resolve,写备注)→ closed(close);
resolved → in_progress(reopen);in_progress → open(unclaim)。
非法迁移 ValueError → 409。LLM 只出 needs_escalation 信号,流转由代码决定。

## 3. 权限

工作台:agent/admin;resolve/close/reopen 仅接单人或 admin;unclaim 仅接单人;
手动转人工:会话属主。

## 4. API

GET /api/tickets(队列)/ {id} / {id}/conversation;POST claim/unclaim/resolve/close/reopen;
POST /api/sessions/{id}/escalate。

## 5. 自动接线

add_message_with_agent:needs_escalation → create_ticket_if_needed(不重复建单)。

## 6. 测试

手动建单/重复 409/非属主 404/接退解决关闭全流程/顾客 403/非法迁移 409/
他人工单 403/对话查看/投诉自动建单。

## 7. 验收

pytest 全绿;迁移 0002 可升降;提交 feat: escalation and ticket workflow。