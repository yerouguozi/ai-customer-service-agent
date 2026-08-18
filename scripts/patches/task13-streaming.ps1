# task13-streaming.ps1
# Task 13:token 级流式回复(SSE 真流式)
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task13-streaming.ps1
#
# 前置条件:Task 12 已提交。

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
Write-Host " Task 13:token 级流式"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1。"
}
$backend = Join-Path $root "backend"
$log = git -C $root log --oneline
if (-not ($log -match "customer-service knowledge")) {
    throw "未检测到 Task 12 提交,请先运行 task12-knowledge.ps1。"
}

# 1. 写文件
Write-Host "==> 写入流式能力..."

Write-File "backend\app\services\agent\llm.py" @'
from __future__ import annotations

import json
import re
import time
from queue import Queue
from typing import Protocol

import httpx

from app.core.config import get_settings


class LLM(Protocol):
    def chat(self, prompt: str) -> str: ...

    def chat_json(self, prompt: str) -> dict: ...


class DeepSeekLLM:
    """DeepSeek Chat Completions 客户端:超时 + 指数退避重试 + 流式。"""

    base_url = "https://api.deepseek.com/chat/completions"

    def __init__(
        self,
        api_key: str | None = None,
        model: str | None = None,
        timeout: int | None = None,
        max_retries: int | None = None,
    ):
        settings = get_settings()
        self.api_key = api_key if api_key is not None else settings.deepseek_api_key
        self.model = model if model is not None else settings.llm_model
        self.timeout = timeout if timeout is not None else settings.llm_timeout
        self.max_retries = max_retries if max_retries is not None else settings.llm_max_retries

    def _post(self, payload: dict) -> str:
        if not self.api_key:
            raise RuntimeError("DEEPSEEK_API_KEY 未配置")
        last_err: Exception | None = None
        for attempt in range(self.max_retries):
            try:
                resp = httpx.post(
                    self.base_url,
                    headers={"Authorization": f"Bearer {self.api_key}"},
                    json=payload,
                    timeout=self.timeout,
                )
                resp.raise_for_status()
                return resp.json()["choices"][0]["message"]["content"]
            except Exception as exc:  # noqa: BLE001
                last_err = exc
                time.sleep(2**attempt)  # 指数退避:0,2,4 秒
        raise RuntimeError(f"LLM 调用失败(已重试 {self.max_retries} 次): {last_err}")

    def chat(self, prompt: str) -> str:
        payload = {
            "model": self.model,
            "messages": [{"role": "user", "content": prompt}],
            "temperature": 0.3,
        }
        return self._post(payload).strip()

    def chat_json(self, prompt: str) -> dict:
        content = self.chat(f"{prompt}\n只输出 JSON,不要其他内容。")
        match = re.search(r"\{.*\}", content, re.DOTALL)
        if not match:
            raise ValueError("LLM 未返回 JSON")
        return json.loads(match.group(0))

    def stream_chat(self, prompt: str, on_chunk) -> str:
        """stream=true:逐 token 回调,同时返回完整文本。"""
        if not self.api_key:
            raise RuntimeError("DEEPSEEK_API_KEY 未配置")
        payload = {
            "model": self.model,
            "messages": [{"role": "user", "content": prompt}],
            "temperature": 0.3,
            "stream": True,
        }
        parts: list[str] = []
        with httpx.stream(
            "POST",
            self.base_url,
            headers={"Authorization": f"Bearer {self.api_key}"},
            json=payload,
            timeout=self.timeout,
        ) as resp:
            resp.raise_for_status()
            for line in resp.iter_lines():
                if not line or not line.startswith("data:"):
                    continue
                data = line[len("data:") :].strip()
                if data == "[DONE]":
                    break
                try:
                    chunk = json.loads(data)
                except json.JSONDecodeError:
                    continue
                choices = chunk.get("choices") or []
                if not choices:
                    continue
                delta = (choices[0].get("delta") or {}).get("content")
                if delta:
                    on_chunk(delta)
                    parts.append(delta)
        return "".join(parts)


class StreamingLLM:
    """流式包装器:chat() 逐 token 写入队列并返回完整文本;chat_json() 走非流式。

    让 LangGraph 节点保持同步调用 chat(),同时 token 实时流出。
    """

    def __init__(self, inner: DeepSeekLLM, queue: Queue):
        self.inner = inner
        self.queue = queue

    def chat(self, prompt: str) -> str:
        return self.inner.stream_chat(prompt, self.queue.put)

    def chat_json(self, prompt: str) -> dict:
        return self.inner.chat_json(prompt)


def get_llm() -> LLM | None:
    """有 Key 返回 DeepSeekLLM,无 Key 返回 None(上层走兜底降级)。"""
    settings = get_settings()
    if settings.deepseek_api_key:
        return DeepSeekLLM()
    return None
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


def get_recent_history(db: Session, conversation_id: UUID, limit: int = 6) -> list[dict]:
    """公开入口:最近 N 条历史(流式端点用,保证线程只在请求线程读库)。"""
    return _recent_history(db, conversation_id, limit)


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


@router.post("/{session_id}/messages/stream")
def stream_message(
    session_id: UUID,
    payload: MessageCreate,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> StreamingResponse:
    """SSE 真流式:LLM 逐 token 推送;后台线程跑 Agent,落库用独立 Session。"""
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
            # 降级/无 token 时也发一个 delta,前端打字机仍可用
            yield f"event: delta\ndata: {json.dumps({'text': reply}, ensure_ascii=False)}\n\n"

        # 生成器与请求同线程,直接复用请求的 db 会话落库
        assistant = Message(
            conversation_id=conv.id,
            role=MessageRole.assistant,
            content=reply,
            intent=state.get("intent"),
            sources=state.get("sources"),
            tool_calls=state.get("tool_calls"),
            # 回复比用户消息晚 1 微秒,保证按时间排序时顺序确定
            created_at=now + timedelta(microseconds=1),
        )
        db.add(assistant)
        conv.updated_at = now
        if state.get("needs_escalation"):
            create_ticket_if_needed(
                db, conv, category=state.get("intent"), summary=content
            )
        db.commit()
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

Write-File "backend\tests\test_sessions.py" @'
from app.services.agent.llm import DeepSeekLLM


class FakeStreamingDeepSeek(DeepSeekLLM):
    """模拟 DeepSeek 流式:逐 token 回调,不联网。"""

    def __init__(self):
        super().__init__(api_key="test-key")

    def chat_json(self, prompt):
        return {"intent": "rag_qa", "confidence": 0.9}

    def stream_chat(self, prompt, on_chunk):
        for tok in ["您好", ",", "我是", "电商客服。"]:
            on_chunk(tok)
        return "您好,我是电商客服。"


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
        json={"title": "售后咨询", "industry": "retail"},
        headers=_auth(token),
    )
    assert resp.status_code == 201
    body = resp.json()
    assert body["title"] == "售后咨询"
    assert body["industry"] == "retail"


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


def test_send_message_returns_user_and_fallback(client):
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
    assert msgs[1]["intent"] == "fallback"
    assert msgs[1]["content"]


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


def test_cors_preflight(client):
    resp = client.options(
        "/api/sessions",
        headers={
            "Origin": "http://localhost:5173",
            "Access-Control-Request-Method": "POST",
        },
    )
    assert resp.status_code == 200
    assert resp.headers.get("access-control-allow-origin") == "http://localhost:5173"


def test_stream_message_events(client):
    """降级(无 Key):整段回复作为单个 delta 下发。"""
    token = _register(client, "streamuser")
    sid = client.post("/api/sessions", json={}, headers=_auth(token)).json()["id"]

    with client.stream(
        "POST",
        f"/api/sessions/{sid}/messages/stream",
        json={"content": "你好"},
        headers=_auth(token),
    ) as resp:
        assert resp.status_code == 200
        assert resp.headers["content-type"].startswith("text/event-stream")
        body = resp.read().decode("utf-8")

    assert "event: start" in body
    assert "event: delta" in body
    assert "event: done" in body


def test_stream_message_real_tokens(client, monkeypatch):
    """配 Key(模拟):逐 token 推送,≥2 个 delta,done 带元数据。"""
    from app.api import sessions as sessions_mod

    fake = FakeStreamingDeepSeek()
    monkeypatch.setattr(sessions_mod, "get_llm", lambda: fake)

    token = _register(client, "streamuser2")
    sid = client.post("/api/sessions", json={}, headers=_auth(token)).json()["id"]

    with client.stream(
        "POST",
        f"/api/sessions/{sid}/messages/stream",
        json={"content": "退货政策是什么"},
        headers=_auth(token),
    ) as resp:
        assert resp.status_code == 200
        body = resp.read().decode("utf-8")

    assert body.count("event: delta") >= 2
    assert "event: done" in body
    assert '"intent": "rag_qa"' in body
    assert '"sources"' in body

    # 消息确实落库
    hist = client.get(f"/api/sessions/{sid}/messages", headers=_auth(token)).json()
    assert len(hist) == 2
    assert hist[1]["intent"] == "rag_qa"
'@

# 2. 脚本留档
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task13-streaming.ps1") -Force

# 3. 后端测试(离线)
$python = Join-Path $backend ".venv\Scripts\python.exe"
if (-not (Test-Path $python)) {
    throw "未找到虚拟环境 $python"
}
Write-Host "==> 运行后端测试..."
Push-Location $backend
try {
    & $python -m pytest tests
    if ($LASTEXITCODE -ne 0) { throw "后端测试失败,已中止,不提交" }
}
finally {
    Pop-Location
}

# 4. PostgreSQL 全量复跑(尽力而为;PS 5.1 兼容的 EAP 处理)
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
    $staged = git status --porcelain
    if (-not $staged) {
        Write-Host "  没有需要提交的改动,跳过提交"
    }
    else {
        git commit -m "feat: token-level streaming"
        if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
    }
}
finally {
    Pop-Location
}

# 6. 摘要
Write-Host ""
Write-Host "=============================================="
Write-Host " Task 13 完成!"
Write-Host "=============================================="
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "验证:重启后端(配置了 DEEPSEEK_API_KEY 时),前端发消息会看到逐字打字效果;"
Write-Host "无 Key 时整段下发,功能不受影响。"
Write-Host ""
Write-Host "下一步:Task 14 GitHub Actions CI。"
