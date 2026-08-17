# Task 1 实施计划:项目骨架 + 数据模型 + Alembic + PostgreSQL

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** 搭建 FastAPI + SQLAlchemy + Alembic 骨架,四个核心模型,PostgreSQL compose 环境,测试全绿并提交。

---

## Task 1.1:项目骨架与配置

**Files:**
- Create: `backend/pyproject.toml`
- Create: `backend/.env.example`
- Create: `backend/app/core/config.py`(pydantic-settings)
- Create: `backend/app/core/db.py`(engine + SessionLocal)
- Create: `backend/app/main.py`(FastAPI + /api/health)
- Create: `docker-compose.yml`(postgres:17-alpine + healthcheck + pgdata)
- Create: `.gitignore`、`README.md`

## Task 1.2:核心数据模型

**Files:**
- Create: `backend/app/models.py`(4 枚举 + 4 表 + 可移植类型 + 关系)
- Create: `backend/tests/conftest.py`(环境变量 + SQLite 内存库 fixture)
- Create: `backend/tests/test_models.py`(默认值 / 唯一约束 / 级联 / UUID)
- Create: `backend/tests/test_health.py`(/api/health 200)

## Task 1.3:Alembic 迁移

**Files:**
- Create: `backend/alembic.ini`
- Create: `backend/alembic/env.py`(从 app 配置读 DATABASE_URL)
- Create: `backend/alembic/script.py.mako`
- Create: `backend/alembic/versions/0001_initial.py`(手工编写四张表)
- Create: `backend/tests/test_migrations.py`(upgrade head 冒烟)

## Task 1.4:冒烟 + 提交

补丁脚本行为:
1. 检查项目目录未初始化;
2. 建目录树,写全部文件(UTF-8 无 BOM);
3. 建 venv + `pip install -e ".[dev]"`;
4. `python -m pytest -q`(SQLite);
5. 尽力:`docker compose up -d postgres` → 等待 ready → 在 `agent_test` 库全量复跑;
6. `git init` → `git add -A` → `git commit -m "feat: project scaffold with models and alembic"`;
7. 脚本自身复制到 `scripts/patches/` 留档。

---

## 状态

- [x] 用户确认 spec
- [x] 生成补丁脚本 `task1-scaffold.ps1`
- [ ] 用户运行脚本,测试全绿,提交成功