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