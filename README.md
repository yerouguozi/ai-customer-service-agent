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