# Task 2 实施计划:JWT 鉴权 + 三角色权限

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** 注册 / 登录 / 令牌校验 / 三角色权限,全部接口带测试,提交 `feat: jwt auth with user roles`。

---

## Task 2.1:安全基础(密码哈希 + JWT)

- Modify: `backend/pyproject.toml`(+pyjwt;packages include scripts*)
- Modify: `backend/app/core/config.py`(+3 个 jwt 字段)
- Modify: `backend/.env.example`(+JWT_SECRET / JWT_EXPIRE_MINUTES)
- Create: `backend/app/core/security.py`

## Task 2.2:鉴权依赖 + API

- Modify: `backend/app/core/db.py`(+get_db)
- Create: `backend/app/api/__init__.py`、`backend/app/api/deps.py`
- Create: `backend/app/schemas/__init__.py`、`backend/app/schemas/auth.py`
- Create: `backend/app/api/auth.py`(auth_router + users_router)
- Modify: `backend/app/main.py`(挂载 router)

## Task 2.3:CLI 建用户 + 测试

- Create: `backend/scripts/__init__.py`、`backend/scripts/create_user.py`
- Modify: `backend/tests/conftest.py`(+client fixture)
- Create: `backend/tests/test_auth.py`

## Task 2.4:冒烟 + 提交

补丁脚本:前置校验 Task 1 → 写文件 → pip install -e → pytest(SQLite)→ PG 尽力复跑
→ git commit `feat: jwt auth with user roles` → 脚本留档。

---

## 状态

- [x] 用户确认 spec
- [x] 生成补丁脚本 `task2-auth.ps1`
- [ ] 用户运行脚本,测试全绿,提交成功