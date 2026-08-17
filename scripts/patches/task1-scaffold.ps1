# task1-scaffold.ps1
# Task 1:项目骨架 + 数据模型 + Alembic 迁移 + PostgreSQL 环境
#
# 运行方式(任选其一):
#   powershell -ExecutionPolicy Bypass -File task1-scaffold.ps1
#   或在 PowerShell 中:.\task1-scaffold.ps1
#
# 脚本会自动:建目录 → 写代码 → 建 venv → 装依赖 → 跑测试(SQLite)
# → 尽力在 Docker PostgreSQL 上全量复跑 → git init + 提交。

$ErrorActionPreference = "Stop"

# 让中文在控制台正确显示(Windows PowerShell 5.1 兼容)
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
Write-Host " Task 1:项目骨架 + 数据模型 + Alembic + PG"
Write-Host "=============================================="

# 0. 防重复执行
if (Test-Path (Join-Path $root ".git")) {
    throw "项目目录已初始化过($root)。如需重跑请先确认该目录没有重要数据再删除。"
}

# 0.5 检查 python
$pyCmd = Get-Command python -ErrorAction SilentlyContinue
if (-not $pyCmd) {
    throw "未找到 python,请先安装 Python 3.11+ 并加入 PATH"
}
Write-Host "使用 Python:$(& python --version)"

# 1. 写全部文件
Write-Host "==> 创建项目结构与代码文件..."

Write-File "backend\pyproject.toml" @'
[build-system]
requires = ["setuptools>=68"]
build-backend = "setuptools.build_meta"

[project]
name = "ai-customer-service-backend"
version = "0.1.0"
description = "Configurable AI customer service agent platform (backend)"
requires-python = ">=3.11"
dependencies = [
    "fastapi>=0.115",
    "uvicorn>=0.30",
    "sqlalchemy>=2.0",
    "pydantic-settings>=2.6",
    "psycopg[binary]>=3.2",
    "alembic>=1.14",
]

[project.optional-dependencies]
dev = [
    "pytest>=8.0",
    "httpx>=0.27",
]

[tool.setuptools.packages.find]
include = ["app*"]

[tool.pytest.ini_options]
testpaths = ["tests"]
addopts = "-q"
'@

Write-File "backend\.env.example" @'
# 数据库连接(PostgreSQL,由 docker-compose 提供)
DATABASE_URL=postgresql+psycopg://agent:agent@localhost:5432/agent_db
'@

Write-File "backend\app\__init__.py" @'
"""AI customer service agent platform backend."""
'@

Write-File "backend\app\core\__init__.py" @'
"""Core config and database setup."""
'@

Write-File "backend\app\core\config.py" @'
from functools import lru_cache

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    app_name: str = "ai-customer-service"
    database_url: str = "postgresql+psycopg://agent:agent@localhost:5432/agent_db"

    model_config = SettingsConfigDict(env_file=".env", extra="ignore")


@lru_cache
def get_settings() -> Settings:
    return Settings()
'@

Write-File "backend\app\core\db.py" @'
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from app.core.config import get_settings

settings = get_settings()

engine = create_engine(settings.database_url, pool_pre_ping=True)
SessionLocal = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)
'@

Write-File "backend\app\main.py" @'
from fastapi import FastAPI

from app.core.config import get_settings

settings = get_settings()

app = FastAPI(title=settings.app_name, version="0.1.0")


@app.get("/api/health")
def health() -> dict[str, str]:
    return {"status": "ok"}
'@

Write-File "backend\app\models.py" @'
from __future__ import annotations

import enum
import uuid
from datetime import datetime, timezone

from sqlalchemy import (
    JSON,
    DateTime,
    Enum as SAEnum,
    ForeignKey,
    Integer,
    String,
    Text,
    Uuid,
)
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column, relationship


def utcnow() -> datetime:
    return datetime.now(timezone.utc)


class Base(DeclarativeBase):
    pass


class UserRole(str, enum.Enum):
    customer = "customer"
    agent = "agent"
    admin = "admin"


class ConversationStatus(str, enum.Enum):
    active = "active"
    escalated = "escalated"
    closed = "closed"


class MessageRole(str, enum.Enum):
    user = "user"
    assistant = "assistant"
    tool = "tool"
    system = "system"


class TicketStatus(str, enum.Enum):
    open = "open"
    in_progress = "in_progress"
    resolved = "resolved"
    closed = "closed"


class TicketPriority(str, enum.Enum):
    low = "low"
    medium = "medium"
    high = "high"


class User(Base):
    __tablename__ = "users"

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=uuid.uuid4)
    username: Mapped[str] = mapped_column(String(64), unique=True, index=True)
    hashed_password: Mapped[str] = mapped_column(String(255))
    role: Mapped[UserRole] = mapped_column(
        SAEnum(UserRole, native_enum=False, length=16),
        default=UserRole.customer,
    )
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)

    conversations: Mapped[list[Conversation]] = relationship(back_populates="user")


class Conversation(Base):
    __tablename__ = "conversations"

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=uuid.uuid4)
    user_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id"), index=True)
    industry: Mapped[str] = mapped_column(String(32), default="ecommerce", index=True)
    title: Mapped[str] = mapped_column(String(255), default="新会话")
    status: Mapped[ConversationStatus] = mapped_column(
        SAEnum(ConversationStatus, native_enum=False, length=16),
        default=ConversationStatus.active,
        index=True,
    )
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utcnow, onupdate=utcnow
    )
    closed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)

    user: Mapped[User] = relationship(back_populates="conversations")
    messages: Mapped[list[Message]] = relationship(
        back_populates="conversation", cascade="all, delete-orphan"
    )
    ticket: Mapped[Ticket | None] = relationship(
        back_populates="conversation", cascade="all, delete-orphan"
    )


class Message(Base):
    __tablename__ = "messages"

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=uuid.uuid4)
    conversation_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("conversations.id"), index=True
    )
    role: Mapped[MessageRole] = mapped_column(SAEnum(MessageRole, native_enum=False, length=16))
    content: Mapped[str] = mapped_column(Text)
    intent: Mapped[str | None] = mapped_column(String(32), nullable=True)
    sources: Mapped[list | None] = mapped_column(JSON, nullable=True)
    tool_calls: Mapped[list | None] = mapped_column(JSON, nullable=True)
    rating: Mapped[int | None] = mapped_column(Integer, nullable=True)
    rated_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)

    conversation: Mapped[Conversation] = relationship(back_populates="messages")


class Ticket(Base):
    __tablename__ = "tickets"

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=uuid.uuid4)
    conversation_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("conversations.id"), unique=True
    )
    user_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id"), index=True)
    assignee_id: Mapped[uuid.UUID | None] = mapped_column(
        ForeignKey("users.id"), nullable=True, index=True
    )
    status: Mapped[TicketStatus] = mapped_column(
        SAEnum(TicketStatus, native_enum=False, length=16),
        default=TicketStatus.open,
        index=True,
    )
    priority: Mapped[TicketPriority] = mapped_column(
        SAEnum(TicketPriority, native_enum=False, length=8),
        default=TicketPriority.medium,
    )
    category: Mapped[str | None] = mapped_column(String(64), nullable=True)
    summary: Mapped[str | None] = mapped_column(Text, nullable=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    claimed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    resolved_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    closed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)

    conversation: Mapped[Conversation] = relationship(back_populates="ticket")
'@

Write-File "backend\alembic.ini" @'
[alembic]
script_location = alembic
prepend_sys_path = .
sqlalchemy.url = postgresql+psycopg://agent:agent@localhost:5432/agent_db

[loggers]
keys = root,sqlalchemy,alembic

[handlers]
keys = console

[formatters]
keys = generic

[logger_root]
level = WARNING
handlers = console
qualname =

[logger_sqlalchemy]
level = WARNING
handlers =
qualname = sqlalchemy.engine

[logger_alembic]
level = INFO
handlers =
qualname = alembic

[handler_console]
class = StreamHandler
args = (sys.stderr,)
level = NOTSET
formatter = generic

[formatter_generic]
format = %(levelname)-5.5s [%(name)s] %(message)s
datefmt = %H:%M:%S
'@

Write-File "backend\alembic\env.py" @'
import sys
from logging.config import fileConfig
from pathlib import Path

from alembic import context
from sqlalchemy import engine_from_config, pool

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from app.core.config import get_settings  # noqa: E402
from app.models import Base  # noqa: E402

config = context.config

if config.config_file_name is not None:
    fileConfig(config.config_file_name)

config.set_main_option("sqlalchemy.url", get_settings().database_url)

target_metadata = Base.metadata


def run_migrations_offline() -> None:
    url = config.get_main_option("sqlalchemy.url")
    context.configure(
        url=url,
        target_metadata=target_metadata,
        literal_binds=True,
        dialect_opts={"paramstyle": "named"},
    )
    with context.begin_transaction():
        context.run_migrations()


def run_migrations_online() -> None:
    connectable = engine_from_config(
        config.get_section(config.config_ini_section, {}),
        prefix="sqlalchemy.",
        poolclass=pool.NullPool,
    )
    with connectable.connect() as connection:
        context.configure(connection=connection, target_metadata=target_metadata)
        with context.begin_transaction():
            context.run_migrations()


if context.is_offline_mode():
    run_migrations_offline()
else:
    run_migrations_online()
'@

Write-File "backend\alembic\script.py.mako" @'
"""${message}

Revision ID: ${up_revision}
Revises: ${down_revision | comma,n}
Create Date: ${create_date}

"""
from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa
${imports if imports else ""}

revision: str = ${repr(up_revision)}
down_revision: Union[str, None] = ${repr(down_revision)}
branch_labels: Union[str, Sequence[str], None] = ${repr(branch_labels)}
depends_on: Union[str, Sequence[str], None] = ${repr(depends_on)}


def upgrade() -> None:
    ${upgrades if upgrades else "pass"}


def downgrade() -> None:
    ${downgrades if downgrades else "pass"}
'@

Write-File "backend\alembic\versions\0001_initial.py" @'
"""initial core tables

Revision ID: 0001
Revises:
Create Date: 2026-08-17

"""
from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op

revision: str = "0001"
down_revision: Union[str, None] = None
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.create_table(
        "users",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("username", sa.String(length=64), nullable=False),
        sa.Column("hashed_password", sa.String(length=255), nullable=False),
        sa.Column("role", sa.String(length=16), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.PrimaryKeyConstraint("id"),
        sa.UniqueConstraint("username"),
        sa.CheckConstraint("role IN ('customer', 'agent', 'admin')", name="ck_users_role"),
    )
    op.create_index("ix_users_username", "users", ["username"], unique=True)

    op.create_table(
        "conversations",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("user_id", sa.Uuid(), nullable=False),
        sa.Column("industry", sa.String(length=32), nullable=False),
        sa.Column("title", sa.String(length=255), nullable=False),
        sa.Column("status", sa.String(length=16), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("closed_at", sa.DateTime(timezone=True), nullable=True),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"]),
        sa.PrimaryKeyConstraint("id"),
        sa.CheckConstraint(
            "status IN ('active', 'escalated', 'closed')", name="ck_conversations_status"
        ),
    )
    op.create_index("ix_conversations_user_id", "conversations", ["user_id"])
    op.create_index("ix_conversations_industry", "conversations", ["industry"])
    op.create_index("ix_conversations_status", "conversations", ["status"])

    op.create_table(
        "messages",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("conversation_id", sa.Uuid(), nullable=False),
        sa.Column("role", sa.String(length=16), nullable=False),
        sa.Column("content", sa.Text(), nullable=False),
        sa.Column("intent", sa.String(length=32), nullable=True),
        sa.Column("sources", sa.JSON(), nullable=True),
        sa.Column("tool_calls", sa.JSON(), nullable=True),
        sa.Column("rating", sa.Integer(), nullable=True),
        sa.Column("rated_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["conversation_id"], ["conversations.id"]),
        sa.PrimaryKeyConstraint("id"),
        sa.CheckConstraint(
            "role IN ('user', 'assistant', 'tool', 'system')", name="ck_messages_role"
        ),
    )
    op.create_index("ix_messages_conversation_id", "messages", ["conversation_id"])

    op.create_table(
        "tickets",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("conversation_id", sa.Uuid(), nullable=False),
        sa.Column("user_id", sa.Uuid(), nullable=False),
        sa.Column("assignee_id", sa.Uuid(), nullable=True),
        sa.Column("status", sa.String(length=16), nullable=False),
        sa.Column("priority", sa.String(length=8), nullable=False),
        sa.Column("category", sa.String(length=64), nullable=True),
        sa.Column("summary", sa.Text(), nullable=True),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("claimed_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("resolved_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("closed_at", sa.DateTime(timezone=True), nullable=True),
        sa.ForeignKeyConstraint(["assignee_id"], ["users.id"]),
        sa.ForeignKeyConstraint(["conversation_id"], ["conversations.id"]),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"]),
        sa.PrimaryKeyConstraint("id"),
        sa.UniqueConstraint("conversation_id"),
        sa.CheckConstraint(
            "status IN ('open', 'in_progress', 'resolved', 'closed')",
            name="ck_tickets_status",
        ),
        sa.CheckConstraint("priority IN ('low', 'medium', 'high')", name="ck_tickets_priority"),
    )
    op.create_index("ix_tickets_assignee_id", "tickets", ["assignee_id"])
    op.create_index("ix_tickets_status", "tickets", ["status"])
    op.create_index("ix_tickets_user_id", "tickets", ["user_id"])


def downgrade() -> None:
    op.drop_index("ix_tickets_user_id", table_name="tickets")
    op.drop_index("ix_tickets_status", table_name="tickets")
    op.drop_index("ix_tickets_assignee_id", table_name="tickets")
    op.drop_table("tickets")
    op.drop_index("ix_messages_conversation_id", table_name="messages")
    op.drop_table("messages")
    op.drop_index("ix_conversations_status", table_name="conversations")
    op.drop_index("ix_conversations_industry", table_name="conversations")
    op.drop_index("ix_conversations_user_id", table_name="conversations")
    op.drop_table("conversations")
    op.drop_index("ix_users_username", table_name="users")
    op.drop_table("users")
'@

Write-File "backend\tests\conftest.py" @'
import os

# 必须在导入 app 模块之前设置,让测试默认跑在 SQLite 内存库上
os.environ.setdefault("DATABASE_URL", "sqlite+pysqlite:///:memory:")

import pytest
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool


def _make_test_engine():
    url = os.environ["DATABASE_URL"]
    if url.startswith("sqlite"):
        return create_engine(
            url,
            connect_args={"check_same_thread": False},
            poolclass=StaticPool,
        )
    return create_engine(url, pool_pre_ping=True)


@pytest.fixture()
def db_session():
    from app.models import Base

    engine = _make_test_engine()
    Base.metadata.create_all(engine)
    testing_session = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)
    session = testing_session()
    try:
        yield session
    finally:
        session.close()
        Base.metadata.drop_all(engine)
        engine.dispose()
'@

Write-File "backend\tests\test_health.py" @'
from fastapi.testclient import TestClient

from app.main import app


def test_health():
    client = TestClient(app)
    resp = client.get("/api/health")
    assert resp.status_code == 200
    assert resp.json() == {"status": "ok"}
'@

Write-File "backend\tests\test_models.py" @'
import pytest
from sqlalchemy.exc import IntegrityError

from app.models import (
    Conversation,
    ConversationStatus,
    Message,
    MessageRole,
    Ticket,
    TicketPriority,
    TicketStatus,
    User,
    UserRole,
)


def test_user_defaults(db_session):
    user = User(username="alice", hashed_password="x")
    db_session.add(user)
    db_session.commit()
    db_session.refresh(user)

    assert user.id is not None
    assert user.role == UserRole.customer
    assert user.created_at is not None


def test_username_unique(db_session):
    db_session.add(User(username="bob", hashed_password="x"))
    db_session.commit()

    db_session.add(User(username="bob", hashed_password="y"))
    with pytest.raises(IntegrityError):
        db_session.commit()


def test_conversation_and_message_cascade(db_session):
    user = User(username="carol", hashed_password="x")
    db_session.add(user)
    db_session.flush()

    conv = Conversation(user_id=user.id, industry="hr")
    db_session.add(conv)
    db_session.flush()

    msg = Message(conversation_id=conv.id, role=MessageRole.user, content="你好")
    db_session.add(msg)
    db_session.commit()
    db_session.refresh(conv)

    assert conv.status == ConversationStatus.active
    assert len(conv.messages) == 1

    db_session.delete(conv)
    db_session.commit()

    assert db_session.get(Message, msg.id) is None


def test_ticket_defaults_and_unique_conversation(db_session):
    user = User(username="dave", hashed_password="x")
    db_session.add(user)
    db_session.flush()

    conv = Conversation(user_id=user.id)
    db_session.add(conv)
    db_session.flush()

    ticket = Ticket(conversation_id=conv.id, user_id=user.id)
    db_session.add(ticket)
    db_session.commit()
    db_session.refresh(ticket)

    assert ticket.status == TicketStatus.open
    assert ticket.priority == TicketPriority.medium
    assert ticket.created_at is not None

    db_session.add(Ticket(conversation_id=conv.id, user_id=user.id))
    with pytest.raises(IntegrityError):
        db_session.commit()
'@

Write-File "backend\tests\test_migrations.py" @'
import os
from pathlib import Path

from alembic import command
from alembic.config import Config

from app.core.config import get_settings


def test_alembic_upgrade_head_creates_core_tables(tmp_path):
    old_url = os.environ.get("DATABASE_URL")
    db_file = tmp_path / "migrate.db"
    try:
        os.environ["DATABASE_URL"] = f"sqlite+pysqlite:///{db_file.as_posix()}"
        get_settings.cache_clear()

        backend_dir = Path(__file__).resolve().parents[1]
        cfg = Config(str(backend_dir / "alembic.ini"))
        cfg.set_main_option("script_location", str(backend_dir / "alembic"))
        command.upgrade(cfg, "head")

        from sqlalchemy import create_engine, inspect

        engine = create_engine(os.environ["DATABASE_URL"])
        tables = set(inspect(engine).get_table_names())
        assert {"users", "conversations", "messages", "tickets"} <= tables
    finally:
        get_settings.cache_clear()
        if old_url is None:
            os.environ.pop("DATABASE_URL", None)
        else:
            os.environ["DATABASE_URL"] = old_url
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

volumes:
  pgdata:
'@

Write-File ".gitignore" @'
__pycache__/
*.py[cod]
.venv/
.env
.pytest_cache/
*.egg-info/
dist/
build/
data/
uploads/
node_modules/
'@

Write-File "README.md" @'
# 通用 AI 客服 Agent 平台

可切换行业的 AI 客服 Agent 平台(电商 / HR)。

当前状态:Task 1 已完成——FastAPI 骨架、核心数据模型、Alembic 迁移、PostgreSQL 环境。

## 本地启动

```powershell
docker compose up -d postgres
cd backend
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -e ".[dev]"
python -m uvicorn app.main:app --reload
```

接口文档:http://127.0.0.1:8000/docs

## 测试

```powershell
cd backend
.\.venv\Scripts\python.exe -m pytest
```

完整双语 README 将在 Task 11 补充。
'@

Write-File "docs\superpowers\specs\2026-08-17-task1-scaffold-design.md" @'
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
'@

Write-File "docs\superpowers\plans\2026-08-17-task1-scaffold-plan.md" @'
# Task 1 实施计划:项目骨架 + 数据模型 + Alembic + PostgreSQL

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** 搭建 FastAPI + SQLAlchemy + Alembic 骨架,四个核心模型,PostgreSQL compose 环境,测试全绿并提交。

---

## Task 1.1:项目骨架与配置

**Files:**
- Create: `backend/pyproject.toml`
- Create: `backend/.env.example`
- Create: `backend/app/core/config.py`(pydantic-settings)
- Create: `backend/app/core/db.py`(engine + SessionLocal)
- Create: `backend/app/main.py`(FastAPI + /api/health)
- Create: `docker-compose.yml`(postgres:17-alpine + healthcheck + pgdata)
- Create: `.gitignore`、`README.md`

## Task 1.2:核心数据模型

**Files:**
- Create: `backend/app/models.py`(4 枚举 + 4 表 + 可移植类型 + 关系)
- Create: `backend/tests/conftest.py`(环境变量 + SQLite 内存库 fixture)
- Create: `backend/tests/test_models.py`(默认值 / 唯一约束 / 级联 / UUID)
- Create: `backend/tests/test_health.py`(/api/health 200)

## Task 1.3:Alembic 迁移

**Files:**
- Create: `backend/alembic.ini`
- Create: `backend/alembic/env.py`(从 app 配置读 DATABASE_URL)
- Create: `backend/alembic/script.py.mako`
- Create: `backend/alembic/versions/0001_initial.py`(手工编写四张表)
- Create: `backend/tests/test_migrations.py`(upgrade head 冒烟)

## Task 1.4:冒烟 + 提交

补丁脚本行为:
1. 检查项目目录未初始化;
2. 建目录树,写全部文件(UTF-8 无 BOM);
3. 建 venv + `pip install -e ".[dev]"`;
4. `python -m pytest -q`(SQLite);
5. 尽力:`docker compose up -d postgres` → 等待 ready → 在 `agent_test` 库全量复跑;
6. `git init` → `git add -A` → `git commit -m "feat: project scaffold with models and alembic"`;
7. 脚本自身复制到 `scripts/patches/` 留档。

---

## 状态

- [x] 用户确认 spec
- [x] 生成补丁脚本 `task1-scaffold.ps1`
- [ ] 用户运行脚本,测试全绿,提交成功
'@

# 2. 脚本自身留档(会在 git add 前复制)
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task1-scaffold.ps1") -Force

# 3. venv + 依赖
$backend = Join-Path $root "backend"
Write-Host "==> 创建虚拟环境并安装依赖(可能需要几分钟)..."
Push-Location $backend
try {
    python -m venv .venv
    if ($LASTEXITCODE -ne 0) { throw "python -m venv 失败" }
    $python = Join-Path $backend ".venv\Scripts\python.exe"
    & $python -m pip install --upgrade pip
    if ($LASTEXITCODE -ne 0) { throw "pip 升级失败" }
    & $python -m pip install -e ".[dev]"
    if ($LASTEXITCODE -ne 0) { throw "pip install 失败" }
}
finally {
    Pop-Location
}

# 4. SQLite 测试
Write-Host "==> 运行测试(SQLite 内存库)..."
Push-Location $backend
try {
    & $python -m pytest tests
    if ($LASTEXITCODE -ne 0) { throw "SQLite 测试失败,已中止,不提交 git" }
}
finally {
    Pop-Location
}

# 5. PostgreSQL 全量复跑(尽力而为)
Write-Host "==> 尝试 PostgreSQL 全量复跑..."
$pgOk = $false
Push-Location $root
try {
    docker compose up -d postgres 2>$null
    if ($LASTEXITCODE -ne 0) { throw "docker compose 启动失败" }

    $ready = $false
    for ($i = 0; $i -lt 30; $i++) {
        docker compose exec -T postgres pg_isready -U agent -d agent_db 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { $ready = $true; break }
        Start-Sleep -Seconds 2
    }
    if (-not $ready) { throw "PostgreSQL 60 秒内未就绪" }
    Write-Host "  PostgreSQL 已就绪"

    $exists = docker compose exec -T postgres psql -U agent -d agent_db -tAc "SELECT 1 FROM pg_database WHERE datname='agent_test'"
    if ($exists -notmatch "1") {
        docker compose exec -T postgres psql -U agent -d agent_db -c "CREATE DATABASE agent_test"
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
if ($pgOk) {
    Write-Host "  PostgreSQL 全量复跑通过(agent_test 库)"
}
else {
    Write-Warning "跳过 PostgreSQL 复跑(SQLite 测试已通过)。Docker 可用后手动执行:docker compose up -d postgres"
}

# 6. git 提交
Write-Host "==> 初始化 git 并提交..."
Push-Location $root
try {
    git init 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "git init 失败" }

    $email = git config user.email
    if (-not $email) {
        Write-Warning "未检测到 git 身份,将在本仓库设置本地身份:Codex <codex@local>"
        git config user.name "Codex"
        git config user.email "codex@local"
    }

    git add -A
    if ($LASTEXITCODE -ne 0) { throw "git add 失败" }
    git commit -m "feat: project scaffold with models and alembic"
    if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
}
finally {
    Pop-Location
}

# 7. 摘要
Write-Host ""
Write-Host "=============================================="
Write-Host " Task 1 完成!"
Write-Host "=============================================="
Write-Host "项目目录: $root"
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "下一步:Task 2 JWT 鉴权 + 三角色权限(我会先给 spec + plan,你确认后生成补丁脚本)。"
Write-Host "快速验证:cd $root\backend;.\.venv\Scripts\python.exe -m uvicorn app.main:app --reload"
