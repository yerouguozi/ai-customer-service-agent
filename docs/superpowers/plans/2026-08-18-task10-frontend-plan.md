# Task 10 实施计划:前端 + SSE 流式

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** 四页前端 + CORS + SSE,提交 `feat: frontend chat and workbench`。

## Task 10.1:后端 CORS + SSE

- Modify: `backend/app/main.py`、`backend/app/api/sessions.py`、`backend/tests/test_sessions.py`

## Task 10.2:前端骨架

- Create: `frontend/{index.html,package.json,tsconfig.json,vite.config.ts}`
- Create: `frontend/src/{main.tsx,App.tsx,api.ts,types.ts,styles.css}`

## Task 10.3:登录页 + 聊天页

- Create: `frontend/src/pages/LoginPage.tsx`、`ChatPage.tsx`

## Task 10.4:工作台 + 评测面板

- Create: `frontend/src/pages/WorkbenchPage.tsx`、`EvalPage.tsx`

## Task 10.5:冒烟 + 提交

- 补丁脚本:后端 pytest(离线)→ PG 尽力复跑 → git commit → 留档

---

## 状态

- [x] 用户确认 spec
- [x] 生成补丁脚本 `task10-frontend.ps1`
- [ ] 用户运行脚本,测试全绿,提交成功
- [ ] 用户 npm install && npm run dev 查看效果