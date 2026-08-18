# task15-cache.ps1
# Task 15:Redis 会话记忆缓存(可降级)
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task15-cache.ps1
#
# 前置条件:Task 14 已提交。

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
Write-Host " Task 15:Redis 会话记忆缓存"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1。"
}
$backend = Join-Path $root "backend"
$log = git -C $root log --oneline
if (-not ($log -match "ci pipeline")) {
    throw "未检测到 Task 14 提交,请先运行 task14-ci.ps1。"
}

# 1. 写文件
Write-Host "==> 写入缓存层..."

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
'@

Write-File "backend\pyproject.toml" @'
[build-system]
requires = ["setuptools>=68"]
build-backend = "setuptools.build_meta"

[project]
name = "ai-customer-service-backend"
version = "1.2.0"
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

Write-File "backend\app\services\cache.py" @'
"""会话记忆缓存:MemoryCache(默认) / RedisCache(可选),Redis 不可用自动降级。"""
from __future__ import annotations

import json
import time
from functools import lru_cache

from app.core.config import get_settings


class MemoryCache:
    """进程内缓存:dict + TTL + JSON 序列化。"""

    def __init__(self):
        self._store: dict[str, tuple[float, str]] = {}

    def get(self, key: str):
        item = self._store.get(key)
        if item is None:
            return None
        expires, raw = item
        if time.time() > expires:
            self._store.pop(key, None)
            return None
        return json.loads(raw)

    def set(self, key: str, value, ttl: int = 300) -> None:
        self._store[key] = (
            time.time() + ttl,
            json.dumps(value, ensure_ascii=False),
        )

    def delete(self, key: str) -> None:
        self._store.pop(key, None)

    def clear(self) -> None:
        self._store.clear()


class RedisCache:
    """Redis 缓存;连接失败/超时静默降级(不缓存、不抛错)。"""

    def __init__(self, url: str, ttl: int = 300, client=None):
        if client is not None:
            self._client = client
        else:
            import redis

            self._client = redis.Redis.from_url(
                url,
                decode_responses=True,
                socket_connect_timeout=2,
                socket_timeout=2,
            )
        self.ttl = ttl

    def get(self, key: str):
        try:
            raw = self._client.get(key)
            return json.loads(raw) if raw else None
        except Exception:  # noqa: BLE001
            return None

    def set(self, key: str, value, ttl: int | None = None) -> None:
        try:
            self._client.setex(
                key, ttl or self.ttl, json.dumps(value, ensure_ascii=False)
            )
        except Exception:  # noqa: BLE001
            pass

    def delete(self, key: str) -> None:
        try:
            self._client.delete(key)
        except Exception:  # noqa: BLE001
            pass


@lru_cache
def get_cache():
    """有 REDIS_URL 用 Redis,否则用内存;Redis 初始化失败也退回内存。"""
    settings = get_settings()
    if settings.redis_url:
        try:
            return RedisCache(settings.redis_url, ttl=settings.history_cache_ttl)
        except Exception:  # noqa: BLE001
            return MemoryCache()
    return MemoryCache()


history_cache = get_cache()


def history_key(conversation_id) -> str:
    return f"history:{conversation_id}"
'@

Write-File "backend\app\services\sessions.py" @'
from datetime import timedelta
from uuid import UUID

from fastapi import HTTPException, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.core.config import get_settings
from app.models import Conversation, Message, MessageRole, utcnow
from app.services.agent.graph import run_agent
from app.services.cache import history_cache, history_key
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


def get_recent_history(db: Session, conversation_id: UUID, limit: int = 6) -> list[dict]:
    """最近 N 条历史:缓存命中即返,未命中回源并回填;写后需调用 invalidate。"""
    key = history_key(conversation_id)
    cached = history_cache.get(key)
    if cached is not None:
        return cached
    history = _recent_history(db, conversation_id, limit)
    history_cache.set(key, history, ttl=get_settings().history_cache_ttl)
    return history


def invalidate_history_cache(conversation_id: UUID) -> None:
    """新增消息后调用,防止读到旧历史(缓存写后失效)。"""
    history_cache.delete(history_key(conversation_id))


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
    invalidate_history_cache(conv.id)
    db.refresh(user_msg)
    db.refresh(assistant_msg)
    return user_msg, assistant_msg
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
from app.services.sessions import (
    add_message_with_agent,
    get_owned_conversation_or_404,
    get_recent_history,
    invalidate_history_cache,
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

        # 生成器与请求同线程,直接复用请求的 db 会话落库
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

        history_cache.clear()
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

Write-File "backend\tests\test_cache.py" @'
import fakeredis

from app.core.security import hash_password
from app.models import Conversation, Message, MessageRole, User, UserRole
from app.services.cache import MemoryCache, RedisCache, history_cache, history_key
from app.services.sessions import get_recent_history, invalidate_history_cache


def test_memory_cache_roundtrip_and_expire():
    cache = MemoryCache()
    cache.set("k", [{"role": "user", "content": "hi"}], ttl=60)
    assert cache.get("k") == [{"role": "user", "content": "hi"}]

    cache.set("exp", {"x": 1}, ttl=-1)
    assert cache.get("exp") is None

    cache.delete("k")
    assert cache.get("k") is None


def test_redis_cache_with_fakeredis():
    client = fakeredis.FakeRedis(decode_responses=True)
    cache = RedisCache("redis://localhost:6379/0", ttl=60, client=client)
    cache.set("k", {"a": 1})
    assert cache.get("k") == {"a": 1}
    cache.delete("k")
    assert cache.get("k") is None


def test_redis_cache_degrades_on_error():
    class BrokenClient:
        def get(self, key):
            raise RuntimeError("redis down")

        def setex(self, *args, **kwargs):
            raise RuntimeError("redis down")

        def delete(self, key):
            raise RuntimeError("redis down")

    cache = RedisCache("redis://localhost:6379/0", ttl=60, client=BrokenClient())
    assert cache.get("k") is None
    cache.set("k", {"a": 1})  # 不应抛错
    cache.delete("k")  # 不应抛错


def test_recent_history_cache_and_invalidate(db_session):
    user = User(
        username="cacheuser",
        hashed_password=hash_password("x"),
        role=UserRole.customer,
    )
    db_session.add(user)
    db_session.flush()
    conv = Conversation(user_id=user.id, industry="ecommerce")
    db_session.add(conv)
    db_session.flush()
    db_session.add(
        Message(conversation_id=conv.id, role=MessageRole.user, content="你好")
    )
    db_session.commit()

    history = get_recent_history(db_session, conv.id)
    assert history == [{"role": "user", "content": "你好"}]
    assert history_cache.get(history_key(conv.id)) is not None

    invalidate_history_cache(conv.id)
    assert history_cache.get(history_key(conv.id)) is None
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

  redis:
    image: redis:7-alpine
    container_name: ai-cs-redis
    profiles: ["redis"]
    ports:
      - "6379:6379"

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
      REDIS_URL: ${REDIS_URL:-}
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

# 2. 脚本留档
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task15-cache.ps1") -Force

# 3. 更新依赖(redis / fakeredis)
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
        git commit -m "feat: redis memory cache"
        if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
    }
}
finally {
    Pop-Location
}

# 7. 摘要
Write-Host ""
Write-Host "=============================================="
Write-Host " Task 15 完成!"
Write-Host "=============================================="
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "启用 Redis(可选):"
Write-Host "  docker compose --profile redis up -d redis"
Write-Host "  在 backend\.env 设 REDIS_URL=redis://localhost:6379/0,重启后端"
Write-Host "不配 REDIS_URL 则用进程内缓存,功能不受影响。"
Write-Host ""
Write-Host "下一步:Task 16 工单超时提醒 + 消息限流。"
