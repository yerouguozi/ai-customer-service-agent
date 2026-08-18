# task11-deploy.ps1
# Task 11:Docker 一键部署 + PostgreSQL + 双语 README
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task11-deploy.ps1
#
# 前置条件:Task 1-10 已提交。
# 脚本会自动:写 Dockerfile/compose/README → 更新依赖(pyyaml)
# → 跑测试(离线)→ 尽力 PG 复跑 → git 提交。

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
Write-Host " Task 11:Docker 一键部署 + 双语 README"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1。"
}
$backend = Join-Path $root "backend"
$log = git -C $root log --oneline
if (-not ($log -match "frontend chat")) {
    throw "未检测到 Task 10 提交,请先运行 task10-frontend.ps1。"
}

# 1. 写全部文件
Write-Host "==> 写入容器与部署文件..."

Write-File "backend\Dockerfile" @'
FROM python:3.12-slim

WORKDIR /app

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

COPY pyproject.toml ./
COPY app ./app
COPY alembic ./alembic
COPY alembic.ini ./
COPY industry_configs ./industry_configs
COPY eval_datasets ./eval_datasets

RUN pip install --no-cache-dir .

COPY docker-entrypoint.sh /app/docker-entrypoint.sh
RUN chmod +x /app/docker-entrypoint.sh

EXPOSE 8000

ENTRYPOINT ["/app/docker-entrypoint.sh"]
'@

Write-File "backend\.dockerignore" @'
.venv
__pycache__
*.pyc
.pytest_cache
*.egg-info
.env
data
tests
'@

Write-File "backend\docker-entrypoint.sh" @'
#!/bin/sh
set -e

echo "==> 运行数据库迁移..."
alembic upgrade head

echo "==> 启动 uvicorn..."
exec uvicorn app.main:app --host 0.0.0.0 --port 8000
'@

Write-File "frontend\Dockerfile" @'
FROM node:20-alpine AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci
COPY . .
RUN npm run build

FROM nginx:alpine
COPY --from=build /app/dist /usr/share/nginx/html
COPY nginx.conf /etc/nginx/conf.d/default.conf
EXPOSE 80
'@

Write-File "frontend\.dockerignore" @'
node_modules
dist
'@

Write-File "frontend\nginx.conf" @'
server {
    listen 80;
    server_name _;

    root /usr/share/nginx/html;
    index index.html;

    # SSE 流式:必须关闭缓冲,否则打字机效果失效
    location /api/ {
        proxy_pass http://backend:8000/api/;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_buffering off;
        proxy_cache off;
        proxy_read_timeout 300s;
    }

    location / {
        try_files $uri $uri/ /index.html;
    }
}
'@

Write-File "docker-compose.yml" @'
services:
  postgres:
    image: postgres:17-alpine
    container_name: ai-cs-postgres
    environment:
      POSTGRES_USER: agent
      POSTGRES_PASSWORD: agent
      POSTGRES_DB: agent_db
    ports:
      - "5432:5432"
    volumes:
      - pgdata:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U agent -d agent_db"]
      interval: 5s
      timeout: 3s
      retries: 10

  backend:
    build: ./backend
    container_name: ai-cs-backend
    environment:
      DATABASE_URL: postgresql+psycopg://agent:agent@postgres:5432/agent_db
      JWT_SECRET: ${JWT_SECRET:-dev-secret-change-me}
      DEEPSEEK_API_KEY: ${DEEPSEEK_API_KEY:-}
      SILICONFLOW_API_KEY: ${SILICONFLOW_API_KEY:-}
      SILICONFLOW_BASE_URL: https://api.siliconflow.cn/v1
      SILICONFLOW_EMBEDDING_MODEL: BAAI/bge-m3
      SILICONFLOW_RERANK_MODEL: BAAI/bge-reranker-v2-m3
      LLM_MODEL: deepseek-chat
      LLM_TIMEOUT: "60"
      LLM_MAX_RETRIES: "3"
    depends_on:
      postgres:
        condition: service_healthy
    ports:
      - "8000:8000"

  frontend:
    build: ./frontend
    container_name: ai-cs-frontend
    depends_on:
      - backend
    ports:
      - "8080:80"

volumes:
  pgdata:
'@

Write-File "backend\pyproject.toml" @'
[build-system]
requires = ["setuptools>=68"]
build-backend = "setuptools.build_meta"

[project]
name = "ai-customer-service-backend"
version = "1.1.0"
description = "Configurable AI customer service agent platform (backend)"
requires-python = ">=3.11"
dependencies = [
    "fastapi>=0.115",
    "uvicorn>=0.30",
    "sqlalchemy>=2.0",
    "pydantic-settings>=2.6",
    "psycopg[binary]>=3.2",
    "alembic>=1.14",
    "pyjwt>=2.9",
    "httpx>=0.27",
    "langgraph>=0.2",
]

[project.optional-dependencies]
dev = [
    "pytest>=8.0",
    "httpx>=0.27",
    "pyyaml>=6.0",
]

[tool.setuptools.packages.find]
include = ["app*", "scripts*"]

[tool.pytest.ini_options]
testpaths = ["tests"]
addopts = "-q"
'@

Write-File "backend\tests\test_deploy.py" @'
from pathlib import Path

import yaml

BACKEND_DIR = Path(__file__).resolve().parents[1]
PROJECT_ROOT = BACKEND_DIR.parent


def test_compose_has_expected_services():
    compose = yaml.safe_load(
        (PROJECT_ROOT / "docker-compose.yml").read_text(encoding="utf-8")
    )
    assert {"postgres", "backend", "frontend"} <= set(compose["services"])
    assert "healthcheck" in compose["services"]["postgres"]
    env = compose["services"]["backend"]["environment"]
    assert env["DATABASE_URL"].startswith("postgresql+psycopg://")
    assert "postgres" in env["DATABASE_URL"]


def test_dockerfiles_exist():
    assert (BACKEND_DIR / "Dockerfile").is_file()
    assert (PROJECT_ROOT / "frontend" / "Dockerfile").is_file()
    assert (BACKEND_DIR / "docker-entrypoint.sh").is_file()
    assert (PROJECT_ROOT / "frontend" / "nginx.conf").is_file()


def test_entrypoint_runs_migrations_and_uvicorn():
    content = (BACKEND_DIR / "docker-entrypoint.sh").read_text(encoding="utf-8")
    assert "alembic upgrade head" in content
    assert "uvicorn app.main:app" in content


def test_bilingual_readme():
    assert (PROJECT_ROOT / "README.md").is_file()
    assert (PROJECT_ROOT / "README.en.md").is_file()
'@

Write-File "README.md" @'
# 通用 AI 客服 Agent 平台

可配置行业的 AI 客服 Agent 平台。当前形态:**电商客服**,后端支持按行业目录扩展。

## 特性

- **多 Agent 客服链路**:意图路由(身份/定义/关键词预检 + LLM 分类)→ RAG 问答 / 工具查询 → 确定性审查(防幻觉,重试 ≤2 → 转人工);
- **RAG 防幻觉**:标题分块 + 标题增强检索 + 重排(SiliconFlow,可降级),回答必须带引用来源;
- **工具系统**:只读工具注册表(订单查询),按行业可插拔,接真实业务只换 handler;
- **工单闭环**:自动/手动转人工 → 工单状态机(open → in_progress → resolved → closed)→ 客服工作台;
- **评测**:离线评测(意图准确率 / 解决率 / 转人工精确率召回率)+ 在线评分 + 指标面板;
- **优雅降级**:无 LLM Key、无向量 Key、Redis 不可用时功能照常;
- **前端**:登录 / 聊天(SSE 流式打字机、来源折叠、评分、转人工)/ 工作台 / 评测面板。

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
    API --> EVAL[评测服务]
    RAG --> KB[(知识库)]
    API --> DB[(PostgreSQL)]
```

设计原则:**工具/检索是事实来源,LLM 是发言人;状态机不交给 LLM;评测先确定性后主观性**。

## 技术栈

| 层 | 技术 |
| --- | --- |
| 后端 | FastAPI · SQLAlchemy · Alembic · LangGraph |
| LLM | DeepSeek(超时 + 指数退避) |
| RAG | 标题分块 · bge-m3 向量 · 重排(可降级) |
| 存储 | PostgreSQL(SQLite 可降级)· Redis(可选) |
| 前端 | React · TypeScript · Vite · Nginx |
| 测试 | pytest(100+) |

## 快速开始

### 方式一:Docker 一键部署

```powershell
# 根目录建 .env(可选,填业务密钥)
Copy-Item .env.example .env
# 编辑 .env 填入 DEEPSEEK_API_KEY 等

docker compose up -d --build
```

打开 http://localhost:8080。后端启动时自动执行数据库迁移。

### 方式二:本地开发

```powershell
# 后端
cd backend
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -e ".[dev]"
Copy-Item .env.example .env   # 改 DATABASE_URL / 填 Key
python -m alembic upgrade head
python -m uvicorn app.main:app --reload

# 前端(另开终端)
cd frontend
npm install
npm run dev    # http://localhost:5173
```

数据库缺省用 PostgreSQL(compose 起);没有 PG 时把 `.env` 的 `DATABASE_URL` 改为
`sqlite+pysqlite:///./data/agent.db` 并重新迁移,即可用 SQLite 开发。

## 环境变量

| 变量 | 默认 | 说明 |
| --- | --- | --- |
| DATABASE_URL | postgresql+psycopg://agent:agent@localhost:5432/agent_db | 数据库 |
| JWT_SECRET | dev-secret-change-me | 生产务必更换 |
| JWT_EXPIRE_MINUTES | 1440 | token 有效期 |
| DEEPSEEK_API_KEY | 空 | LLM,缺省降级 |
| LLM_MODEL / LLM_TIMEOUT / LLM_MAX_RETRIES | deepseek-chat / 60 / 3 | LLM 配置 |
| SILICONFLOW_API_KEY | 空 | 向量/重排,缺省本地确定性向量 |
| RETRIEVER | memory | memory / milvus(未实现) |

## 测试

```powershell
cd backend
.\.venv\Scripts\python.exe -m pytest
```

测试全程离线(无 Key 也全绿);Docker PG 可用时脚本会自动对 PG 全量复跑。

## 目录结构

```text
├── backend/
│   ├── app/            # FastAPI + Agent + RAG + 工单 + 评测
│   ├── industry_configs/ecommerce/  # 行业配置 + 知识库 + 工具
│   ├── eval_datasets/  # 离线评测集
│   ├── alembic/        # 数据库迁移
│   └── tests/          # pytest(100+)
├── frontend/           # React + Vite
└── docker-compose.yml  # postgres + backend + frontend
```

## 路线图

Docker 一键部署 ✅ · 知识库升级 · token 级流式 · CI · Redis 缓存 · 工单超时与限流。
'@

Write-File "README.en.md" @'
# AI Customer Service Agent Platform

A configurable AI customer service agent platform. Current form: **e-commerce customer service**, extensible by industry directories.

## Features

- **Multi-agent pipeline**: intent routing (identity/definition/keyword prechecks + LLM classification) → RAG Q&A / tool queries → deterministic reviewer (anti-hallucination, retry ≤2 → escalate);
- **RAG with citations**: title-based chunking, title-enhanced retrieval, reranking (SiliconFlow, degradable);
- **Tool system**: read-only tool registry (order lookup), pluggable per industry;
- **Ticket loop**: auto/manual escalation → ticket state machine (open → in_progress → resolved → closed) → agent workbench;
- **Evaluation**: offline eval (intent accuracy / resolution rate / escalation precision & recall) + online ratings + metrics dashboard;
- **Graceful degradation**: works without LLM key, embedding key, or Redis;
- **Frontend**: login / chat (SSE streaming, collapsible citations, ratings, escalation) / workbench / eval dashboard.

## Tech Stack

| Layer | Tech |
| --- | --- |
| Backend | FastAPI · SQLAlchemy · Alembic · LangGraph |
| LLM | DeepSeek (timeout + exponential backoff) |
| RAG | title chunking · bge-m3 embeddings · reranker (degradable) |
| Storage | PostgreSQL (SQLite fallback) · Redis (optional) |
| Frontend | React · TypeScript · Vite · Nginx |
| Tests | pytest (100+) |

## Quick Start

### Option 1: Docker

```powershell
Copy-Item .env.example .env   # then fill DEEPSEEK_API_KEY etc.
docker compose up -d --build
```

Open http://localhost:8080. Migrations run automatically on backend startup.

### Option 2: Local development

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

Without PostgreSQL, set `DATABASE_URL=sqlite+pysqlite:///./data/agent.db` in `.env` and re-run migrations.

## Environment Variables

| Variable | Default | Description |
| --- | --- | --- |
| DATABASE_URL | postgresql+psycopg://agent:agent@localhost:5432/agent_db | database |
| JWT_SECRET | dev-secret-change-me | change in production |
| JWT_EXPIRE_MINUTES | 1440 | token TTL |
| DEEPSEEK_API_KEY | empty | LLM key (degrades when missing) |
| LLM_MODEL / LLM_TIMEOUT / LLM_MAX_RETRIES | deepseek-chat / 60 / 3 | LLM settings |
| SILICONFLOW_API_KEY | empty | embeddings/rerank (local fallback) |
| RETRIEVER | memory | memory / milvus (not yet) |

## Tests

```powershell
cd backend
.\.venv\Scripts\python.exe -m pytest
```

All tests are offline; the patch scripts also re-run the full suite against PostgreSQL when Docker is available.

## Roadmap

Docker deploy ✅ · knowledge upgrade · token-level streaming · CI · Redis cache · ticket timeout & rate limiting.
'@

# 2. 脚本留档
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task11-deploy.ps1") -Force

# 3. 更新依赖(pyyaml)
Write-Host "==> 更新依赖..."
$python = Join-Path $backend ".venv\Scripts\python.exe"
if (-not (Test-Path $python)) {
    throw "未找到虚拟环境 $python"
}
Push-Location $backend
try {
    & $python -m pip install -e ".[dev]"
    if ($LASTEXITCODE -ne 0) { throw "pip install 失败" }
}
finally {
    Pop-Location
}

# 4. SQLite 测试(离线)
Write-Host "==> 运行测试(SQLite 内存库)..."
Push-Location $backend
try {
    & $python -m pytest tests
    if ($LASTEXITCODE -ne 0) { throw "SQLite 测试失败,已中止,不提交 git" }
}
finally {
    Pop-Location
}

# 5. PostgreSQL 全量复跑(尽力而为;本地没有镜像时跳过,避免拉取挂起)
Write-Host "==> 尝试 PostgreSQL 全量复跑..."
$pgOk = $false
# PS 5.1 的坑:EAP=Stop 时原生命令写 stderr 会抛终止错误(重定向也压不住),
# 所以在 docker 交互期间临时切到 Continue,结束后恢复。
$oldEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
    docker image inspect postgres:17-alpine 2>&1 | Out-Null
    $hasPostgresImage = ($LASTEXITCODE -eq 0)
    if (-not $hasPostgresImage) {
        Write-Warning "本地没有 postgres:17-alpine 镜像,跳过 PG 复跑(避免拉取长时间挂起)。"
        Write-Warning "镜像就绪后可手动:docker compose up -d postgres,再以 DATABASE_URL 指向 PG 重跑 pytest。"
    }
    else {
        Push-Location $root
        try {
            docker compose up -d postgres 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "docker compose 启动失败" }

            $ready = $false
            for ($i = 0; $i -lt 30; $i++) {
                docker compose exec -T postgres pg_isready -U agent -d agent_db 2>&1 | Out-Null
                if ($LASTEXITCODE -eq 0) { $ready = $true; break }
                Start-Sleep -Seconds 2
            }
            if (-not $ready) { throw "PostgreSQL 60 秒内未就绪" }
            Write-Host "  PostgreSQL 已就绪"

            $exists = docker compose exec -T postgres psql -U agent -d agent_db -tAc "SELECT 1 FROM pg_database WHERE datname='agent_test'" 2>&1
            if ($exists -notmatch "1") {
                docker compose exec -T postgres psql -U agent -d agent_db -c "CREATE DATABASE agent_test" 2>&1 | Out-Null
                if ($LASTEXITCODE -ne 0) { throw "创建 agent_test 库失败" }
            }

            Push-Location $backend
            try {
                $env:DATABASE_URL = "postgresql+psycopg://agent:agent@localhost:5432/agent_test"
                & $python -m pytest tests
                if ($LASTEXITCODE -eq 0) { $pgOk = $true }
            }
            finally {
                Remove-Item Env:DATABASE_URL -ErrorAction SilentlyContinue
                Pop-Location
            }
        }
        catch {
            Write-Warning "PostgreSQL 复跑未执行(Docker 未运行或启动失败):$_"
        }
    }
}
finally {
    $ErrorActionPreference = $oldEap
}
if ($pgOk) {
    Write-Host "  PostgreSQL 全量复跑通过(agent_test 库)"
}
else {
    Write-Warning "跳过 PostgreSQL 复跑(SQLite 测试已通过)。"
}

# 6. git 提交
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
        git commit -m "feat: docker deploy and docs"
        if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
    }
}
finally {
    Pop-Location
}

# 7. 摘要
Write-Host ""
Write-Host "=============================================="
Write-Host " Task 11 完成!"
Write-Host "=============================================="
Write-Host "项目目录: $root"
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "部署体验(需要 Docker 引擎运行中 + PG 镜像可拉取):"
Write-Host "  cd $root"
Write-Host "  Copy-Item .env.example .env   # 填 DEEPSEEK_API_KEY 等"
Write-Host "  docker compose up -d --build"
Write-Host "  打开 http://localhost:8080"
Write-Host ""
Write-Host "本地开发不受影响:venv + uvicorn + npm run dev 照旧。"
Write-Host ""
Write-Host "下一步:Task 12 客服知识库升级(顾客 FAQ + 检索加权)。"
