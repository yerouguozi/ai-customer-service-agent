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