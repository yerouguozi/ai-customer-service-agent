# Task 4 实施计划:行业配置注册表 + 双行业知识库

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** 行业配置注册表 + 电商/HR 双知识库,提交 `feat: pluggable industry configs`。

## Task 4.1:配置基础

- Create: `backend/app/services/industry/{__init__,base,registry}.py`
- Create: `backend/industry_configs/{ecommerce,hr}/config.py`

## Task 4.2:电商知识库(复制 164 + 新增 16)

- 复制老项目 docs/knowledge → ecommerce/knowledge
- 新增 16 篇 客服-*.md

## Task 4.3:HR 知识库(24 篇)

- 新增 24 篇 HR-*.md

## Task 4.4:API + 测试

- Create: `backend/app/api/industries.py`
- Modify: `backend/app/main.py`
- Create: `backend/tests/test_industry.py`

## Task 4.5:冒烟 + 提交

补丁脚本:前置校验 → 复制知识库 → 写 40 篇文档 → pytest → PG 尽力复跑
→ git commit `feat: pluggable industry configs` → 留档。

---

## 状态

- [x] 用户确认 spec + 大纲
- [x] 生成补丁脚本 `task4-industry.ps1`
- [ ] 用户运行脚本,测试全绿,提交成功