# Task 5 实施计划:RAG 管线

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** 分块 → 向量化 → 检索 → 重排,提交 `feat: rag pipeline with retriever abstraction`。

## Task 5.1:分块

- Create: `backend/app/rag/{__init__,chunking}.py`
- Create: `backend/tests/test_chunking.py`

## Task 5.2:向量化 + 检索

- Modify: `backend/app/core/config.py` / `backend/.env.example` / `backend/pyproject.toml`(+httpx)
- Create: `backend/app/rag/embedder.py` / `backend/app/rag/retriever.py`

## Task 5.3:重排 + Pipeline

- Create: `backend/app/rag/reranker.py` / `backend/app/rag/pipeline.py`
- Create: `backend/tests/test_rag.py`

## Task 5.4:调试 API + 冒烟 + 提交

- Create: `backend/app/api/rag.py`;Modify: `backend/app/main.py`
- 补丁脚本:pytest(离线)→ PG 尽力复跑 → git commit → 留档

---

## 状态

- [x] 用户确认 spec
- [x] 生成补丁脚本 `task5-rag.ps1`
- [ ] 用户运行脚本,测试全绿,提交成功