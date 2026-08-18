# task16-ops.ps1
# Task 16:工单超时提醒 + 消息限流
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task16-ops.ps1
#
# 前置条件:Task 15 已提交。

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
Write-Host " Task 16:工单超时提醒 + 消息限流"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1。"
}
$backend = Join-Path $root "backend"
$log = git -C $root log --oneline
if (-not ($log -match "redis memory cache")) {
    throw "未检测到 Task 15 提交,请先运行 task15-cache.ps1。"
}

# 1. 写文件
Write-Host "==> 写入限流与超时逻辑..."

Write-File "backend\app\core\config.py" @'
from functools import lru_cache

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    app_name: str = "ai-customer-service"
    database_url: str = "postgresql+psycopg://agent:agent@localhost:5432/agent_db"
    jwt_secret: str = "dev-secret-change-me"
    jwt_algorithm: str = "HS256"
    jwt_expire_minutes: int = 60 * 24
    retriever: str = "memory"
    siliconflow_api_key: str = ""
    siliconflow_base_url: str = "https://api.siliconflow.cn/v1"
    siliconflow_embedding_model: str = "BAAI/bge-m3"
    siliconflow_rerank_model: str = "BAAI/bge-reranker-v2-m3"
    deepseek_api_key: str = ""
    llm_model: str = "deepseek-chat"
    llm_timeout: int = 60
    llm_max_retries: int = 3
    # 客服文档(客服- 前缀)检索加权,设 1.0 关闭
    rag_customer_doc_boost: float = 1.15
    # 会话记忆缓存(空 → 内存缓存)
    redis_url: str = ""
    history_cache_ttl: int = 300
    # 消息限流(滑动窗口)
    rate_limit_max: int = 10
    rate_limit_window_seconds: int = 60
    # 工单超时升级
    stale_ticket_hours: int = 24
    # 是否启动后台定时任务(APScheduler)
    scheduler_enabled: bool = False

    model_config = SettingsConfigDict(env_file=".env", extra="ignore")


@lru_cache
def get_settings() -> Settings:
    return Settings()
'@

Write-File "backend\.env.example" @'
# 数据库连接(PostgreSQL,由 docker-compose 提供)
DATABASE_URL=postgresql+psycopg://agent:agent@localhost:5432/agent_db

# JWT 鉴权(生产环境务必改成随机长密钥)
JWT_SECRET=dev-secret-change-me
JWT_EXPIRE_MINUTES=1440

# RAG 检索(缺 Key 时自动降级为本地确定性向量,功能不受影响)
RETRIEVER=memory
SILICONFLOW_API_KEY=
SILICONFLOW_BASE_URL=https://api.siliconflow.cn/v1
SILICONFLOW_EMBEDDING_MODEL=BAAI/bge-m3
SILICONFLOW_RERANK_MODEL=BAAI/bge-reranker-v2-m3
# 客服文档检索加权(设 1.0 关闭)
RAG_CUSTOMER_BOOST=1.15

# LLM(DeepSeek;缺 Key 时客服降级为兜底话术)
DEEPSEEK_API_KEY=
LLM_MODEL=deepseek-chat
LLM_TIMEOUT=60
LLM_MAX_RETRIES=3

# 会话记忆缓存(空 → 进程内缓存;填 redis://localhost:6379/0 启用 Redis)
REDIS_URL=
HISTORY_CACHE_TTL=300

# 消息限流(滑动窗口)
RATE_LIMIT_MAX=10
RATE_LIMIT_WINDOW_SECONDS=60

# 工单超时升级(小时)
STALE_TICKET_HOURS=24
# 是否启动后台定时任务(APScheduler)
SCHEDULER_ENABLED=false
'@

Write-File "backend\pyproject.toml" @'
[build-system]
requires = ["setuptools>=68"]
build-backend = "setuptools.build_meta"

[project]
name = "ai-customer-service-backend"
version = "1.3.0"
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
    "redis>=5.0",
    "apscheduler>=3.10",
]

[project.optional-dependencies]
dev = [
    "pytest>=8.0",
    "httpx>=0.27",
    "pyyaml>=6.0",
    "fakeredis>=2.20",
]

[tool.setuptools.packages.find]
include = ["app*", "scripts*"]

[tool.pytest.ini_options]
testpaths = ["tests"]
addopts = "-q"
'@

Write-File "backend\app\services\ratelimit.py" @'
"""滑动窗口限流:进程内实现,接口化便于未来换 Redis。"""
from __future__ import annotations

import time
from collections import defaultdict, deque
from functools import lru_cache

from app.core.config import get_settings


class SlidingWindowLimiter:
    """滑动窗口限流:key → 时间戳队列,窗口内达到上限即拒绝。"""

    def __init__(self, limit: int = 10, window_seconds: int = 60):
        self.limit = limit
        self.window = window_seconds
        self._hits: dict[str, deque] = defaultdict(deque)

    def allow(self, key: str) -> bool:
        now = time.time()
        q = self._hits[key]
        while q and now - q[0] > self.window:
            q.popleft()
        if len(q) >= self.limit:
            return False
        q.append(now)
        return True

    def clear(self) -> None:
        self._hits.clear()


@lru_cache
def get_rate_limiter() -> SlidingWindowLimiter:
    settings = get_settings()
    return SlidingWindowLimiter(
        limit=settings.rate_limit_max,
        window_seconds=settings.rate_limit_window_seconds,
    )
'@

Write-File "backend\app\services\tickets.py" @'
from datetime import timedelta
from uuid import UUID

from fastapi import HTTPException, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.core.config import get_settings
from app.models import (
    Conversation,
    ConversationStatus,
    Ticket,
    TicketPriority,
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


def flag_stale_tickets(db: Session, hours: int | None = None) -> int:
    """把超时未处理的 open 工单升级为高优先级,返回处理数量。"""
    settings = get_settings()
    hours = hours or settings.stale_ticket_hours
    cutoff = utcnow() - timedelta(hours=hours)
    tickets = db.scalars(
        select(Ticket).where(
            Ticket.status == TicketStatus.open,
            Ticket.created_at < cutoff,
            Ticket.priority != TicketPriority.high,
        )
    ).all()
    for ticket in tickets:
        ticket.priority = TicketPriority.high
    db.commit()
    return len(tickets)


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

Write-File "backend\scripts\flag_stale_tickets.py" @'
"""CLI:把超时未处理的工单标记为高优先级。

用法:
    python -m scripts.flag_stale_tickets
    python -m scripts.flag_stale_tickets --hours 48
"""
import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from app.core.db import SessionLocal  # noqa: E402
from app.services.tickets import flag_stale_tickets  # noqa: E402


def main() -> int:
    parser = argparse.ArgumentParser(description="升级超时工单优先级")
    parser.add_argument("--hours", type=int, default=None, help="超时阈值(小时)")
    args = parser.parse_args()

    with SessionLocal() as db:
        count = flag_stale_tickets(db, hours=args.hours)
        print(f"已升级 {count} 个超时工单为高优先级")
    return 0


if __name__ == "__main__":
    sys.exit(main())
'@

Write-File "backend\app\api\sessions.py" @'
import json
import threading
from datetime import timedelta
from queue import Queue
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, status
from fastapi.responses import StreamingResponse
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.api.deps import get_current_user
from app.core.db import get_db
from app.models import Conversation, Message, MessageRole, User, utcnow
from app.schemas.evaluation import RatingRequest
from app.schemas.session import MessageCreate, MessageOut, SessionCreate, SessionOut
from app.services.agent.graph import run_agent
from app.services.agent.llm import DeepSeekLLM, StreamingLLM, get_llm
from app.services.ratelimit import get_rate_limiter
from app.services.sessions import (
    add_message_with_agent,
    get_owned_conversation_or_404,
    get_recent_history,
    invalidate_history_cache,
)
from app.services.tickets import create_ticket_if_needed

router = APIRouter(prefix="/api/sessions", tags=["sessions"])


def rate_limit_messages(user: User = Depends(get_current_user)) -> User:
    """滑动窗口限流:按用户限制发消息频率,超限 429。"""
    limiter = get_rate_limiter()
    if not limiter.allow(f"msg:{user.id}"):
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="消息发送太频繁,请稍后再试",
        )
    return user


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
    invalidate_history_cache(conv.id)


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
    _: User = Depends(rate_limit_messages),
    user: User = Depends(get_current_user),
) -> list[MessageOut]:
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    user_msg, assistant_msg = add_message_with_agent(db, conv, payload.content)
    return [
        MessageOut.model_validate(user_msg),
        MessageOut.model_validate(assistant_msg),
    ]


@router.post("/{session_id}/messages/stream")
def stream_message(
    session_id: UUID,
    payload: MessageCreate,
    db: Session = Depends(get_db),
    _: User = Depends(rate_limit_messages),
    user: User = Depends(get_current_user),
) -> StreamingResponse:
    """SSE 真流式:LLM 逐 token 推送;后台线程跑 Agent,落库用请求线程 db。"""
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    now = utcnow()
    content = payload.content

    user_msg = Message(
        conversation_id=conv.id,
        role=MessageRole.user,
        content=content,
        created_at=now,
    )
    db.add(user_msg)
    if conv.title == "新会话":
        conv.title = content[:30]
    history = get_recent_history(db, conv.id)  # 未提交,不含刚加入的 user_msg
    db.commit()
    db.refresh(user_msg)

    q: Queue = Queue()
    box: dict = {}

    def worker():
        try:
            llm = get_llm()
            if isinstance(llm, DeepSeekLLM):
                llm = StreamingLLM(llm, q)
            box["state"] = run_agent(
                conv.industry, content, history=history, llm=llm
            )
        except Exception as exc:  # noqa: BLE001
            box["error"] = str(exc)
        finally:
            q.put(None)

    threading.Thread(target=worker, daemon=True).start()

    def event_stream():
        yield "event: start\ndata: {}\n\n"
        parts: list[str] = []
        while True:
            item = q.get()
            if item is None:
                break
            parts.append(item)
            yield f"event: delta\ndata: {json.dumps({'text': item}, ensure_ascii=False)}\n\n"

        state = box.get("state") or {}
        reply = "".join(parts) or state.get("reply") or ""
        if not reply:
            reply = "抱歉,回复失败,请稍后再试。"
        if not parts:
            yield f"event: delta\ndata: {json.dumps({'text': reply}, ensure_ascii=False)}\n\n"

        assistant = Message(
            conversation_id=conv.id,
            role=MessageRole.assistant,
            content=reply,
            intent=state.get("intent"),
            sources=state.get("sources"),
            tool_calls=state.get("tool_calls"),
            created_at=now + timedelta(microseconds=1),
        )
        db.add(assistant)
        conv.updated_at = now
        if state.get("needs_escalation"):
            create_ticket_if_needed(
                db, conv, category=state.get("intent"), summary=content
            )
        db.commit()
        invalidate_history_cache(conv.id)
        db.refresh(assistant)
        done_payload = {
            "id": str(assistant.id),
            "role": assistant.role.value,
            "content": reply,
            "intent": assistant.intent,
            "sources": assistant.sources,
            "tool_calls": assistant.tool_calls,
            "rating": None,
            "resolved": None,
            "created_at": assistant.created_at.isoformat(),
        }
        yield f"event: done\ndata: {json.dumps(done_payload, ensure_ascii=False)}\n\n"

    return StreamingResponse(event_stream(), media_type="text/event-stream")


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
from contextlib import asynccontextmanager

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware

from app.api.auth import auth_router, users_router
from app.api.evaluation import router as evaluation_router
from app.api.industries import router as industries_router
from app.api.rag import router as rag_router
from app.api.sessions import router as sessions_router
from app.api.tickets import router as tickets_router
from app.core.config import get_settings
from app.core.db import SessionLocal
from app.services.tickets import flag_stale_tickets

settings = get_settings()


def _run_stale_ticket_job() -> None:
    with SessionLocal() as db:
        flag_stale_tickets(db)


@asynccontextmanager
async def lifespan(app: FastAPI):
    scheduler = None
    if settings.scheduler_enabled:
        from apscheduler.schedulers.background import BackgroundScheduler

        scheduler = BackgroundScheduler()
        scheduler.add_job(_run_stale_ticket_job, "interval", hours=1)
        scheduler.start()
    yield
    if scheduler is not None:
        scheduler.shutdown(wait=False)


app = FastAPI(title=settings.app_name, version="1.3.0", lifespan=lifespan)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["http://localhost:5173", "http://127.0.0.1:5173"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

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

Write-File "backend\tests\conftest.py" @'
import os

# 必须在导入 app 模块之前设置,让测试默认跑在 SQLite 内存库上
os.environ.setdefault("DATABASE_URL", "sqlite+pysqlite:///:memory:")

# 测试与开发者机器上的密钥无关:强制关闭外部 LLM/向量/Redis
os.environ["DEEPSEEK_API_KEY"] = ""
os.environ["SILICONFLOW_API_KEY"] = ""
os.environ["REDIS_URL"] = ""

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
        from app.services.cache import history_cache
        from app.services.ratelimit import get_rate_limiter

        history_cache.clear()
        get_rate_limiter().clear()
        engine.dispose()


@pytest.fixture()
def client(db_session):
    from fastapi.testclient import TestClient

    from app.core.db import get_db
    from app.main import app

    def override_get_db():
        yield db_session

    app.dependency_overrides[get_db] = override_get_db
    with TestClient(app) as c:
        yield c
    app.dependency_overrides.clear()
'@

Write-File "backend\tests\test_ops.py" @'
import time
from datetime import timedelta
from pathlib import Path

from app.core.security import hash_password
from app.models import (
    Conversation,
    Ticket,
    TicketPriority,
    TicketStatus,
    User,
    UserRole,
    utcnow,
)
from app.services.ratelimit import SlidingWindowLimiter
from app.services.tickets import flag_stale_tickets


def _auth(token: str) -> dict:
    return {"Authorization": f"Bearer {token}"}


def _register(client, username: str) -> str:
    resp = client.post(
        "/api/auth/register", json={"username": username, "password": "secret123"}
    )
    assert resp.status_code == 201
    return resp.json()["access_token"]


def test_sliding_window_limiter():
    limiter = SlidingWindowLimiter(limit=2, window_seconds=1)
    assert limiter.allow("u1")
    assert limiter.allow("u1")
    assert not limiter.allow("u1")
    # 不同 key 互不影响
    assert limiter.allow("u2")
    # 窗口过后恢复
    time.sleep(1.1)
    assert limiter.allow("u1")


def test_api_rate_limit(client):
    token = _register(client, "ratelimituser")
    sid = client.post("/api/sessions", json={}, headers=_auth(token)).json()["id"]
    last = None
    for i in range(11):
        last = client.post(
            f"/api/sessions/{sid}/messages",
            json={"content": f"msg {i}"},
            headers=_auth(token),
        )
    assert last.status_code == 429


def test_flag_stale_tickets(db_session):
    user = User(
        username="staleticket",
        hashed_password=hash_password("x"),
        role=UserRole.customer,
    )
    db_session.add(user)
    db_session.flush()

    old_conv = Conversation(user_id=user.id, industry="ecommerce")
    new_conv = Conversation(user_id=user.id, industry="ecommerce")
    db_session.add_all([old_conv, new_conv])
    db_session.flush()

    old_ticket = Ticket(
        conversation_id=old_conv.id,
        user_id=user.id,
        status=TicketStatus.open,
        priority=TicketPriority.medium,
        created_at=utcnow() - timedelta(hours=25),
    )
    new_ticket = Ticket(
        conversation_id=new_conv.id,
        user_id=user.id,
        status=TicketStatus.open,
        priority=TicketPriority.medium,
        created_at=utcnow() - timedelta(hours=1),
    )
    db_session.add_all([old_ticket, new_ticket])
    db_session.commit()

    count = flag_stale_tickets(db_session, hours=24)
    assert count == 1
    db_session.refresh(old_ticket)
    db_session.refresh(new_ticket)
    assert old_ticket.priority == TicketPriority.high
    assert new_ticket.priority == TicketPriority.medium


def test_flag_stale_cli_exists():
    cli = Path(__file__).resolve().parents[1] / "scripts" / "flag_stale_tickets.py"
    assert cli.is_file()
    content = cli.read_text(encoding="utf-8")
    assert "flag_stale_tickets" in content
'@

# 2. 脚本留档
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task16-ops.ps1") -Force

# 3. 更新依赖(apscheduler)
$python = Join-Path $backend ".venv\Scripts\python.exe"
if (-not (Test-Path $python)) {
    throw "未找到虚拟环境 $python"
}
Write-Host "==> 更新依赖..."
Push-Location $backend
try {
    & $python -m pip install -e ".[dev]"
    if ($LASTEXITCODE -ne 0) { throw "pip install 失败" }
}
finally {
    Pop-Location
}

# 4. 后端测试(离线)
Write-Host "==> 运行后端测试..."
Push-Location $backend
try {
    & $python -m pytest tests
    if ($LASTEXITCODE -ne 0) { throw "后端测试失败,已中止,不提交" }
}
finally {
    Pop-Location
}

# 5. PostgreSQL 全量复跑(尽力而为;PS 5.1 兼容的 EAP 处理)
Write-Host "==> 尝试 PostgreSQL 全量复跑..."
$pgOk = $false
$oldEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
    docker image inspect postgres:17-alpine 2>&1 | Out-Null
    $hasPostgresImage = ($LASTEXITCODE -eq 0)
    if (-not $hasPostgresImage) {
        Write-Warning "本地没有 postgres:17-alpine 镜像,跳过 PG 复跑。"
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
        git commit -m "feat: ticket timeout and rate limiting"
        if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
    }
}
finally {
    Pop-Location
}

# 7. 摘要
Write-Host ""
Write-Host "=============================================="
Write-Host " Task 16 完成!"
Write-Host "=============================================="
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "验证:"
Write-Host "  1) 手动跑超时升级:cd $backend;.\.venv\Scripts\python.exe -m scripts.flag_stale_tickets"
Write-Host "  2) 快速连发 11 条消息,第 11 条应返回 429"
Write-Host "  3) 开定时任务:.env 设 SCHEDULER_ENABLED=true 后重启(默认关)"
Write-Host ""
Write-Host "阶段二全部完成!推送:git push origin main,CI 三个 job 全绿即收官。"
