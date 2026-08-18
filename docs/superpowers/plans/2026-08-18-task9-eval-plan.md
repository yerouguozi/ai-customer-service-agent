# Task 9 实施计划:评测系统

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** 离线 + 在线评测 + 指标 API + 迁移 0003,提交 `feat: evaluation harness and metrics`。

## Task 9.1:模型 + 迁移

- Modify: `backend/app/models.py`;Create: `backend/alembic/versions/0003_eval_tables.py`

## Task 9.2:离线评测

- Create: `backend/app/services/evaluation/{__init__,offline}.py`
- Create: `backend/eval_datasets/{ecommerce,hr}.jsonl`
- Create: `backend/scripts/run_eval.py`

## Task 9.3:在线评分 + 指标 API

- Create: `backend/app/services/evaluation/metrics.py`、`backend/app/schemas/evaluation.py`、`backend/app/api/evaluation.py`
- Modify: `backend/app/schemas/session.py`、`backend/app/api/sessions.py`、`backend/app/main.py`

## Task 9.4:测试 + 冒烟 + 提交

- Create: `backend/tests/test_evaluation.py`;Modify: `backend/tests/test_migrations.py`
- 补丁脚本:pytest(离线)→ PG 尽力复跑 → git commit → 留档

---

## 状态

- [x] 用户确认 spec
- [x] 生成补丁脚本 `task9-eval.ps1`
- [ ] 用户运行脚本,测试全绿,提交成功