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