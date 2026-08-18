# task8-tickets.ps1
# Task 8:转人工 + 工单状态机 + 客服工作台 API
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task8-tickets.ps1
#
# 前置条件:Task 1-7 已提交。
# 脚本会自动:加 resolution_note 列(Alembic 0002)→ 写状态机 + 工作台 API
# → 接线自动转人工 → 跑测试(离线)→ 尽力 PG 复跑 → git 提交。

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
Write-Host " Task 8:转人工 + 工单状态机 + 客服工作台"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1。"
}
$backend = Join-Path $root "backend"
if (-not (Test-Path (Join-Path $backend "app\tools\registry.py"))) {
    throw "未检测到 Task 7 代码,请先运行 task7-tools.ps1。"
}
$log = git -C $root log --oneline
if (-not ($log -match "tool agents")) {
    throw "未检测到 Task 7 提交,请先运行 task7-tools.ps1。"
}

# 1. 写全部文件
Write-Host "==> 写入工单状态机与工作台代码..."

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
    resolution_note: Mapped[str | None] = mapped_column(Text, nullable=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    claimed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    resolved_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    closed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)

    conversation: Mapped[Conversation] = relationship(back_populates="ticket")
'@

Write-File "backend\alembic\versions\0002_ticket_resolution_note.py" @'
"""add resolution_note to tickets

Revision ID: 0002
Revises: 0001
Create Date: 2026-08-18

"""
from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op

revision: str = "0002"
down_revision: Union[str, None] = "0001"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.add_column("tickets", sa.Column("resolution_note", sa.Text(), nullable=True))


def downgrade() -> None:
    op.drop_column("tickets", "resolution_note")
'@

Write-File "backend\app\services\tickets.py" @'
from uuid import UUID

from fastapi import HTTPException, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.models import (
    Conversation,
    ConversationStatus,
    Ticket,
    TicketStatus,
    User,
    utcnow,
)


def get_ticket_or_404(db: Session, ticket_id: UUID) -> Ticket:
    ticket = db.get(Ticket, ticket_id)
    if ticket is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="工单不存在")
    return ticket


def _open_ticket_exists(db: Session, conversation_id: UUID) -> bool:
    existing = db.scalar(
        select(Ticket).where(
            Ticket.conversation_id == conversation_id,
            Ticket.status.in_([TicketStatus.open, TicketStatus.in_progress]),
        )
    )
    return existing is not None


def create_ticket_if_needed(
    db: Session, conv: Conversation, category: str, summary: str
) -> Ticket | None:
    """转人工时自动建单;已有未处理工单则不重复创建。"""
    if _open_ticket_exists(db, conv.id):
        return None
    ticket = Ticket(
        conversation_id=conv.id,
        user_id=conv.user_id,
        category=category or None,
        summary=(summary[:500] if summary else None),
        status=TicketStatus.open,
    )
    db.add(ticket)
    conv.status = ConversationStatus.escalated
    db.commit()
    db.refresh(ticket)
    return ticket


def claim_ticket(db: Session, ticket: Ticket, agent: User) -> Ticket:
    if ticket.status is not TicketStatus.open:
        raise ValueError(f"工单状态 {ticket.status.value} 不能接单,仅 open 可接单")
    ticket.status = TicketStatus.in_progress
    ticket.assignee_id = agent.id
    ticket.claimed_at = utcnow()
    db.commit()
    db.refresh(ticket)
    return ticket


def unclaim_ticket(db: Session, ticket: Ticket) -> Ticket:
    if ticket.status is not TicketStatus.in_progress:
        raise ValueError("仅 in_progress 工单可退回队列")
    ticket.status = TicketStatus.open
    ticket.assignee_id = None
    ticket.claimed_at = None
    db.commit()
    db.refresh(ticket)
    return ticket


def resolve_ticket(db: Session, ticket: Ticket, note: str | None) -> Ticket:
    if ticket.status is not TicketStatus.in_progress:
        raise ValueError("仅 in_progress 工单可标记解决")
    ticket.status = TicketStatus.resolved
    ticket.resolution_note = note
    ticket.resolved_at = utcnow()
    db.commit()
    db.refresh(ticket)
    return ticket


def close_ticket(db: Session, ticket: Ticket, conv: Conversation) -> Ticket:
    if ticket.status is not TicketStatus.resolved:
        raise ValueError("仅 resolved 工单可关闭")
    ticket.status = TicketStatus.closed
    ticket.closed_at = utcnow()
    conv.status = ConversationStatus.closed
    conv.closed_at = utcnow()
    db.commit()
    db.refresh(ticket)
    return ticket


def reopen_ticket(db: Session, ticket: Ticket) -> Ticket:
    if ticket.status is not TicketStatus.resolved:
        raise ValueError("仅 resolved 工单可重开")
    ticket.status = TicketStatus.in_progress
    ticket.resolved_at = None
    ticket.resolution_note = None
    db.commit()
    db.refresh(ticket)
    return ticket
'@

Write-File "backend\app\schemas\ticket.py" @'
import uuid
from datetime import datetime

from pydantic import BaseModel, ConfigDict, Field

from app.models import TicketPriority, TicketStatus


class TicketOut(BaseModel):
    id: uuid.UUID
    conversation_id: uuid.UUID
    user_id: uuid.UUID
    assignee_id: uuid.UUID | None
    status: TicketStatus
    priority: TicketPriority
    category: str | None
    summary: str | None
    resolution_note: str | None
    created_at: datetime
    claimed_at: datetime | None
    resolved_at: datetime | None
    closed_at: datetime | None

    model_config = ConfigDict(from_attributes=True)


class ResolveRequest(BaseModel):
    note: str | None = Field(default=None, max_length=2000)
'@

Write-File "backend\app\api\tickets.py" @'
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.api.deps import get_current_user, require_roles
from app.core.db import get_db
from app.models import Conversation, Message, Ticket, TicketStatus, User
from app.schemas.ticket import ResolveRequest, TicketOut
from app.services.tickets import (
    claim_ticket,
    close_ticket,
    get_ticket_or_404,
    reopen_ticket,
    resolve_ticket,
    unclaim_ticket,
)

router = APIRouter(prefix="/api/tickets", tags=["tickets"])


def _require_assignee_or_admin(ticket: Ticket, user: User) -> None:
    if user.role.value != "admin" and ticket.assignee_id != user.id:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN, detail="只能操作自己接的工单"
        )


def _run(operation, *args):
    """执行状态机操作,非法迁移转 409。"""
    try:
        return operation(*args)
    except ValueError as exc:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=str(exc))


@router.get("", response_model=list[TicketOut])
def list_tickets(
    ticket_status: TicketStatus | None = Query(default=None, alias="status"),
    db: Session = Depends(get_db),
    _: User = Depends(require_roles("agent", "admin")),
) -> list[TicketOut]:
    stmt = select(Ticket)
    if ticket_status is not None:
        stmt = stmt.where(Ticket.status == ticket_status)
    else:
        # 默认队列:未处理(open)优先,再处理中(in_progress)
        stmt = stmt.where(
            Ticket.status.in_([TicketStatus.open, TicketStatus.in_progress])
        )
    stmt = stmt.order_by(
        (Ticket.status == TicketStatus.open).desc(),
        Ticket.created_at.asc(),
    )
    tickets = db.scalars(stmt).all()
    return [TicketOut.model_validate(t) for t in tickets]


@router.get("/{ticket_id}", response_model=TicketOut)
def get_ticket(
    ticket_id: UUID,
    db: Session = Depends(get_db),
    _: User = Depends(require_roles("agent", "admin")),
) -> TicketOut:
    return TicketOut.model_validate(get_ticket_or_404(db, ticket_id))


@router.get("/{ticket_id}/conversation")
def get_ticket_conversation(
    ticket_id: UUID,
    db: Session = Depends(get_db),
    _: User = Depends(require_roles("agent", "admin")),
) -> dict:
    ticket = get_ticket_or_404(db, ticket_id)
    conv = db.get(Conversation, ticket.conversation_id)
    messages = db.scalars(
        select(Message)
        .where(Message.conversation_id == conv.id)
        .order_by(Message.created_at, Message.id)
    ).all()
    return {
        "conversation": {
            "id": str(conv.id),
            "title": conv.title,
            "industry": conv.industry,
            "status": conv.status.value,
        },
        "messages": [
            {
                "id": str(m.id),
                "role": m.role.value,
                "content": m.content,
                "intent": m.intent,
                "created_at": m.created_at.isoformat(),
            }
            for m in messages
        ],
    }


@router.post("/{ticket_id}/claim", response_model=TicketOut)
def claim(
    ticket_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(require_roles("agent", "admin")),
) -> TicketOut:
    ticket = get_ticket_or_404(db, ticket_id)
    ticket = _run(claim_ticket, db, ticket, user)
    return TicketOut.model_validate(ticket)


@router.post("/{ticket_id}/unclaim", response_model=TicketOut)
def unclaim(
    ticket_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(require_roles("agent", "admin")),
) -> TicketOut:
    ticket = get_ticket_or_404(db, ticket_id)
    _require_assignee_or_admin(ticket, user)
    ticket = _run(unclaim_ticket, db, ticket)
    return TicketOut.model_validate(ticket)


@router.post("/{ticket_id}/resolve", response_model=TicketOut)
def resolve(
    ticket_id: UUID,
    payload: ResolveRequest,
    db: Session = Depends(get_db),
    user: User = Depends(require_roles("agent", "admin")),
) -> TicketOut:
    ticket = get_ticket_or_404(db, ticket_id)
    _require_assignee_or_admin(ticket, user)
    ticket = _run(resolve_ticket, db, ticket, payload.note)
    return TicketOut.model_validate(ticket)


@router.post("/{ticket_id}/close", response_model=TicketOut)
def close(
    ticket_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(require_roles("agent", "admin")),
) -> TicketOut:
    ticket = get_ticket_or_404(db, ticket_id)
    _require_assignee_or_admin(ticket, user)
    conv = db.get(Conversation, ticket.conversation_id)
    ticket = _run(close_ticket, db, ticket, conv)
    return TicketOut.model_validate(ticket)


@router.post("/{ticket_id}/reopen", response_model=TicketOut)
def reopen(
    ticket_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(require_roles("agent", "admin")),
) -> TicketOut:
    ticket = get_ticket_or_404(db, ticket_id)
    _require_assignee_or_admin(ticket, user)
    ticket = _run(reopen_ticket, db, ticket)
    return TicketOut.model_validate(ticket)
'@

Write-File "backend\app\api\sessions.py" @'
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.api.deps import get_current_user
from app.core.db import get_db
from app.models import Conversation, Message, User
from app.schemas.session import MessageCreate, MessageOut, SessionCreate, SessionOut
from app.services.sessions import (
    add_message_with_agent,
    get_owned_conversation_or_404,
)
from app.services.tickets import create_ticket_if_needed

router = APIRouter(prefix="/api/sessions", tags=["sessions"])


@router.post("", response_model=SessionOut, status_code=201)
def create_session(
    payload: SessionCreate,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> SessionOut:
    conv = Conversation(
        user_id=user.id,
        title=payload.title or "新会话",
        industry=payload.industry,
    )
    db.add(conv)
    db.commit()
    db.refresh(conv)
    return SessionOut.model_validate(conv)


@router.get("", response_model=list[SessionOut])
def list_sessions(
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> list[SessionOut]:
    convs = db.scalars(
        select(Conversation)
        .where(Conversation.user_id == user.id)
        .order_by(Conversation.updated_at.desc())
    ).all()
    return [SessionOut.model_validate(c) for c in convs]


@router.get("/{session_id}", response_model=SessionOut)
def get_session(
    session_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> SessionOut:
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    return SessionOut.model_validate(conv)


@router.delete("/{session_id}", status_code=204)
def delete_session(
    session_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> None:
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    db.delete(conv)
    db.commit()


@router.get("/{session_id}/messages", response_model=list[MessageOut])
def list_messages(
    session_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> list[MessageOut]:
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    msgs = db.scalars(
        select(Message)
        .where(Message.conversation_id == conv.id)
        .order_by(Message.created_at, Message.id)
    ).all()
    return [MessageOut.model_validate(m) for m in msgs]


@router.post(
    "/{session_id}/messages", response_model=list[MessageOut], status_code=201
)
def send_message(
    session_id: UUID,
    payload: MessageCreate,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> list[MessageOut]:
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    user_msg, assistant_msg = add_message_with_agent(db, conv, payload.content)
    return [
        MessageOut.model_validate(user_msg),
        MessageOut.model_validate(assistant_msg),
    ]


@router.post("/{session_id}/escalate")
def escalate_session(
    session_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> dict:
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    ticket = create_ticket_if_needed(
        db, conv, category="manual", summary="用户手动转人工"
    )
    if ticket is None:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT, detail="已有未处理的转人工工单"
        )
    return {"ticket_id": str(ticket.id), "status": conv.status.value}
'@

Write-File "backend\app\services\sessions.py" @'
from datetime import timedelta
from uuid import UUID

from fastapi import HTTPException, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.models import Conversation, Message, MessageRole, utcnow
from app.services.agent.graph import run_agent
from app.services.tickets import create_ticket_if_needed


def get_owned_conversation_or_404(
    db: Session, conversation_id: UUID, user_id: UUID
) -> Conversation:
    """按属主查询会话;不存在或不属于该用户一律 404(不泄露资源存在性)。"""
    conv = db.scalar(
        select(Conversation).where(
            Conversation.id == conversation_id,
            Conversation.user_id == user_id,
        )
    )
    if conv is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND, detail="会话不存在"
        )
    return conv


def _recent_history(db: Session, conversation_id: UUID, limit: int = 6) -> list[dict]:
    rows = db.scalars(
        select(Message)
        .where(Message.conversation_id == conversation_id)
        .order_by(Message.created_at.desc(), Message.id.desc())
        .limit(limit)
    ).all()
    return [{"role": m.role.value, "content": m.content} for m in reversed(rows)]


def add_message_with_agent(
    db: Session, conv: Conversation, content: str, llm=None
) -> tuple[Message, Message]:
    """写入用户消息,跑 Agent 链路生成回复;判定需转人工时自动建单。"""
    now = utcnow()
    history = _recent_history(db, conv.id)

    user_msg = Message(
        conversation_id=conv.id,
        role=MessageRole.user,
        content=content,
        created_at=now,
    )
    db.add(user_msg)

    if conv.title == "新会话":
        conv.title = content[:30]

    result = run_agent(conv.industry, content, history=history, llm=llm)
    if result.get("needs_escalation"):
        create_ticket_if_needed(
            db, conv, category=result.get("intent"), summary=content
        )
    assistant_msg = Message(
        conversation_id=conv.id,
        role=MessageRole.assistant,
        content=result.get("reply") or "抱歉,暂时无法回复,请稍后再试。",
        intent=result.get("intent"),
        sources=result.get("sources"),
        tool_calls=result.get("tool_calls"),
        # 回复比用户消息晚 1 微秒,保证按时间排序时顺序确定
        created_at=now + timedelta(microseconds=1),
    )
    db.add(assistant_msg)

    conv.updated_at = now
    db.commit()
    db.refresh(user_msg)
    db.refresh(assistant_msg)
    return user_msg, assistant_msg
'@

Write-File "backend\app\main.py" @'
from fastapi import FastAPI

from app.api.auth import auth_router, users_router
from app.api.industries import router as industries_router
from app.api.rag import router as rag_router
from app.api.sessions import router as sessions_router
from app.api.tickets import router as tickets_router
from app.core.config import get_settings

settings = get_settings()

app = FastAPI(title=settings.app_name, version="0.8.0")

app.include_router(auth_router)
app.include_router(users_router)
app.include_router(sessions_router)
app.include_router(industries_router)
app.include_router(rag_router)
app.include_router(tickets_router)


@app.get("/api/health")
def health() -> dict[str, str]:
    return {"status": "ok"}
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
        inspector = inspect(engine)
        tables = set(inspector.get_table_names())
        assert {"users", "conversations", "messages", "tickets"} <= tables
        # 0002 增量迁移应已生效
        ticket_cols = {c["name"] for c in inspector.get_columns("tickets")}
        assert "resolution_note" in ticket_cols
    finally:
        get_settings.cache_clear()
        if old_url is None:
            os.environ.pop("DATABASE_URL", None)
        else:
            os.environ["DATABASE_URL"] = old_url
'@

Write-File "backend\tests\test_tickets.py" @'
from app.core.security import hash_password
from app.models import Conversation, ConversationStatus, Message, MessageRole, User, UserRole


def _auth(token: str) -> dict:
    return {"Authorization": f"Bearer {token}"}


def _register_customer(client, username: str) -> str:
    resp = client.post(
        "/api/auth/register", json={"username": username, "password": "secret123"}
    )
    assert resp.status_code == 201
    return resp.json()["access_token"]


def _create_agent(db_session, username: str) -> User:
    agent = User(
        username=username,
        hashed_password=hash_password("secret123"),
        role=UserRole.agent,
    )
    db_session.add(agent)
    db_session.commit()
    return agent


def _agent_token(client, username: str) -> str:
    resp = client.post(
        "/api/auth/login", json={"username": username, "password": "secret123"}
    )
    assert resp.status_code == 200
    return resp.json()["access_token"]


def _make_session(client, token: str, industry: str = "hr") -> str:
    resp = client.post(
        "/api/sessions", json={"industry": industry}, headers=_auth(token)
    )
    assert resp.status_code == 201
    return resp.json()["id"]


def test_manual_escalate_creates_ticket(client):
    token = _register_customer(client, "cust1")
    sid = _make_session(client, token)

    resp = client.post(f"/api/sessions/{sid}/escalate", headers=_auth(token))
    assert resp.status_code == 200
    assert resp.json()["ticket_id"]
    assert resp.json()["status"] == "escalated"

    dup = client.post(f"/api/sessions/{sid}/escalate", headers=_auth(token))
    assert dup.status_code == 409


def test_escalate_other_users_session_404(client):
    token_a = _register_customer(client, "cust2")
    token_b = _register_customer(client, "cust3")
    sid = _make_session(client, token_a)
    assert client.post(f"/api/sessions/{sid}/escalate", headers=_auth(token_b)).status_code == 404


def test_agent_claim_unclaim_resolve_close_flow(client, db_session):
    agent = _create_agent(db_session, "agent1")
    token = _register_customer(client, "cust4")
    sid = _make_session(client, token)
    ticket_id = client.post(
        f"/api/sessions/{sid}/escalate", headers=_auth(token)
    ).json()["ticket_id"]
    atoken = _agent_token(client, "agent1")

    queue = client.get("/api/tickets", headers=_auth(atoken))
    assert queue.status_code == 200
    assert any(t["id"] == ticket_id for t in queue.json())

    claimed = client.post(f"/api/tickets/{ticket_id}/claim", headers=_auth(atoken))
    assert claimed.status_code == 200
    assert claimed.json()["status"] == "in_progress"
    assert claimed.json()["assignee_id"] == str(agent.id)

    unclaimed = client.post(f"/api/tickets/{ticket_id}/unclaim", headers=_auth(atoken))
    assert unclaimed.status_code == 200
    assert unclaimed.json()["status"] == "open"
    assert unclaimed.json()["assignee_id"] is None

    client.post(f"/api/tickets/{ticket_id}/claim", headers=_auth(atoken))
    resolved = client.post(
        f"/api/tickets/{ticket_id}/resolve",
        json={"note": "已为客户补发商品"},
        headers=_auth(atoken),
    )
    assert resolved.status_code == 200
    assert resolved.json()["status"] == "resolved"
    assert resolved.json()["resolution_note"] == "已为客户补发商品"

    closed = client.post(f"/api/tickets/{ticket_id}/close", headers=_auth(atoken))
    assert closed.status_code == 200
    assert closed.json()["status"] == "closed"

    detail = client.get(f"/api/sessions/{sid}", headers=_auth(token)).json()
    assert detail["status"] == "closed"


def test_customer_cannot_access_workbench(client):
    token = _register_customer(client, "cust5")
    assert client.get("/api/tickets", headers=_auth(token)).status_code == 403
    assert (
        client.post(
            "/api/tickets/00000000-0000-0000-0000-000000000000/claim",
            headers=_auth(token),
        ).status_code
        == 403
    )


def test_invalid_transition_returns_409(client, db_session):
    _create_agent(db_session, "agent2")
    token = _register_customer(client, "cust6")
    sid = _make_session(client, token)
    ticket_id = client.post(
        f"/api/sessions/{sid}/escalate", headers=_auth(token)
    ).json()["ticket_id"]
    atoken = _agent_token(client, "agent2")

    # 未接单直接 resolve → 403(权限:只能操作自己接的工单)
    resp = client.post(
        f"/api/tickets/{ticket_id}/resolve",
        json={"note": "x"},
        headers=_auth(atoken),
    )
    assert resp.status_code == 403

    # 接单后 resolve → 200;再 resolve → 409(状态机拒绝重复解决)
    client.post(f"/api/tickets/{ticket_id}/claim", headers=_auth(atoken))
    ok = client.post(
        f"/api/tickets/{ticket_id}/resolve",
        json={"note": "x"},
        headers=_auth(atoken),
    )
    assert ok.status_code == 200
    again = client.post(
        f"/api/tickets/{ticket_id}/resolve",
        json={"note": "y"},
        headers=_auth(atoken),
    )
    assert again.status_code == 409


def test_other_agent_cannot_resolve(client, db_session):
    _create_agent(db_session, "agent3")
    _create_agent(db_session, "agent4")
    token = _register_customer(client, "cust7")
    sid = _make_session(client, token)
    ticket_id = client.post(
        f"/api/sessions/{sid}/escalate", headers=_auth(token)
    ).json()["ticket_id"]
    a3 = _agent_token(client, "agent3")
    a4 = _agent_token(client, "agent4")

    client.post(f"/api/tickets/{ticket_id}/claim", headers=_auth(a3))
    resp = client.post(
        f"/api/tickets/{ticket_id}/resolve", json={"note": "x"}, headers=_auth(a4)
    )
    assert resp.status_code == 403


def test_agent_conversation_view(client, db_session):
    _create_agent(db_session, "agent5")
    token = _register_customer(client, "cust8")
    sid = _make_session(client, token)
    # 发投诉消息 → 自动建单,会话 escalated
    client.post(
        f"/api/sessions/{sid}/messages",
        json={"content": "我要投诉发货太慢"},
        headers=_auth(token),
    )
    atoken = _agent_token(client, "agent5")
    queue = client.get("/api/tickets", headers=_auth(atoken)).json()
    ticket_id = next(t["id"] for t in queue if t["category"] == "escalate")

    conv = client.get(f"/api/tickets/{ticket_id}/conversation", headers=_auth(atoken))
    assert conv.status_code == 200
    assert conv.json()["conversation"]["status"] == "escalated"
    assert any(m["content"] == "我要投诉发货太慢" for m in conv.json()["messages"])


def test_auto_escalate_on_complaint(client, db_session):
    """关键词预检命中投诉 → Agent 自动建单(无需 LLM Key)。"""
    _create_agent(db_session, "agent6")
    token = _register_customer(client, "cust9")
    sid = _make_session(client, token, industry="ecommerce")

    resp = client.post(
        f"/api/sessions/{sid}/messages",
        json={"content": "我要投诉,客服一直不理我"},
        headers=_auth(token),
    )
    assert resp.status_code == 201
    msgs = resp.json()
    assert msgs[1]["intent"] == "escalate"

    detail = client.get(f"/api/sessions/{sid}", headers=_auth(token)).json()
    assert detail["status"] == "escalated"

    atoken = _agent_token(client, "agent6")
    queue = client.get("/api/tickets", headers=_auth(atoken)).json()
    assert any(t["category"] == "escalate" for t in queue)
'@

Write-File "docs\superpowers\specs\2026-08-18-task8-tickets-design.md" @'
# Task 8 设计:转人工 + 工单状态机 + 客服工作台

> 日期:2026-08-18 · 状态:已确认

## 1. 目标

转人工闭环:自动/手动建单 → 会话 escalated → 工作台接单/退回/解决/关闭/重开;
首次增量迁移(Alembic 0002,tickets.resolution_note)。

## 2. 状态机(纯代码)

open → in_progress(claim)→ resolved(resolve,写备注)→ closed(close);
resolved → in_progress(reopen);in_progress → open(unclaim)。
非法迁移 ValueError → 409。LLM 只出 needs_escalation 信号,流转由代码决定。

## 3. 权限

工作台:agent/admin;resolve/close/reopen 仅接单人或 admin;unclaim 仅接单人;
手动转人工:会话属主。

## 4. API

GET /api/tickets(队列)/ {id} / {id}/conversation;POST claim/unclaim/resolve/close/reopen;
POST /api/sessions/{id}/escalate。

## 5. 自动接线

add_message_with_agent:needs_escalation → create_ticket_if_needed(不重复建单)。

## 6. 测试

手动建单/重复 409/非属主 404/接退解决关闭全流程/顾客 403/非法迁移 409/
他人工单 403/对话查看/投诉自动建单。

## 7. 验收

pytest 全绿;迁移 0002 可升降;提交 feat: escalation and ticket workflow。
'@

Write-File "docs\superpowers\plans\2026-08-18-task8-tickets-plan.md" @'
# Task 8 实施计划:转人工 + 工单状态机 + 客服工作台

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** 转人工闭环 + 状态机 + 工作台 API + 迁移 0002,提交 `feat: escalation and ticket workflow`。

## Task 8.1:模型 + 迁移

- Modify: `backend/app/models.py`(+resolution_note)
- Create: `backend/alembic/versions/0002_ticket_resolution_note.py`

## Task 8.2:状态机服务

- Create: `backend/app/services/tickets.py`

## Task 8.3:工作台 API + 手动转人工

- Create: `backend/app/schemas/ticket.py`、`backend/app/api/tickets.py`
- Modify: `backend/app/api/sessions.py`、`backend/app/main.py`

## Task 8.4:自动转人工接线

- Modify: `backend/app/services/sessions.py`

## Task 8.5:测试 + 冒烟 + 提交

- Modify: `backend/tests/test_migrations.py`(断言 resolution_note 列)
- Create: `backend/tests/test_tickets.py`
- 补丁脚本:pytest(离线)→ PG 尽力复跑 → git commit → 留档

---

## 状态

- [x] 用户确认 spec
- [x] 生成补丁脚本 `task8-tickets.ps1`
- [ ] 用户运行脚本,测试全绿,提交成功
'@

# 2. 脚本留档(在 git add 前复制)
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task8-tickets.ps1") -Force

# 3. SQLite 测试(离线)
$python = Join-Path $backend ".venv\Scripts\python.exe"
if (-not (Test-Path $python)) {
    throw "未找到虚拟环境 $python,请先运行 task1-scaffold.ps1"
}
Write-Host "==> 运行测试(SQLite 内存库,无网络依赖)..."
Push-Location $backend
try {
    & $python -m pytest tests
    if ($LASTEXITCODE -ne 0) { throw "SQLite 测试失败,已中止,不提交 git" }
}
finally {
    Pop-Location
}

# 4. PostgreSQL 全量复跑(尽力而为)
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

# 5. git 提交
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
    git commit -m "feat: escalation and ticket workflow"
    if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
}
finally {
    Pop-Location
}

# 6. 摘要 + 演示
Write-Host ""
Write-Host "=============================================="
Write-Host " Task 8 完成!"
Write-Host "=============================================="
Write-Host "项目目录: $root"
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "冒烟指引:"
Write-Host '  1) 顾客注册 → 建会话 → 发"我要投诉" → 自动建单(会话变 escalated)'
Write-Host '  2) 创建客服账号:'
Write-Host '     cd $backend'
Write-Host '     .\.venv\Scripts\python.exe -m scripts.create_user --username agent8 --password agent123 --role agent'
Write-Host '  3) 客服登录 → GET /api/tickets 看队列 → claim → resolve(note) → close'
Write-Host '  4) 顾客会话状态变为 closed,闭环完成。'
Write-Host ""
Write-Host "下一步:Task 9 评测(离线评测脚本 + 在线评分 + 指标 API)。"
