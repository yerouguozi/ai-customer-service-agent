# Task 3 实施计划:会话与消息 API

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** 会话 / 消息 CRUD + 所有权隔离 + 占位回复通道,全部带测试,提交 `feat: session and message APIs`。

---

## Task 3.1:Schema 与业务服务

- Create: `backend/app/schemas/session.py`
- Create: `backend/app/services/__init__.py`
- Create: `backend/app/services/sessions.py`
  - `get_owned_conversation_or_404`
  - `add_message_with_stub_reply`(标题前 30 字 + 时间戳 +1µs)

## Task 3.2:API 端点

- Create: `backend/app/api/sessions.py`
- Modify: `backend/app/main.py`(挂载 sessions router)

## Task 3.3:测试

- Create: `backend/tests/test_sessions.py`

## Task 3.4:冒烟 + 提交

补丁脚本:前置校验 Task 1/2 → 写文件 → pytest(SQLite)→ PG 尽力复跑
→ git commit `feat: session and message APIs` → 脚本留档。

---

## 状态

- [x] 用户确认 spec
- [x] 生成补丁脚本 `task3-sessions.ps1`
- [ ] 用户运行脚本,测试全绿,提交成功