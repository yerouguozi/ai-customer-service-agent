# task20-wrapup.ps1
# Task 20:收尾(检索指标报告 + README 中英 + 推送)
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task20-wrapup.ps1
#
# 前置条件:Task 19 已提交。

$ErrorActionPreference = "Stop"

# 中文控制台显示(Windows PowerShell 5.1 兼容;本文件必须保持 UTF-8 带 BOM)
try { & chcp 65001 | Out-Null } catch { }
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$root = "C:\Users\huiyi\project_agent\ai-customer-service-agent"
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Write-File {
    param([string]$Path, [string]$Content)
    $full = Join-Path $root $Path
    $dir = Split-Path $full -Parent
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    [System.IO.File]::WriteAllText($full, $Content, $utf8NoBom)
    Write-Host "  created: $Path"
}

Write-Host "=============================================="
Write-Host " Task 20:收尾"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1。"
}
$backend = Join-Path $root "backend"
$log = git -C $root log --oneline
if (-not ($log -match "answer quality judge")) {
    throw "未检测到 Task 19 提交,请先运行 task19-judge.ps1。"
}

# 1. 写文件
Write-Host "==> 写入指标报告与 README..."

Write-File "docs\retrieval-metrics.md" @'
# 检索质量指标回归报告

> 日期:2026-08-31 · 状态:运行 `eval_retrieval` 后填写真实数字

## 背景

把"检索能搜到"升级为"可量化调优":每一步优化都对应固定评测集上的指标变化。
本文档是简历/面试中"量化结果"的载体。

## 五阶段

| 阶段 | 说明 |
| --- | --- |
| A 纯向量 | 无标题增强、无客服加权(embed_title=False,boost 关闭) |
| B +标题增强 | 嵌入"标题 + 正文",修复"标题含关键词但正文不含"的检索失效 |
| C +客服加权 | `客服-` 前缀文档相似度 ×1.15(可配置) |
| D +BM25混合 | 向量 + BM25(jieba 分词)按 RRF(k=60)融合 |
| E +Rerank | SiliconFlow bge-reranker-v2-m3 精排(需 Key) |

## 指标定义

- **Recall@k**:相关文档是否进入前 k;
- **MRR**:第一个相关文档位置的倒数均值;
- **NDCG@k**:按位置的归一化折损累积增益。

## 运行

```powershell
cd backend
.\.venv\Scripts\python.exe -m scripts.eval_retrieval --k 5
```

配了 `SILICONFLOW_API_KEY` 时跑全 5 阶段(真实向量 + 真实重排)。

## 结果表(运行后填写)

| 阶段 | Recall@5 | MRR | NDCG@5 |
| --- | --- | --- | --- |
| A 纯向量 |  |  |  |
| B +标题增强 |  |  |  |
| C +客服加权 |  |  |  |
| D +BM25混合 |  |  |  |
| E +Rerank |  |  |  |

## 诚实说明

- BM25 使用 `rank_bm25` + jieba 分词;
- 无 SiliconFlow Key 时向量为本地确定性降级(排序精度有限,召回仍可回归);
- Rerank 阶段依赖 Key,失败自动降级为原顺序。
'@

Write-File "README.md" @'
# 通用 AI 客服 Agent 平台

可配置行业的 AI 客服 Agent 平台。当前形态:**电商客服**,后端支持按行业目录扩展。

## 特性

**对话与推理**

- **多 Agent 客服链路**:意图路由(身份/定义/关键词三层预检 + LLM 分类)→ RAG 问答 / 工具查询 → 确定性审查(防幻觉,重试 ≤2 → 转人工);
- **多轮交互**:工具缺参主动反问、补齐后自动重试;写操作(申请退款)确认后执行,拒绝即取消;
- **工单闭环**:自动/手动转人工 → 工单状态机(open → in_progress → resolved → closed)→ 客服工作台;超时工单自动升级。

**检索与知识**

- **RAG 防幻觉**:标题分块 + 标题增强检索 + 客服文档加权 + **BM25 混合召回(RRF)** + 重排(可降级),回答必须带引用来源;
- **指标回归**:Recall@k / MRR / NDCG 分阶段评测,优化有据可依。

**评测**

- 离线评测:意图准确率 / 解决率 / 转人工精确率召回率;
- 在线评测:👍/👎 + 已解决 + 工单指标;
- **LLM judge**:回答质量多维评分(准确/完整/礼貌/引用),与人工标注校准一致率。

**工程化**

- **SSE token 级流式**(真·打字机);Redis 会话缓存(异常静默降级);滑动窗口消息限流;
- **Docker 一键部署**(postgres + backend + frontend,启动自动迁移,SSE 关缓冲);
- **GitHub Actions CI**:SQLite 回归 + PostgreSQL 全量测试 + 前端构建;
- **优雅降级**:无 LLM Key、无向量 Key、无 Redis、无 PG 时功能照常。

## 架构

```mermaid
graph TD
    UI[React 前端] -->|/api| API[FastAPI]
    API --> AGENT[LangGraph 客服链路]
    AGENT --> ROUTE[意图路由]
    ROUTE --> RAG[RAG 问答]
    ROUTE --> TOOL[工具查询]
    ROUTE --> ESC[转人工]
    RAG --> REVIEW[审查员]
    TOOL --> REVIEW
    REVIEW -->|重试耗尽| ESC
    ESC --> TICKET[工单状态机]
    API --> EVAL[评测/judge]
    RAG --> KB[(知识库)]
    API --> DB[(PostgreSQL)]
```

设计原则:**工具/检索是事实来源,LLM 是发言人;状态机不交给 LLM;评测先确定性后主观性**。

## 技术栈

| 层 | 技术 |
| --- | --- |
| 后端 | FastAPI · SQLAlchemy · Alembic · LangGraph |
| LLM | DeepSeek(超时 + 指数退避 + 流式) |
| 检索 | bge-m3 向量 · BM25(jieba)· RRF 混合 · 重排 |
| 存储 | PostgreSQL(SQLite 降级)· Redis(可选) |
| 前端 | React · TypeScript · Vite · Nginx |
| 测试/CI | pytest(100+)· GitHub Actions |

## 快速开始

### 方式一:Docker 一键部署

```powershell
Copy-Item .env.example .env   # 填 DEEPSEEK_API_KEY 等
docker compose up -d --build
```

打开 http://localhost:8080。后端启动时自动执行数据库迁移。

### 方式二:本地开发

```powershell
cd backend
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -e ".[dev]"
Copy-Item .env.example .env
python -m alembic upgrade head
python -m uvicorn app.main:app --reload

cd frontend
npm install
npm run dev   # http://localhost:5173
```

没有 PostgreSQL 时,把 `.env` 的 `DATABASE_URL` 改为
`sqlite+pysqlite:///./data/agent.db` 并重新迁移,即可用 SQLite 开发。

## 环境变量

| 变量 | 默认 | 说明 |
| --- | --- | --- |
| DATABASE_URL | postgresql+psycopg://agent:agent@localhost:5432/agent_db | 数据库 |
| JWT_SECRET / JWT_EXPIRE_MINUTES | dev-secret-change-me / 1440 | 鉴权 |
| DEEPSEEK_API_KEY | 空 | LLM(缺省降级) |
| SILICONFLOW_API_KEY | 空 | 向量/重排(缺省本地确定性向量) |
| RAG_CUSTOMER_BOOST | 1.15 | 客服文档检索加权(设 1.0 关闭) |
| REDIS_URL / HISTORY_CACHE_TTL | 空 / 300 | 会话缓存(缺省内存) |
| RATE_LIMIT_MAX / RATE_LIMIT_WINDOW_SECONDS | 10 / 60 | 消息限流 |
| STALE_TICKET_HOURS | 24 | 工单超时升级 |
| SCHEDULER_ENABLED | false | 后台定时任务 |

## 评测与指标

```powershell
cd backend
.\.venv\Scripts\python.exe -m scripts.run_eval --industry ecommerce      # 意图/解决率
.\.venv\Scripts\python.exe -m scripts.eval_retrieval                     # 检索 Recall@k/MRR/NDCG
.\.venv\Scripts\python.exe -m scripts.eval_answer_quality               # LLM judge 一致率
```

检索分阶段指标表见 [docs/retrieval-metrics.md](docs/retrieval-metrics.md)。

## 目录结构

```text
├── backend/
│   ├── app/            # FastAPI + Agent + RAG + 工单 + 评测 + 限流
│   ├── industry_configs/ecommerce/  # 配置 + 知识库 + 工具
│   ├── eval_datasets/  # 评测集(意图/检索/回答质量)
│   ├── alembic/        # 迁移
│   └── tests/          # pytest(100+)
├── frontend/           # React + Vite
├── .github/workflows/  # CI
└── docker-compose.yml
```

## 路线图

阶段一(基础)✅ · 阶段二(生产化)✅ · 阶段三(深化)✅

后续方向:写操作风控、知识库热更新、分布式限流、移动端。
'@

Write-File "README.en.md" @'
# AI Customer Service Agent Platform

A configurable AI customer service agent platform. Current form: **e-commerce customer service**, extensible by industry directories.

## Features

**Conversation & reasoning**

- Multi-agent pipeline: intent routing (identity/definition/keyword prechecks + LLM classification) → RAG Q&A / tools → deterministic reviewer (anti-hallucination, retry ≤2 → escalate);
- Multi-turn interaction: asks for missing params and retries; write operations (refund request) require confirmation, cancelable;
- Ticket loop: auto/manual escalation → state machine (open → in_progress → resolved → closed) → workbench; stale tickets auto-upgraded.

**Retrieval & knowledge**

- RAG with citations: title chunking, title-enhanced retrieval, customer-doc weighting, **BM25 hybrid recall (RRF)**, reranking (degradable);
- Metric regression: Recall@k / MRR / NDCG across optimization stages.

**Evaluation**

- Offline eval: intent accuracy / resolution rate / escalation precision & recall;
- Online: ratings + resolved + ticket metrics;
- **LLM judge**: multi-dimension answer quality scoring, calibrated against human labels.

**Engineering**

- SSE token-level streaming; Redis session cache (silent fallback); sliding-window rate limiting;
- Docker Compose deployment (postgres + backend + frontend, auto-migration, SSE buffering off);
- GitHub Actions CI: SQLite regression + PostgreSQL full tests + frontend build;
- Graceful degradation everywhere.

## Tech Stack

| Layer | Tech |
| --- | --- |
| Backend | FastAPI · SQLAlchemy · Alembic · LangGraph |
| LLM | DeepSeek (timeout + backoff + streaming) |
| Retrieval | bge-m3 vectors · BM25 (jieba) · RRF hybrid · rerank |
| Storage | PostgreSQL (SQLite fallback) · Redis (optional) |
| Frontend | React · TypeScript · Vite · Nginx |
| Tests/CI | pytest (100+) · GitHub Actions |

## Quick Start

### Docker

```powershell
Copy-Item .env.example .env
docker compose up -d --build
```

Open http://localhost:8080. Migrations run automatically.

### Local development

```powershell
cd backend
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -e ".[dev]"
Copy-Item .env.example .env
python -m alembic upgrade head
python -m uvicorn app.main:app --reload

cd frontend
npm install
npm run dev   # http://localhost:5173
```

Without PostgreSQL, set `DATABASE_URL=sqlite+pysqlite:///./data/agent.db` and re-run migrations.

## Eval Scripts

```powershell
cd backend
.\.venv\Scripts\python.exe -m scripts.run_eval --industry ecommerce
.\.venv\Scripts\python.exe -m scripts.eval_retrieval
.\.venv\Scripts\python.exe -m scripts.eval_answer_quality
```

Retrieval metrics report: [docs/retrieval-metrics.md](docs/retrieval-metrics.md).

## Roadmap

Phase 1 (foundation) ✅ · Phase 2 (production) ✅ · Phase 3 (deepening) ✅

Next: write-operation risk control, knowledge hot-reload, distributed rate limiting, mobile.
'@

Write-File "docs\superpowers\specs\2026-08-31-task20-wrapup-design.md" @'
# Task 20 设计:收尾

> 日期:2026-08-31 · 状态:已确认

目标:检索指标报告 docs/retrieval-metrics.md + README 中英更新(阶段三特性与路线图)+ 推送。

提交:docs: retrieval metrics report。
'@

Write-File "docs\superpowers\plans\2026-08-31-task20-wrapup-plan.md" @'
# Task 20 实施计划:收尾

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** 指标报告 + README + 推送,提交 `docs: retrieval metrics report`。

## Task 20.1

- Create: `docs/retrieval-metrics.md`

## Task 20.2

- Modify: `README.md` / `README.en.md`

## Task 20.3

- pytest → commit → push(失败仅警告)

---

## 状态

- [x] 用户确认 spec
- [x] 生成补丁脚本 `task20-wrapup.ps1`
- [ ] 用户运行脚本,测试全绿,提交成功
- [ ] 推送后 CI 全绿,阶段三收官
'@

# 2. 脚本留档
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task20-wrapup.ps1") -Force

# 3. 后端测试(离线)
$python = Join-Path $backend ".venv\Scripts\python.exe"
if (-not (Test-Path $python)) {
    throw "未找到虚拟环境 $python"
}
Write-Host "==> 运行后端测试..."
Push-Location $backend
try {
    & $python -m pytest tests
    if ($LASTEXITCODE -ne 0) { throw "后端测试失败,已中止,不提交" }
}
finally {
    Pop-Location
}

# 4. git 提交
Write-Host "==> git 提交..."
Push-Location $root
try {
    $email = git config user.email
    if (-not $email) {
        Write-Warning "未检测到 git 身份,将在本仓库设置本地身份:Codex <codex@local>"
        git config user.name "Codex"
        git config user.email "codex@local"
    }
    git add -A
    if ($LASTEXITCODE -ne 0) { throw "git add 失败" }
    $staged = git status --porcelain
    if (-not $staged) {
        Write-Host "  没有需要提交的改动,跳过提交"
    }
    else {
        git commit -m "docs: retrieval metrics report"
        if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
    }
}
finally {
    Pop-Location
}

# 5. 推送(失败仅警告)
Write-Host "==> 推送到 GitHub..."
$oldEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
    git push origin main 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Write-Host "  推送成功"
    }
    else {
        Write-Warning "推送失败,可稍后手动执行:git push origin main"
    }
}
finally {
    $ErrorActionPreference = $oldEap
}

# 6. 摘要
Write-Host ""
Write-Host "=============================================="
Write-Host " 项目收官!"
Write-Host "=============================================="
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "收尾动作:"
Write-Host "  1) 跑检索指标并填表:cd $backend;.\.venv\Scripts\python.exe -m scripts.eval_retrieval"
Write-Host "  2) 跑回答质量报告:cd $backend;.\.venv\Scripts\python.exe -m scripts.eval_answer_quality"
Write-Host "  3) 把真实数字填进 docs/retrieval-metrics.md 再提交一次"
Write-Host ""
Write-Host "GitHub Actions 三 job 全绿 = 项目正式收官。"
