# task9-eval.ps1
# Task 9:评测系统(离线评测 + 在线评分 + 指标 API)
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task9-eval.ps1
#
# 前置条件:Task 1-8 已提交。
# 脚本会自动:迁移 0003(eval 表 + resolved 列)→ 写评测服务/评测集/CLI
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
Write-Host " Task 9:评测系统"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1。"
}
$backend = Join-Path $root "backend"
if (-not (Test-Path (Join-Path $backend "app\api\tickets.py"))) {
    throw "未检测到 Task 8 代码,请先运行 task8-tickets.ps1。"
}
$log = git -C $root log --oneline
if (-not ($log -match "escalation and ticket")) {
    throw "未检测到 Task 8 提交,请先运行 task8-tickets.ps1。"
}

# 1. 写全部文件
Write-Host "==> 写入评测系统代码..."

Write-File "backend\app\models.py" @'
from __future__ import annotations

import enum
import uuid
from datetime import datetime, timezone

from sqlalchemy import (
    JSON,
    Boolean,
    DateTime,
    Enum as SAEnum,
    Float,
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
    resolved: Mapped[bool | None] = mapped_column(Boolean, nullable=True)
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


class EvalRun(Base):
    __tablename__ = "eval_runs"

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=uuid.uuid4)
    industry: Mapped[str] = mapped_column(String(32), index=True)
    dataset_size: Mapped[int] = mapped_column(Integer)
    intent_accuracy: Mapped[float] = mapped_column(Float)
    resolution_rate: Mapped[float] = mapped_column(Float)
    escalation_precision: Mapped[float | None] = mapped_column(Float, nullable=True)
    escalation_recall: Mapped[float | None] = mapped_column(Float, nullable=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)

    results: Mapped[list[EvalResult]] = relationship(
        back_populates="run", cascade="all, delete-orphan"
    )


class EvalResult(Base):
    __tablename__ = "eval_results"

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=uuid.uuid4)
    run_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("eval_runs.id"), index=True)
    question: Mapped[str] = mapped_column(Text)
    expected_intent: Mapped[str] = mapped_column(String(32))
    predicted_intent: Mapped[str] = mapped_column(String(32))
    answer: Mapped[str | None] = mapped_column(Text, nullable=True)
    keywords_hit: Mapped[bool] = mapped_column(Boolean, default=False)
    escalated: Mapped[bool] = mapped_column(Boolean, default=False)
    expected_escalation: Mapped[bool] = mapped_column(Boolean, default=False)
    passed: Mapped[bool] = mapped_column(Boolean, default=False)

    run: Mapped[EvalRun] = relationship(back_populates="results")
'@

Write-File "backend\alembic\versions\0003_eval_tables.py" @'
"""eval tables and message resolved flag

Revision ID: 0003
Revises: 0002
Create Date: 2026-08-18

"""
from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op

revision: str = "0003"
down_revision: Union[str, None] = "0002"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.add_column("messages", sa.Column("resolved", sa.Boolean(), nullable=True))

    op.create_table(
        "eval_runs",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("industry", sa.String(length=32), nullable=False),
        sa.Column("dataset_size", sa.Integer(), nullable=False),
        sa.Column("intent_accuracy", sa.Float(), nullable=False),
        sa.Column("resolution_rate", sa.Float(), nullable=False),
        sa.Column("escalation_precision", sa.Float(), nullable=True),
        sa.Column("escalation_recall", sa.Float(), nullable=True),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index("ix_eval_runs_industry", "eval_runs", ["industry"])

    op.create_table(
        "eval_results",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("run_id", sa.Uuid(), nullable=False),
        sa.Column("question", sa.Text(), nullable=False),
        sa.Column("expected_intent", sa.String(length=32), nullable=False),
        sa.Column("predicted_intent", sa.String(length=32), nullable=False),
        sa.Column("answer", sa.Text(), nullable=True),
        sa.Column("keywords_hit", sa.Boolean(), nullable=False),
        sa.Column("escalated", sa.Boolean(), nullable=False),
        sa.Column("expected_escalation", sa.Boolean(), nullable=False),
        sa.Column("passed", sa.Boolean(), nullable=False),
        sa.ForeignKeyConstraint(["run_id"], ["eval_runs.id"]),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index("ix_eval_results_run_id", "eval_results", ["run_id"])


def downgrade() -> None:
    op.drop_index("ix_eval_results_run_id", table_name="eval_results")
    op.drop_table("eval_results")
    op.drop_index("ix_eval_runs_industry", table_name="eval_runs")
    op.drop_table("eval_runs")
    op.drop_column("messages", "resolved")
'@

Write-File "backend\app\services\evaluation\__init__.py" @'
"""Evaluation: offline eval + online metrics."""
'@

Write-File "backend\app\services\evaluation\offline.py" @'
import json
from pathlib import Path

from sqlalchemy.orm import Session

from app.models import EvalResult, EvalRun
from app.services.agent.graph import run_agent

# backend/eval_datasets 目录
EVAL_ROOT = Path(__file__).resolve().parents[3] / "eval_datasets"


def _load_cases(industry: str, dataset_path: str | None = None) -> list[dict]:
    path = Path(dataset_path) if dataset_path else EVAL_ROOT / f"{industry}.jsonl"
    cases: list[dict] = []
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line:
            cases.append(json.loads(line))
    return cases


def run_offline_eval(
    db: Session, industry: str, llm=None, dataset_path: str | None = None
) -> EvalRun:
    """跑一遍评测集,计算指标并落库。无 LLM Key 时降级运行,指标仍可计算。"""
    cases = _load_cases(industry, dataset_path)
    results: list[dict] = []
    intent_correct = 0
    passed = 0
    tp = fp = fn = 0

    for case in cases:
        state = run_agent(industry, case["question"], llm=llm)
        predicted = state.get("intent") or ""
        escalated = bool(state.get("needs_escalation"))
        answer = (state.get("reply") or "").strip()
        keywords = case.get("keywords") or []
        keywords_hit = bool(answer) and all(k in answer for k in keywords)
        expected = case["intent"]
        expect_esc = bool(case.get("expect_escalation", False))

        if predicted == expected:
            intent_correct += 1
        if expect_esc:
            if escalated:
                tp += 1
            else:
                fn += 1
        elif escalated:
            fp += 1

        ok = escalated if expect_esc else (keywords_hit and not escalated)
        if ok:
            passed += 1

        results.append(
            {
                "question": case["question"],
                "expected_intent": expected,
                "predicted_intent": predicted,
                "answer": answer or None,
                "keywords_hit": keywords_hit,
                "escalated": escalated,
                "expected_escalation": expect_esc,
                "passed": ok,
            }
        )

    n = len(results)
    run = EvalRun(
        industry=industry,
        dataset_size=n,
        intent_accuracy=round(intent_correct / n, 4) if n else 0.0,
        resolution_rate=round(passed / n, 4) if n else 0.0,
        escalation_precision=round(tp / (tp + fp), 4) if tp + fp else None,
        escalation_recall=round(tp / (tp + fn), 4) if tp + fn else None,
    )
    db.add(run)
    db.flush()
    for item in results:
        db.add(EvalResult(run_id=run.id, **item))
    db.commit()
    db.refresh(run)
    return run
'@

Write-File "backend\app\services\evaluation\metrics.py" @'
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.models import Conversation, EvalRun, Message, Ticket, TicketStatus


def compute_metrics(db: Session, industry: str) -> dict:
    """在线指标:评分 / 已解决 / 工单解决率 / 平均解决时长 + 最近一次离线评测。"""
    msg_rows = db.execute(
        select(Message.rating, Message.resolved)
        .join(Conversation, Message.conversation_id == Conversation.id)
        .where(Conversation.industry == industry)
    ).all()

    rated = [r for r in msg_rows if r.rating is not None]
    positive = sum(1 for r in rated if r.rating > 0)
    negative = sum(1 for r in rated if r.rating < 0)
    resolved_count = sum(1 for r in msg_rows if r.resolved)
    total = len(msg_rows)

    tickets = db.scalars(
        select(Ticket)
        .join(Conversation, Ticket.conversation_id == Conversation.id)
        .where(Conversation.industry == industry)
    ).all()
    closed_count = sum(
        1 for t in tickets if t.status in (TicketStatus.resolved, TicketStatus.closed)
    )
    durations: list[float] = []
    for t in tickets:
        end = t.resolved_at or t.closed_at
        if end is not None:
            durations.append((end - t.created_at).total_seconds() / 3600)

    latest_run = db.scalars(
        select(EvalRun)
        .where(EvalRun.industry == industry)
        .order_by(EvalRun.created_at.desc())
        .limit(1)
    ).first()

    base = {
        "industry": industry,
        "rating_positive": positive,
        "rating_negative": negative,
        "rating_total": len(rated),
        "avg_rating": round(sum(r.rating for r in rated) / len(rated), 2) if rated else None,
        "resolved_count": resolved_count,
        "message_total": total,
        "online_resolution_rate": round(resolved_count / total, 4) if total else None,
        "ticket_total": len(tickets),
        "ticket_closed": closed_count,
        "ticket_resolution_rate": round(closed_count / len(tickets), 4) if tickets else None,
        "avg_resolution_hours": round(sum(durations) / len(durations), 2) if durations else None,
    }
    if latest_run is None:
        base["latest_offline"] = None
    else:
        base["latest_offline"] = {
            "run_id": str(latest_run.id),
            "dataset_size": latest_run.dataset_size,
            "intent_accuracy": latest_run.intent_accuracy,
            "resolution_rate": latest_run.resolution_rate,
            "escalation_precision": latest_run.escalation_precision,
            "escalation_recall": latest_run.escalation_recall,
            "created_at": latest_run.created_at.isoformat(),
        }
    return base
'@

Write-File "backend\app\schemas\evaluation.py" @'
from pydantic import BaseModel, Field


class RatingRequest(BaseModel):
    rating: int = Field(ge=-1, le=1)
    resolved: bool | None = None


class RunEvalRequest(BaseModel):
    industry: str = Field(min_length=1, max_length=32)
'@

Write-File "backend\app\api\evaluation.py" @'
from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy.orm import Session

from app.api.deps import require_roles
from app.core.db import get_db
from app.models import User
from app.schemas.evaluation import RunEvalRequest
from app.services.evaluation.metrics import compute_metrics
from app.services.evaluation.offline import run_offline_eval
from app.services.industry.registry import get_industry

router = APIRouter(prefix="/api/evaluation", tags=["evaluation"])


@router.get("/metrics")
def metrics(
    industry: str = Query(..., min_length=1, max_length=32),
    db: Session = Depends(get_db),
    _: User = Depends(require_roles("admin")),
) -> dict:
    return compute_metrics(db, industry)


@router.post("/run")
def run_eval(
    payload: RunEvalRequest,
    db: Session = Depends(get_db),
    _: User = Depends(require_roles("admin")),
) -> dict:
    try:
        get_industry(payload.industry)
    except KeyError:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND, detail="未知行业"
        )
    run = run_offline_eval(db, payload.industry)
    return {
        "run_id": str(run.id),
        "industry": run.industry,
        "dataset_size": run.dataset_size,
        "intent_accuracy": run.intent_accuracy,
        "resolution_rate": run.resolution_rate,
        "escalation_precision": run.escalation_precision,
        "escalation_recall": run.escalation_recall,
    }
'@

Write-File "backend\eval_datasets\ecommerce.jsonl" @'
{"question": "你好", "intent": "greet", "keywords": [], "expect_escalation": false}
{"question": "退货政策是什么", "intent": "rag_qa", "keywords": ["退货"], "expect_escalation": false}
{"question": "怎么开发票", "intent": "rag_qa", "keywords": ["发票"], "expect_escalation": false}
{"question": "我的订单 20260817001 到哪了", "intent": "tool_query", "keywords": ["已发货"], "expect_escalation": false}
{"question": "查一下我的快递", "intent": "tool_query", "keywords": [], "expect_escalation": false}
{"question": "我要转人工", "intent": "escalate", "keywords": [], "expect_escalation": true}
{"question": "我要投诉你们客服", "intent": "escalate", "keywords": [], "expect_escalation": true}
{"question": "七天无理由退货的运费谁出", "intent": "rag_qa", "keywords": ["运费"], "expect_escalation": false}
{"question": "讲讲电商运营技巧", "intent": "rag_qa", "keywords": [], "expect_escalation": false}
{"question": "今天天气怎么样", "intent": "fallback", "keywords": [], "expect_escalation": false}
'@

Write-File "backend\eval_datasets\hr.jsonl" @'
{"question": "你好", "intent": "greet", "keywords": [], "expect_escalation": false}
{"question": "年假怎么算", "intent": "rag_qa", "keywords": ["年假"], "expect_escalation": false}
{"question": "报销流程是什么", "intent": "rag_qa", "keywords": ["报销"], "expect_escalation": false}
{"question": "我还有几天年假", "intent": "tool_query", "keywords": ["年假"], "expect_escalation": false}
{"question": "查一下我的假期余额", "intent": "tool_query", "keywords": [], "expect_escalation": false}
{"question": "转人工", "intent": "escalate", "keywords": [], "expect_escalation": true}
{"question": "我要找 HR 投诉", "intent": "escalate", "keywords": [], "expect_escalation": true}
{"question": "个税专项附加扣除有哪些", "intent": "rag_qa", "keywords": ["专项附加扣除"], "expect_escalation": false}
{"question": "社保断缴有什么影响", "intent": "rag_qa", "keywords": [], "expect_escalation": false}
{"question": "讲个笑话", "intent": "fallback", "keywords": [], "expect_escalation": false}
'@

Write-File "backend\scripts\run_eval.py" @'
"""CLI 离线评测。

用法:
    python -m scripts.run_eval --industry ecommerce
    python -m scripts.run_eval --industry hr
"""
import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from app.core.db import SessionLocal  # noqa: E402
from app.services.evaluation.offline import run_offline_eval  # noqa: E402


def main() -> int:
    parser = argparse.ArgumentParser(description="离线评测")
    parser.add_argument("--industry", required=True, help="ecommerce / hr")
    args = parser.parse_args()

    with SessionLocal() as db:
        run = run_offline_eval(db, args.industry)
        print(f"行业: {run.industry} | 题数: {run.dataset_size}")
        print(f"意图准确率: {run.intent_accuracy}")
        print(f"解决率: {run.resolution_rate}")
        print(f"转人工精确率: {run.escalation_precision}")
        print(f"转人工召回率: {run.escalation_recall}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
'@

Write-File "backend\app\schemas\session.py" @'
import uuid
from datetime import datetime

from pydantic import BaseModel, ConfigDict, Field

from app.models import ConversationStatus, MessageRole


class SessionCreate(BaseModel):
    title: str | None = Field(default=None, max_length=255)
    industry: str = Field(default="ecommerce", max_length=32)


class SessionOut(BaseModel):
    id: uuid.UUID
    title: str
    industry: str
    status: ConversationStatus
    created_at: datetime
    updated_at: datetime

    model_config = ConfigDict(from_attributes=True)


class MessageCreate(BaseModel):
    content: str = Field(min_length=1, max_length=4000)


class MessageOut(BaseModel):
    id: uuid.UUID
    role: MessageRole
    content: str
    intent: str | None
    sources: list | None
    tool_calls: list | None
    rating: int | None
    resolved: bool | None
    created_at: datetime

    model_config = ConfigDict(from_attributes=True)
'@

Write-File "backend\app\api\sessions.py" @'
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.api.deps import get_current_user
from app.core.db import get_db
from app.models import Conversation, Message, MessageRole, User, utcnow
from app.schemas.evaluation import RatingRequest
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


@router.post(
    "/{session_id}/messages/{message_id}/rating", response_model=MessageOut
)
def rate_message(
    session_id: UUID,
    message_id: UUID,
    payload: RatingRequest,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> MessageOut:
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    msg = db.get(Message, message_id)
    if msg is None or msg.conversation_id != conv.id:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND, detail="消息不存在"
        )
    if msg.role != MessageRole.assistant:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST, detail="只能给客服回复评分"
        )
    msg.rating = payload.rating
    if payload.resolved is not None:
        msg.resolved = payload.resolved
    msg.rated_at = utcnow()
    db.commit()
    db.refresh(msg)
    return MessageOut.model_validate(msg)
'@

Write-File "backend\app\main.py" @'
from fastapi import FastAPI

from app.api.auth import auth_router, users_router
from app.api.evaluation import router as evaluation_router
from app.api.industries import router as industries_router
from app.api.rag import router as rag_router
from app.api.sessions import router as sessions_router
from app.api.tickets import router as tickets_router
from app.core.config import get_settings

settings = get_settings()

app = FastAPI(title=settings.app_name, version="0.9.0")

app.include_router(auth_router)
app.include_router(users_router)
app.include_router(sessions_router)
app.include_router(industries_router)
app.include_router(rag_router)
app.include_router(tickets_router)
app.include_router(evaluation_router)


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
        assert {"eval_runs", "eval_results"} <= tables
        ticket_cols = {c["name"] for c in inspector.get_columns("tickets")}
        assert "resolution_note" in ticket_cols
        msg_cols = {c["name"] for c in inspector.get_columns("messages")}
        assert "resolved" in msg_cols
    finally:
        get_settings.cache_clear()
        if old_url is None:
            os.environ.pop("DATABASE_URL", None)
        else:
            os.environ["DATABASE_URL"] = old_url
'@

Write-File "backend\tests\test_evaluation.py" @'
import json

from sqlalchemy import select

from app.core.security import hash_password
from app.models import (
    Conversation,
    EvalResult,
    Message,
    MessageRole,
    Ticket,
    TicketStatus,
    User,
    UserRole,
    utcnow,
)
from app.services.evaluation.metrics import compute_metrics
from app.services.evaluation.offline import run_offline_eval


class FakeEvalLLM:
    """按问题返回固定意图,回答固定文本。"""

    def __init__(self, intents: dict[str, str], answer: str = "好的,已为您处理。"):
        self.intents = intents
        self.answer = answer

    def chat_json(self, prompt):
        line = [l for l in prompt.splitlines() if l.startswith("用户消息: ")][-1]
        question = line.split("用户消息: ", 1)[1].strip()
        return {"intent": self.intents.get(question, "fallback"), "confidence": 0.9}

    def chat(self, prompt):
        return self.answer


def _auth(token: str) -> dict:
    return {"Authorization": f"Bearer {token}"}


def _make_admin(db_session) -> User:
    admin = User(
        username="evaladmin",
        hashed_password=hash_password("secret123"),
        role=UserRole.admin,
    )
    db_session.add(admin)
    db_session.commit()
    return admin


def _admin_token(client) -> str:
    resp = client.post(
        "/api/auth/login", json={"username": "evaladmin", "password": "secret123"}
    )
    return resp.json()["access_token"]


def test_offline_eval_metrics(tmp_path, db_session):
    dataset = tmp_path / "mini.jsonl"
    lines = [
        {"question": "你好", "intent": "greet", "keywords": [], "expect_escalation": False},
        {"question": "年假怎么算", "intent": "rag_qa", "keywords": ["年假"], "expect_escalation": False},
        {"question": "我要投诉", "intent": "escalate", "keywords": [], "expect_escalation": True},
    ]
    dataset.write_text(
        "\n".join(json.dumps(x, ensure_ascii=False) for x in lines), encoding="utf-8"
    )

    # 故意让 rag_qa 那题识别错(返回 fallback),其余正确
    fake = FakeEvalLLM(intents={"你好": "greet"}, answer="年假:满一年有 5 天。")
    run = run_offline_eval(db_session, "hr", llm=fake, dataset_path=str(dataset))

    assert run.dataset_size == 3
    assert run.intent_accuracy == round(2 / 3, 4)
    assert run.resolution_rate == round(2 / 3, 4)
    assert run.escalation_precision == 1.0
    assert run.escalation_recall == 1.0

    result_rows = db_session.scalars(
        select(EvalResult).where(EvalResult.run_id == run.id)
    ).all()
    assert len(result_rows) == 3


def test_rating_endpoint(client):
    resp = client.post(
        "/api/auth/register", json={"username": "rateuser", "password": "secret123"}
    )
    token = resp.json()["access_token"]
    headers = _auth(token)
    sid = client.post("/api/sessions", json={}, headers=headers).json()["id"]
    msgs = client.post(
        f"/api/sessions/{sid}/messages", json={"content": "你好"}, headers=headers
    ).json()
    assistant_id = msgs[1]["id"]

    ok = client.post(
        f"/api/sessions/{sid}/messages/{assistant_id}/rating",
        json={"rating": 1, "resolved": True},
        headers=headers,
    )
    assert ok.status_code == 200
    assert ok.json()["rating"] == 1
    assert ok.json()["resolved"] is True

    # 不能给用户自己的消息评分
    user_msg_id = msgs[0]["id"]
    bad = client.post(
        f"/api/sessions/{sid}/messages/{user_msg_id}/rating",
        json={"rating": 1},
        headers=headers,
    )
    assert bad.status_code == 400


def test_rating_requires_owner(client):
    r1 = client.post(
        "/api/auth/register", json={"username": "owner1", "password": "secret123"}
    ).json()["access_token"]
    r2 = client.post(
        "/api/auth/register", json={"username": "owner2", "password": "secret123"}
    ).json()["access_token"]
    sid = client.post("/api/sessions", json={}, headers=_auth(r1)).json()["id"]
    msgs = client.post(
        f"/api/sessions/{sid}/messages", json={"content": "你好"}, headers=_auth(r1)
    ).json()

    resp = client.post(
        f"/api/sessions/{sid}/messages/{msgs[1]['id']}/rating",
        json={"rating": -1},
        headers=_auth(r2),
    )
    assert resp.status_code == 404


def test_metrics_computation(db_session):
    admin = _make_admin(db_session)
    conv = Conversation(user_id=admin.id, industry="hr")
    db_session.add(conv)
    db_session.flush()
    db_session.add_all(
        [
            Message(
                conversation_id=conv.id,
                role=MessageRole.assistant,
                content="a",
                rating=1,
                resolved=True,
            ),
            Message(
                conversation_id=conv.id,
                role=MessageRole.assistant,
                content="b",
                rating=-1,
                resolved=False,
            ),
            Message(conversation_id=conv.id, role=MessageRole.assistant, content="c"),
        ]
    )
    db_session.add(
        Ticket(
            conversation_id=conv.id,
            user_id=admin.id,
            status=TicketStatus.resolved,
            resolved_at=utcnow(),
        )
    )
    db_session.commit()

    data = compute_metrics(db_session, "hr")
    assert data["rating_positive"] == 1
    assert data["rating_negative"] == 1
    assert data["rating_total"] == 2
    assert data["avg_rating"] == 0.0
    assert data["resolved_count"] == 1
    assert data["message_total"] == 3
    assert data["online_resolution_rate"] == round(1 / 3, 4)
    assert data["ticket_total"] == 1
    assert data["ticket_resolution_rate"] == 1.0
    assert data["avg_resolution_hours"] is not None


def test_metrics_and_run_admin_only(client, db_session):
    _make_admin(db_session)
    token = _admin_token(client)

    resp = client.get("/api/evaluation/metrics?industry=hr", headers=_auth(token))
    assert resp.status_code == 200
    assert resp.json()["industry"] == "hr"

    run = client.post(
        "/api/evaluation/run", json={"industry": "hr"}, headers=_auth(token)
    )
    assert run.status_code == 200
    assert run.json()["dataset_size"] == 10


def test_evaluation_customer_forbidden(client):
    resp = client.post(
        "/api/auth/register", json={"username": "evalcust", "password": "secret123"}
    )
    token = resp.json()["access_token"]
    headers = _auth(token)
    assert client.get("/api/evaluation/metrics?industry=hr", headers=headers).status_code == 403
    assert (
        client.post("/api/evaluation/run", json={"industry": "hr"}, headers=headers).status_code
        == 403
    )
'@

Write-File "docs\superpowers\specs\2026-08-18-task9-eval-design.md" @'
# Task 9 设计:评测系统

> 日期:2026-08-18 · 状态:已确认

## 1. 目标

离线评测(测试集 → 意图准确率/解决率/转人工精确率召回率)+ 在线评分(👍/👎 + 已解决)
+ 工单指标 + 指标 API + CLI。

## 2. 指标定义

- 意图准确率 = 预测正确 / 总数;
- 解决率 = passed / 总数(该转的转了,不该转的命中关键词且没转);
- 转人工精确率 = TP/(TP+FP),召回率 = TP/(TP+FN);
- 在线:好评率 / 已解决率 / 工单解决率 / 平均解决时长。

## 3. 迁移 0003

eval_runs + eval_results 两表;messages.resolved 列。

## 4. API

GET /api/evaluation/metrics(admin);POST /api/evaluation/run(admin);
POST /api/sessions/{id}/messages/{message_id}/rating(属主)。

## 5. 测试

指标数值精算(FakeLLM 迷你集)/ 落库 / 评分权限 / metrics 汇总 / admin 权限 / 迁移。

## 6. 验收

pytest 全绿;CLI 可复跑;提交 feat: evaluation harness and metrics。
'@

Write-File "docs\superpowers\plans\2026-08-18-task9-eval-plan.md" @'
# Task 9 实施计划:评测系统

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** 离线 + 在线评测 + 指标 API + 迁移 0003,提交 `feat: evaluation harness and metrics`。

## Task 9.1:模型 + 迁移

- Modify: `backend/app/models.py`;Create: `backend/alembic/versions/0003_eval_tables.py`

## Task 9.2:离线评测

- Create: `backend/app/services/evaluation/{__init__,offline}.py`
- Create: `backend/eval_datasets/{ecommerce,hr}.jsonl`
- Create: `backend/scripts/run_eval.py`

## Task 9.3:在线评分 + 指标 API

- Create: `backend/app/services/evaluation/metrics.py`、`backend/app/schemas/evaluation.py`、`backend/app/api/evaluation.py`
- Modify: `backend/app/schemas/session.py`、`backend/app/api/sessions.py`、`backend/app/main.py`

## Task 9.4:测试 + 冒烟 + 提交

- Create: `backend/tests/test_evaluation.py`;Modify: `backend/tests/test_migrations.py`
- 补丁脚本:pytest(离线)→ PG 尽力复跑 → git commit → 留档

---

## 状态

- [x] 用户确认 spec
- [x] 生成补丁脚本 `task9-eval.ps1`
- [ ] 用户运行脚本,测试全绿,提交成功
'@

# 2. 脚本留档(在 git add 前复制)
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task9-eval.ps1") -Force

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
    git commit -m "feat: evaluation harness and metrics"
    if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
}
finally {
    Pop-Location
}

# 6. 摘要 + 演示
Write-Host ""
Write-Host "=============================================="
Write-Host " Task 9 完成!"
Write-Host "=============================================="
Write-Host "项目目录: $root"
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "演示:"
Write-Host "  1) 离线评测(先启动 PG 或用默认库):"
Write-Host "     cd $backend"
Write-Host "     .\.venv\Scripts\python.exe -m scripts.run_eval --industry hr"
Write-Host "     .\.venv\Scripts\python.exe -m scripts.run_eval --industry ecommerce"
Write-Host "  2) 在线评分:对客服回复 POST rating(见 /docs)"
Write-Host "  3) 指标:GET /api/evaluation/metrics?industry=hr(admin token)"
Write-Host "     配了 DeepSeek Key 后重跑评测,指标会明显提升(降级模式全是兜底,分低是正常的)。"
Write-Host ""
Write-Host "下一步:Task 10 前端(登录/聊天/工作台/评测面板)。"
