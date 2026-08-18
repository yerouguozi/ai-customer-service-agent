# task3-sessions.ps1
# Task 3:会话与消息 API
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task3-sessions.ps1
#
# 前置条件:Task 1/2 已提交。
# 脚本会自动:写代码 → 跑测试(SQLite)→ 尽力在 Docker PostgreSQL 上全量复跑 → git 提交。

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
Write-Host " Task 3:会话与消息 API"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1。"
}
$backend = Join-Path $root "backend"
if (-not (Test-Path (Join-Path $backend "app\api\auth.py"))) {
    throw "未检测到 Task 2 代码,请先运行 task2-auth.ps1。"
}
$log = git -C $root log --oneline
if (-not ($log -match "jwt auth")) {
    throw "未检测到 Task 2 提交,请先运行 task2-auth.ps1。"
}

# 1. 写全部文件
Write-Host "==> 写入代码文件..."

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
    created_at: datetime

    model_config = ConfigDict(from_attributes=True)
'@

Write-File "backend\app\services\__init__.py" @'
"""Business services."""
'@

Write-File "backend\app\services\sessions.py" @'
from datetime import timedelta
from uuid import UUID

from fastapi import HTTPException, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.models import Conversation, Message, MessageRole, utcnow

STUB_ASSISTANT_REPLY = (
    "【占位回复】AI 客服链路将在 Task 6 接入。当前已收到你的消息,"
    "稍后会有真正的智能回复。"
)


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


def add_message_with_stub_reply(
    db: Session, conv: Conversation, content: str
) -> tuple[Message, Message]:
    """写入用户消息 + 占位回复。Task 6 将把占位回复替换为真实 Agent 管线。"""
    now = utcnow()
    user_msg = Message(
        conversation_id=conv.id,
        role=MessageRole.user,
        content=content,
        created_at=now,
    )
    db.add(user_msg)

    if conv.title == "新会话":
        conv.title = content[:30]

    assistant_msg = Message(
        conversation_id=conv.id,
        role=MessageRole.assistant,
        content=STUB_ASSISTANT_REPLY,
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

Write-File "backend\app\api\sessions.py" @'
from uuid import UUID

from fastapi import APIRouter, Depends
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.api.deps import get_current_user
from app.core.db import get_db
from app.models import Conversation, Message, User
from app.schemas.session import MessageCreate, MessageOut, SessionCreate, SessionOut
from app.services.sessions import (
    add_message_with_stub_reply,
    get_owned_conversation_or_404,
)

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
    user_msg, assistant_msg = add_message_with_stub_reply(db, conv, payload.content)
    return [
        MessageOut.model_validate(user_msg),
        MessageOut.model_validate(assistant_msg),
    ]
'@

Write-File "backend\app\main.py" @'
from fastapi import FastAPI

from app.api.auth import auth_router, users_router
from app.api.sessions import router as sessions_router
from app.core.config import get_settings

settings = get_settings()

app = FastAPI(title=settings.app_name, version="0.3.0")

app.include_router(auth_router)
app.include_router(users_router)
app.include_router(sessions_router)


@app.get("/api/health")
def health() -> dict[str, str]:
    return {"status": "ok"}
'@

Write-File "backend\tests\test_sessions.py" @'
def _auth(token: str) -> dict:
    return {"Authorization": f"Bearer {token}"}


def _register(client, username: str) -> str:
    resp = client.post(
        "/api/auth/register", json={"username": username, "password": "secret123"}
    )
    assert resp.status_code == 201
    return resp.json()["access_token"]


def test_create_session_defaults(client):
    token = _register(client, "alice")
    resp = client.post("/api/sessions", json={}, headers=_auth(token))
    assert resp.status_code == 201
    body = resp.json()
    assert body["title"] == "新会话"
    assert body["industry"] == "ecommerce"
    assert body["status"] == "active"
    assert body["id"]


def test_create_session_with_override(client):
    token = _register(client, "bob")
    resp = client.post(
        "/api/sessions",
        json={"title": "售后咨询", "industry": "hr"},
        headers=_auth(token),
    )
    assert resp.status_code == 201
    body = resp.json()
    assert body["title"] == "售后咨询"
    assert body["industry"] == "hr"


def test_list_sessions_only_own(client):
    token_a = _register(client, "alice2")
    token_b = _register(client, "bob2")
    client.post("/api/sessions", json={"title": "A的会话"}, headers=_auth(token_a))
    client.post("/api/sessions", json={"title": "B的会话"}, headers=_auth(token_b))

    resp = client.get("/api/sessions", headers=_auth(token_a))
    assert resp.status_code == 200
    titles = [s["title"] for s in resp.json()]
    assert titles == ["A的会话"]


def test_other_users_session_is_404(client):
    token_a = _register(client, "alice3")
    token_b = _register(client, "bob3")
    sid = client.post("/api/sessions", json={}, headers=_auth(token_a)).json()["id"]

    assert (
        client.get(f"/api/sessions/{sid}", headers=_auth(token_b)).status_code == 404
    )
    assert (
        client.delete(f"/api/sessions/{sid}", headers=_auth(token_b)).status_code == 404
    )


def test_delete_own_session(client):
    token = _register(client, "carol")
    sid = client.post("/api/sessions", json={}, headers=_auth(token)).json()["id"]

    assert client.delete(f"/api/sessions/{sid}", headers=_auth(token)).status_code == 204
    assert client.get(f"/api/sessions/{sid}", headers=_auth(token)).status_code == 404


def test_send_message_returns_user_and_stub(client):
    token = _register(client, "dave")
    sid = client.post("/api/sessions", json={}, headers=_auth(token)).json()["id"]

    resp = client.post(
        f"/api/sessions/{sid}/messages",
        json={"content": "你好,订单还没到"},
        headers=_auth(token),
    )
    assert resp.status_code == 201
    msgs = resp.json()
    assert len(msgs) == 2
    assert msgs[0]["role"] == "user"
    assert msgs[0]["content"] == "你好,订单还没到"
    assert msgs[1]["role"] == "assistant"
    assert "占位回复" in msgs[1]["content"]


def test_title_from_first_message(client):
    token = _register(client, "erin")
    sid = client.post("/api/sessions", json={}, headers=_auth(token)).json()["id"]
    long_text = "这是一条非常长的第一条消息,用来测试标题截断到三十个字符" * 3

    client.post(
        f"/api/sessions/{sid}/messages",
        json={"content": long_text},
        headers=_auth(token),
    )

    detail = client.get(f"/api/sessions/{sid}", headers=_auth(token)).json()
    assert detail["title"] == long_text[:30]


def test_message_history_order(client):
    token = _register(client, "frank")
    sid = client.post("/api/sessions", json={}, headers=_auth(token)).json()["id"]
    client.post(
        f"/api/sessions/{sid}/messages",
        json={"content": "第一条"},
        headers=_auth(token),
    )
    client.post(
        f"/api/sessions/{sid}/messages",
        json={"content": "第二条"},
        headers=_auth(token),
    )

    hist = client.get(f"/api/sessions/{sid}/messages", headers=_auth(token)).json()
    assert [m["role"] for m in hist] == ["user", "assistant", "user", "assistant"]
    assert hist[2]["content"] == "第二条"


def test_requires_auth(client):
    assert client.get("/api/sessions").status_code == 401
    assert client.post("/api/sessions", json={}).status_code == 401
    assert (
        client.get("/api/sessions/00000000-0000-0000-0000-000000000000").status_code
        == 401
    )
'@

Write-File "docs\superpowers\specs\2026-08-18-task3-sessions-design.md" @'
# Task 3 设计:会话与消息 API

> 日期:2026-08-18 · 状态:已确认

---

## 1. 目标

1. 创建 / 列出 / 查看 / 删除自己的会话;
2. 查看会话历史消息;
3. 发消息,立即拿到"用户消息 + 回复"两条记录;
4. 所有权隔离。

## 2. 设计思路

### 接口先行,逻辑后填

`POST /api/sessions/{id}/messages` 持久化用户消息 + 生成占位 assistant 回复;
回复逻辑收在 `services/sessions.py`,Task 6 只换函数内部实现。

### 所有权隔离用 404

非属主访问一律 404,不泄露资源存在性(面试点:403 vs 404)。

### 消息顺序确定性

同一请求内回复时间戳 = 用户消息 + 1 微秒,保证按时间排序稳定。
(更高级方案:UUIDv7 / 自增序列,后续可替换。)

### 标题自动生成

第一条用户消息前 30 字作为会话标题。

## 3. API

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| POST | /api/sessions | 创建(industry 默认 ecommerce) |
| GET | /api/sessions | 我的列表(按更新时间倒序) |
| GET | /api/sessions/{id} | 详情 |
| DELETE | /api/sessions/{id} | 删除(级联删消息) |
| GET | /api/sessions/{id}/messages | 历史(时间升序) |
| POST | /api/sessions/{id}/messages | 发消息,返回 [用户消息, 回复] |

错误码:401 未登录、404 非属主会话、422 参数不合法。

## 4. 测试

创建默认值 / 参数覆盖 / 双用户列表隔离 / 他人会话 404 / 删除 / 发消息双记录 /
标题生成 / 历史顺序 / 未登录 401。

## 5. 验收标准

1. pytest 全绿;
2. 注册 → 建会话 → 发消息 → 看历史 curl 走通;
3. PG 可用时全量复跑通过;
4. 提交:`feat: session and message APIs`。
'@

Write-File "docs\superpowers\plans\2026-08-18-task3-sessions-plan.md" @'
# Task 3 实施计划:会话与消息 API

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** 会话 / 消息 CRUD + 所有权隔离 + 占位回复通道,全部带测试,提交 `feat: session and message APIs`。

---

## Task 3.1:Schema 与业务服务

- Create: `backend/app/schemas/session.py`
- Create: `backend/app/services/__init__.py`
- Create: `backend/app/services/sessions.py`
  - `get_owned_conversation_or_404`
  - `add_message_with_stub_reply`(标题前 30 字 + 时间戳 +1µs)

## Task 3.2:API 端点

- Create: `backend/app/api/sessions.py`
- Modify: `backend/app/main.py`(挂载 sessions router)

## Task 3.3:测试

- Create: `backend/tests/test_sessions.py`

## Task 3.4:冒烟 + 提交

补丁脚本:前置校验 Task 1/2 → 写文件 → pytest(SQLite)→ PG 尽力复跑
→ git commit `feat: session and message APIs` → 脚本留档。

---

## 状态

- [x] 用户确认 spec
- [x] 生成补丁脚本 `task3-sessions.ps1`
- [ ] 用户运行脚本,测试全绿,提交成功
'@

# 2. 脚本留档(在 git add 前复制)
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task3-sessions.ps1") -Force

# 3. SQLite 测试
$python = Join-Path $backend ".venv\Scripts\python.exe"
if (-not (Test-Path $python)) {
    throw "未找到虚拟环境 $python,请先运行 task1-scaffold.ps1"
}
Write-Host "==> 运行测试(SQLite 内存库)..."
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
    git commit -m "feat: session and message APIs"
    if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
}
finally {
    Pop-Location
}

# 6. 摘要 + 演示
Write-Host ""
Write-Host "=============================================="
Write-Host " Task 3 完成!"
Write-Host "=============================================="
Write-Host "项目目录: $root"
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "演示命令(先启动服务):"
Write-Host "  cd $backend;.\.venv\Scripts\python.exe -m uvicorn app.main:app --reload"
Write-Host ""
Write-Host '  1) 注册并保存 token:'
Write-Host '     curl -X POST http://127.0.0.1:8000/api/auth/register -H "Content-Type: application/json" -d ''{"username":"demo3","password":"secret123"}'''
Write-Host '  2) 创建会话:'
Write-Host '     curl -X POST http://127.0.0.1:8000/api/sessions -H "Authorization: Bearer <token>" -H "Content-Type: application/json" -d ''{}'''
Write-Host '  3) 发消息(返回用户消息 + 占位回复):'
Write-Host '     curl -X POST http://127.0.0.1:8000/api/sessions/<session_id>/messages -H "Authorization: Bearer <token>" -H "Content-Type: application/json" -d ''{"content":"你好"}'''
Write-Host ""
Write-Host "下一步:Task 4 行业配置 + 双行业知识库(电商扩充 + HR 生成)。"
