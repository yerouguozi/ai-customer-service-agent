# Task 1 设计:项目骨架 + 数据模型 + Alembic + PostgreSQL 环境

> 日期:2026-08-17 · 状态:已确认

---

## 1. 目标

搭好整个项目的地基,让后续每个 Task 都在稳定的结构上增量开发:

1. 后端 FastAPI 骨架(`app/` 分层目录 + 健康检查);
2. 四个核心数据模型:User / Conversation / Message / Ticket;
3. Alembic 数据库迁移(首版迁移建全部核心表);
4. Docker Compose 提供 PostgreSQL(带健康检查);
5. 测试基建:conftest + SQLite 内存库测试 + 迁移冒烟测试。

## 2. 不做的事(明确边界)

- 不做鉴权 / 登录(Task 2);
- 不做会话 / 消息 API(Task 3);
- 不做 Agent、RAG、工具、工单逻辑(后续 Task);
- 不做前端、不做 Docker 一键部署全栈(Task 10/11)。

## 3. 技术决策(为什么这么做)

### 3.1 用 pyproject.toml 管理依赖

PEP 621 风格,开发依赖放 `[project.optional-dependencies].dev`。

### 3.2 数据库驱动用 psycopg3(binary)

`postgresql+psycopg://` 是 SQLAlchemy 2.0 推荐的 PG 驱动,对 Python 3.14 支持更好。
SQLite 用内置驱动,零额外依赖。

### 3.3 模型全部用"可移植写法"

| 场景 | SQLite 特有写法 | 我们的可移植写法 |
| --- | --- | --- |
| 主键 | String(36) 存 UUID 字符串 | Uuid 类型(PG 原生 UUID,SQLite 存 CHAR(32)) |
| JSON | 存文本,类型宽松 | JSON 类型(两端行为一致) |
| 枚举 | 无原生枚举 | SAEnum(native_enum=False) → VARCHAR + CHECK |
| 时间 | datetime 无时区 | DateTime(timezone=True) + UTC 生成 |

### 3.4 一上来就配 Alembic,而不是 create_all

表结构变化 = 代码变更 = 版本控制。首版迁移手工编写,不用 autogenerate。

### 3.5 测试用 SQLite 内存库,收尾在 PG 上全量复跑

- 单元/接口测试:SQLite 内存库(StaticPool),快、离线;
- 迁移冒烟测试:临时 SQLite 文件跑 `alembic upgrade head`;
- 收尾:补丁脚本尽力在 Docker PG 上全量复跑,不可用则警告并继续。

## 4. 数据模型(核心表)

类名用 `Conversation`、表名用 `conversations`(避免与 SQLAlchemy 的 Session 混淆)。

- users:id(Uuid PK) / username(unique) / hashed_password / role(customer|agent|admin) / created_at
- conversations:id / user_id FK / industry / title / status(active|escalated|closed) / created_at / updated_at / closed_at
- messages:id / conversation_id FK / role(user|assistant|tool|system) / content / intent / sources(JSON) / tool_calls(JSON) / rating / rated_at / created_at
- tickets:id / conversation_id FK(unique) / user_id FK / assignee_id FK(nullable) / status(open|in_progress|resolved|closed) / priority(low|medium|high) / category / summary / created_at / claimed_at / resolved_at / closed_at

关系:User 1—N Conversation;Conversation 1—N Message(级联删除);Conversation 1—0/1 Ticket。

## 5. 验收标准

1. `python -m pytest` 全绿(SQLite);
2. `alembic upgrade head` 在全新库上可执行,四张表建成;
3. `docker compose up -d postgres` 后 PG healthy;
4. 补丁脚本自动完成:建目录 → 写文件 → 建 venv → 装依赖 → 跑测试 →(尽力 PG 复跑)→ git 提交;
5. 提交信息:`feat: project scaffold with models and alembic`。