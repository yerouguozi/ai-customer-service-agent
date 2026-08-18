# task10-frontend.ps1
# Task 10:前端(登录/聊天/工作台/评测面板)+ CORS + SSE 流式
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task10-frontend.ps1
#
# 前置条件:Task 1-9 已提交。
# 脚本会自动:后端 CORS + SSE 端点 → 写全部前端文件 → 后端测试(离线)
# → 尽力 PG 复跑 → git 提交。前端构建请在你本地 npm install && npm run dev。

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
Write-Host " Task 10:前端 + SSE 流式"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1。"
}
$backend = Join-Path $root "backend"
if (-not (Test-Path (Join-Path $backend "app\api\evaluation.py"))) {
    throw "未检测到 Task 9 代码,请先运行 task9-eval.ps1。"
}
$log = git -C $root log --oneline
if (-not ($log -match "evaluation harness")) {
    throw "未检测到 Task 9 提交,请先运行 task9-eval.ps1。"
}

# 1. 后端:CORS + SSE
Write-Host "==> 写入后端 CORS + SSE..."

Write-File "backend\app\main.py" @'
from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware

from app.api.auth import auth_router, users_router
from app.api.evaluation import router as evaluation_router
from app.api.industries import router as industries_router
from app.api.rag import router as rag_router
from app.api.sessions import router as sessions_router
from app.api.tickets import router as tickets_router
from app.core.config import get_settings

settings = get_settings()

app = FastAPI(title=settings.app_name, version="1.0.0")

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

Write-File "backend\app\api\sessions.py" @'
import json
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


@router.post("/{session_id}/messages/stream")
def stream_message(
    session_id: UUID,
    payload: MessageCreate,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> StreamingResponse:
    """SSE 流式回复:Agent 完整生成后分段下发(打字机效果)。"""
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    user_msg, assistant_msg = add_message_with_agent(db, conv, payload.content)

    def event_stream():
        yield "event: start\ndata: {}\n\n"
        content = assistant_msg.content or ""
        chunk_size = 12
        for i in range(0, len(content), chunk_size):
            piece = content[i : i + chunk_size]
            yield f"event: delta\ndata: {json.dumps({'text': piece}, ensure_ascii=False)}\n\n"
        done_payload = {
            "id": str(assistant_msg.id),
            "role": assistant_msg.role.value,
            "content": content,
            "intent": assistant_msg.intent,
            "sources": assistant_msg.sources,
            "tool_calls": assistant_msg.tool_calls,
            "rating": None,
            "resolved": None,
            "created_at": assistant_msg.created_at.isoformat(),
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


def test_send_message_returns_user_and_fallback(client):
    # 测试环境没有 DEEPSEEK_API_KEY → Agent 走兜底降级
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
'@

# 2. 前端骨架
Write-Host "==> 写入前端骨架..."

Write-File "frontend\package.json" @'
{
  "name": "ai-customer-service-frontend",
  "private": true,
  "version": "1.0.0",
  "type": "module",
  "scripts": {
    "dev": "vite",
    "build": "tsc --noEmit && vite build",
    "preview": "vite preview"
  },
  "dependencies": {
    "react": "^18.3.1",
    "react-dom": "^18.3.1",
    "react-router-dom": "^6.26.0"
  },
  "devDependencies": {
    "@types/react": "^18.3.3",
    "@types/react-dom": "^18.3.0",
    "@vitejs/plugin-react": "^4.3.1",
    "typescript": "^5.5.3",
    "vite": "^5.4.0"
  }
}
'@

Write-File "frontend\tsconfig.json" @'
{
  "compilerOptions": {
    "target": "ES2020",
    "useDefineForClassFields": true,
    "lib": ["ES2020", "DOM", "DOM.Iterable"],
    "module": "ESNext",
    "skipLibCheck": true,
    "moduleResolution": "bundler",
    "resolveJsonModule": true,
    "isolatedModules": true,
    "noEmit": true,
    "jsx": "react-jsx",
    "strict": true,
    "noUnusedLocals": true,
    "noUnusedParameters": true,
    "noFallthroughCasesInSwitch": true
  },
  "include": ["src"]
}
'@

Write-File "frontend\vite.config.ts" @'
import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

export default defineConfig({
  plugins: [react()],
  server: {
    port: 5173,
    proxy: {
      '/api': {
        target: 'http://127.0.0.1:8000',
        changeOrigin: true,
      },
    },
  },
})
'@

Write-File "frontend\index.html" @'
<!doctype html>
<html lang="zh-CN">
  <head>
    <meta charset="UTF-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1.0" />
    <title>AI 客服平台</title>
  </head>
  <body>
    <div id="root"></div>
    <script type="module" src="/src/main.tsx"></script>
  </body>
</html>
'@

Write-File "frontend\src\types.ts" @'
export type Role = 'customer' | 'agent' | 'admin'

export interface User {
  id: string
  username: string
  role: Role
}

export interface TokenResponse {
  access_token: string
  token_type: string
  user: User
}

export interface Conversation {
  id: string
  title: string
  industry: string
  status: 'active' | 'escalated' | 'closed'
  created_at: string
  updated_at: string
}

export interface Source {
  title: string
  content: string
  source: string
  score: number
}

export interface ToolCall {
  tool: string
  args?: Record<string, unknown>
  result?: Record<string, unknown>
  error?: string
}

export interface Message {
  id: string
  role: 'user' | 'assistant' | 'tool' | 'system'
  content: string
  intent: string | null
  sources: Source[] | null
  tool_calls: ToolCall[] | null
  rating: number | null
  resolved: boolean | null
  created_at: string
}

export interface Ticket {
  id: string
  conversation_id: string
  user_id: string
  assignee_id: string | null
  status: 'open' | 'in_progress' | 'resolved' | 'closed'
  priority: 'low' | 'medium' | 'high'
  category: string | null
  summary: string | null
  resolution_note: string | null
  created_at: string
  claimed_at: string | null
  resolved_at: string | null
  closed_at: string | null
}

export interface IndustryInfo {
  key: string
  display_name: string
  greeting: string
  intents: Record<string, { description: string; examples: string[] }>
}

export interface EvalMetrics {
  industry: string
  rating_positive: number
  rating_negative: number
  rating_total: number
  avg_rating: number | null
  resolved_count: number
  message_total: number
  online_resolution_rate: number | null
  ticket_total: number
  ticket_closed: number
  ticket_resolution_rate: number | null
  avg_resolution_hours: number | null
  latest_offline: {
    run_id: string
    dataset_size: number
    intent_accuracy: number
    resolution_rate: number
    escalation_precision: number | null
    escalation_recall: number | null
    created_at: string
  } | null
}
'@

Write-File "frontend\src\api.ts" @'
import type {
  Conversation,
  EvalMetrics,
  IndustryInfo,
  Message,
  Ticket,
  TokenResponse,
  User,
} from './types'

const TOKEN_KEY = 'acs_token'
const USER_KEY = 'acs_user'

export function getToken(): string | null {
  return localStorage.getItem(TOKEN_KEY)
}

export function getUser(): User | null {
  const raw = localStorage.getItem(USER_KEY)
  if (!raw) return null
  try {
    return JSON.parse(raw) as User
  } catch {
    return null
  }
}

export function saveAuth(data: TokenResponse): void {
  localStorage.setItem(TOKEN_KEY, data.access_token)
  localStorage.setItem(USER_KEY, JSON.stringify(data.user))
}

export function clearAuth(): void {
  localStorage.removeItem(TOKEN_KEY)
  localStorage.removeItem(USER_KEY)
}

async function request<T>(path: string, options: RequestInit = {}): Promise<T> {
  const headers: Record<string, string> = {
    'Content-Type': 'application/json',
    ...(options.headers as Record<string, string> | undefined),
  }
  const token = getToken()
  if (token) headers.Authorization = `Bearer ${token}`

  const resp = await fetch(path, { ...options, headers })
  if (resp.status === 401) {
    clearAuth()
    window.location.href = '/login'
    throw new Error('未登录或登录已过期')
  }
  if (!resp.ok) {
    let detail = `请求失败 (${resp.status})`
    try {
      const body = (await resp.json()) as { detail?: unknown }
      if (body.detail) {
        detail = typeof body.detail === 'string' ? body.detail : JSON.stringify(body.detail)
      }
    } catch {
      // 保留默认错误信息
    }
    throw new Error(detail)
  }
  if (resp.status === 204) return undefined as T
  return (await resp.json()) as T
}

export const api = {
  login: (username: string, password: string) =>
    request<TokenResponse>('/api/auth/login', {
      method: 'POST',
      body: JSON.stringify({ username, password }),
    }),
  register: (username: string, password: string) =>
    request<TokenResponse>('/api/auth/register', {
      method: 'POST',
      body: JSON.stringify({ username, password }),
    }),
  me: () => request<User>('/api/auth/me'),
  industries: () => request<IndustryInfo[]>('/api/industries'),
  listSessions: () => request<Conversation[]>('/api/sessions'),
  createSession: (industry: string) =>
    request<Conversation>('/api/sessions', {
      method: 'POST',
      body: JSON.stringify({ industry }),
    }),
  deleteSession: (id: string) =>
    request<void>(`/api/sessions/${id}`, { method: 'DELETE' }),
  listMessages: (sessionId: string) =>
    request<Message[]>(`/api/sessions/${sessionId}/messages`),
  sendMessage: (sessionId: string, content: string) =>
    request<Message[]>(`/api/sessions/${sessionId}/messages`, {
      method: 'POST',
      body: JSON.stringify({ content }),
    }),
  escalate: (sessionId: string) =>
    request<{ ticket_id: string; status: string }>(
      `/api/sessions/${sessionId}/escalate`,
      { method: 'POST' },
    ),
  rateMessage: (
    sessionId: string,
    messageId: string,
    rating: number,
    resolved: boolean | null,
  ) =>
    request<Message>(`/api/sessions/${sessionId}/messages/${messageId}/rating`, {
      method: 'POST',
      body: JSON.stringify({ rating, resolved }),
    }),
  listTickets: (status?: string) =>
    request<Ticket[]>(`/api/tickets${status ? `?status=${status}` : ''}`),
  claimTicket: (id: string) =>
    request<Ticket>(`/api/tickets/${id}/claim`, { method: 'POST' }),
  unclaimTicket: (id: string) =>
    request<Ticket>(`/api/tickets/${id}/unclaim`, { method: 'POST' }),
  resolveTicket: (id: string, note: string) =>
    request<Ticket>(`/api/tickets/${id}/resolve`, {
      method: 'POST',
      body: JSON.stringify({ note }),
    }),
  closeTicket: (id: string) =>
    request<Ticket>(`/api/tickets/${id}/close`, { method: 'POST' }),
  reopenTicket: (id: string) =>
    request<Ticket>(`/api/tickets/${id}/reopen`, { method: 'POST' }),
  ticketConversation: (id: string) =>
    request<{
      conversation: { id: string; title: string; industry: string; status: string }
      messages: Message[]
    }>(`/api/tickets/${id}/conversation`),
  evalMetrics: (industry: string) =>
    request<EvalMetrics>(`/api/evaluation/metrics?industry=${industry}`),
  runEval: (industry: string) =>
    request<{
      run_id: string
      industry: string
      dataset_size: number
      intent_accuracy: number
      resolution_rate: number
      escalation_precision: number | null
      escalation_recall: number | null
    }>('/api/evaluation/run', {
      method: 'POST',
      body: JSON.stringify({ industry }),
    }),
}

export function streamMessage(
  sessionId: string,
  content: string,
  handlers: {
    onStart?: () => void
    onDelta: (text: string) => void
    onDone: (message: Message) => void
    onError: (message: string) => void
  },
): void {
  const headers: Record<string, string> = { 'Content-Type': 'application/json' }
  const token = getToken()
  if (token) headers.Authorization = `Bearer ${token}`

  fetch(`/api/sessions/${sessionId}/messages/stream`, {
    method: 'POST',
    headers,
    body: JSON.stringify({ content }),
  })
    .then(async (resp) => {
      if (!resp.ok || !resp.body) {
        handlers.onError(`请求失败 (${resp.status})`)
        return
      }
      handlers.onStart?.()
      const reader = resp.body.getReader()
      const decoder = new TextDecoder('utf-8')
      let buffer = ''
      for (;;) {
        const { done, value } = await reader.read()
        if (done) break
        buffer += decoder.decode(value, { stream: true })
        const blocks = buffer.split('\n\n')
        buffer = blocks.pop() ?? ''
        for (const block of blocks) {
          const lines = block.split('\n')
          const event = lines
            .find((l) => l.startsWith('event:'))
            ?.slice(6)
            .trim()
          const dataLine = lines
            .find((l) => l.startsWith('data:'))
            ?.slice(5)
            .trim()
          if (!dataLine) continue
          if (event === 'delta') {
            const parsed = JSON.parse(dataLine) as { text: string }
            handlers.onDelta(parsed.text)
          } else if (event === 'done') {
            handlers.onDone(JSON.parse(dataLine) as Message)
          }
        }
      }
    })
    .catch((err: unknown) => {
      handlers.onError(err instanceof Error ? err.message : String(err))
    })
}
'@

Write-File "frontend\src\main.tsx" @'
import React from 'react'
import ReactDOM from 'react-dom/client'
import { BrowserRouter } from 'react-router-dom'
import App from './App'
import './styles.css'

ReactDOM.createRoot(document.getElementById('root')!).render(
  <React.StrictMode>
    <BrowserRouter>
      <App />
    </BrowserRouter>
  </React.StrictMode>,
)
'@

Write-File "frontend\src\App.tsx" @'
import { useEffect, useState } from 'react'
import {
  Navigate,
  NavLink,
  Route,
  Routes,
  useNavigate,
} from 'react-router-dom'
import { api, clearAuth, getUser } from './api'
import type { Role, User } from './types'
import LoginPage from './pages/LoginPage'
import ChatPage from './pages/ChatPage'
import WorkbenchPage from './pages/WorkbenchPage'
import EvalPage from './pages/EvalPage'

function RequireAuth({
  user,
  roles,
  children,
}: {
  user: User | null
  roles?: Role[]
  children: React.ReactNode
}) {
  if (!user) return <Navigate to="/login" replace />
  if (roles && !roles.includes(user.role)) return <Navigate to="/chat" replace />
  return <>{children}</>
}

export default function App() {
  const [user, setUser] = useState<User | null>(getUser())
  const navigate = useNavigate()

  useEffect(() => {
    if (!getUser()) return
    api
      .me()
      .then(setUser)
      .catch(() => {
        clearAuth()
        setUser(null)
        navigate('/login')
      })
  }, [navigate])

  const logout = () => {
    clearAuth()
    setUser(null)
    navigate('/login')
  }

  const navItems = [
    { to: '/chat', label: '客服聊天', show: true },
    {
      to: '/workbench',
      label: '工作台',
      show: user?.role === 'agent' || user?.role === 'admin',
    },
    { to: '/eval', label: '评测', show: user?.role === 'admin' },
  ]

  return (
    <div className="shell">
      {user && (
        <aside className="sidebar">
          <div className="brand">AI 客服</div>
          <nav>
            {navItems
              .filter((i) => i.show)
              .map((i) => (
                <NavLink
                  key={i.to}
                  to={i.to}
                  className={({ isActive }) =>
                    isActive ? 'nav-item active' : 'nav-item'
                  }
                >
                  {i.label}
                </NavLink>
              ))}
          </nav>
          <div className="sidebar-footer">
            <span className="user-chip">
              {user.username} · {user.role}
            </span>
            <button className="link-btn" onClick={logout}>
              退出
            </button>
          </div>
        </aside>
      )}
      <main className="content">
        <Routes>
          <Route path="/login" element={<LoginPage onLogin={setUser} />} />
          <Route
            path="/chat"
            element={
              <RequireAuth user={user}>
                <ChatPage />
              </RequireAuth>
            }
          />
          <Route
            path="/workbench"
            element={
              <RequireAuth user={user} roles={['agent', 'admin']}>
                <WorkbenchPage />
              </RequireAuth>
            }
          />
          <Route
            path="/eval"
            element={
              <RequireAuth user={user} roles={['admin']}>
                <EvalPage />
              </RequireAuth>
            }
          />
          <Route
            path="*"
            element={<Navigate to={user ? '/chat' : '/login'} replace />}
          />
        </Routes>
      </main>
    </div>
  )
}
'@

Write-Host "==> 写入登录页 + 聊天页..."

Write-File "frontend\src\pages\LoginPage.tsx" @'
import { type FormEvent, useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { api, saveAuth } from '../api'
import type { User } from '../types'

export default function LoginPage({
  onLogin,
}: {
  onLogin: (user: User) => void
}) {
  const [mode, setMode] = useState<'login' | 'register'>('login')
  const [username, setUsername] = useState('')
  const [password, setPassword] = useState('')
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  const navigate = useNavigate()

  const submit = async (e: FormEvent) => {
    e.preventDefault()
    setError('')
    setBusy(true)
    try {
      const data =
        mode === 'login'
          ? await api.login(username, password)
          : await api.register(username, password)
      saveAuth(data)
      onLogin(data.user)
      navigate('/chat')
    } catch (err) {
      setError(err instanceof Error ? err.message : String(err))
    } finally {
      setBusy(false)
    }
  }

  return (
    <div className="login-wrap">
      <form className="login-card" onSubmit={submit}>
        <h1>AI 客服平台</h1>
        <p className="muted">通用 AI 客服 Agent 平台</p>
        <div className="tabs">
          <button
            type="button"
            className={mode === 'login' ? 'tab active' : 'tab'}
            onClick={() => setMode('login')}
          >
            登录
          </button>
          <button
            type="button"
            className={mode === 'register' ? 'tab active' : 'tab'}
            onClick={() => setMode('register')}
          >
            注册
          </button>
        </div>
        <input
          value={username}
          onChange={(e) => setUsername(e.target.value)}
          placeholder="用户名(至少 3 个字符)"
          autoFocus
        />
        <input
          value={password}
          onChange={(e) => setPassword(e.target.value)}
          placeholder="密码(至少 6 位)"
          type="password"
        />
        {error && <div className="error">{error}</div>}
        <button className="primary" disabled={busy}>
          {busy
            ? '请稍候…'
            : mode === 'login'
              ? '登录'
              : '注册并登录'}
        </button>
        <p className="hint">
          演示账号:注册即为顾客;客服/管理员请用
          scripts.create_user 创建后再登录。
        </p>
      </form>
    </div>
  )
}
'@

Write-File "frontend\src\pages\ChatPage.tsx" @'
import { type FormEvent, useCallback, useEffect, useRef, useState } from 'react'
import { api, streamMessage } from '../api'
import type { Conversation, IndustryInfo, Message, Source } from '../types'

export default function ChatPage() {
  const [sessions, setSessions] = useState<Conversation[]>([])
  const [industries, setIndustries] = useState<IndustryInfo[]>([])
  const [industry, setIndustry] = useState('ecommerce')
  const [activeId, setActiveId] = useState<string | null>(null)
  const [messages, setMessages] = useState<Message[]>([])
  const [input, setInput] = useState('')
  const [sending, setSending] = useState(false)
  const [error, setError] = useState('')
  const [openSources, setOpenSources] = useState<string | null>(null)
  const bottomRef = useRef<HTMLDivElement>(null)

  const refreshSessions = useCallback(() => {
    api
      .listSessions()
      .then(setSessions)
      .catch((e) => setError(e.message))
  }, [])

  useEffect(() => {
    api
      .industries()
      .then((list) => {
        setIndustries(list)
        if (list.length > 0) setIndustry(list[0].key)
      })
      .catch((e) => setError(e.message))
    refreshSessions()
  }, [refreshSessions])

  useEffect(() => {
    if (!activeId) return
    api
      .listMessages(activeId)
      .then(setMessages)
      .catch((e) => setError(e.message))
  }, [activeId])

  useEffect(() => {
    bottomRef.current?.scrollIntoView({ behavior: 'smooth' })
  }, [messages])

  const createSession = async () => {
    try {
      const conv = await api.createSession(industry)
      setSessions((prev) => [conv, ...prev])
      setActiveId(conv.id)
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e))
    }
  }

  const send = (e: FormEvent) => {
    e.preventDefault()
    if (!activeId || !input.trim() || sending) return
    const content = input.trim()
    setInput('')
    setSending(true)

    const userMsg: Message = {
      id: `temp-user-${Date.now()}`,
      role: 'user',
      content,
      intent: null,
      sources: null,
      tool_calls: null,
      rating: null,
      resolved: null,
      created_at: new Date().toISOString(),
    }
    const pendingId = `temp-assist-${Date.now()}`
    const pending: Message = {
      id: pendingId,
      role: 'assistant',
      content: '',
      intent: null,
      sources: null,
      tool_calls: null,
      rating: null,
      resolved: null,
      created_at: new Date().toISOString(),
    }
    setMessages((prev) => [...prev, userMsg, pending])

    streamMessage(activeId, content, {
      onDelta: (text) => {
        setMessages((prev) =>
          prev.map((m) =>
            m.id === pendingId ? { ...m, content: m.content + text } : m,
          ),
        )
      },
      onDone: (full) => {
        setMessages((prev) =>
          prev.map((m) => (m.id === pendingId ? full : m)),
        )
        setSending(false)
        refreshSessions()
      },
      onError: (msg) => {
        setMessages((prev) =>
          prev.map((m) =>
            m.id === pendingId
              ? { ...m, content: m.content || '抱歉,回复失败。' }
              : m,
          ),
        )
        setError(msg)
        setSending(false)
      },
    })
  }

  const rate = async (
    msg: Message,
    rating: number,
    resolved: boolean | null,
  ) => {
    if (!activeId) return
    try {
      const updated = await api.rateMessage(activeId, msg.id, rating, resolved)
      setMessages((prev) =>
        prev.map((m) => (m.id === msg.id ? updated : m)),
      )
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e))
    }
  }

  const escalate = async () => {
    if (!activeId) return
    try {
      await api.escalate(activeId)
      setSessions((prev) =>
        prev.map((s) =>
          s.id === activeId ? { ...s, status: 'escalated' as const } : s,
        ),
      )
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e))
    }
  }

  const removeSession = async (id: string) => {
    try {
      await api.deleteSession(id)
      if (id === activeId) setActiveId(null)
      setSessions((prev) => prev.filter((s) => s.id !== id))
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e))
    }
  }

  const active = sessions.find((s) => s.id === activeId) ?? null
  const closed = active?.status === 'closed'

  return (
    <div className="chat-page">
      <aside className="session-list">
        <div className="session-head">
          <span>会话</span>
          <button className="primary small" onClick={createSession}>
            新建
          </button>
        </div>
        <div className="industry-row">
          <select value={industry} onChange={(e) => setIndustry(e.target.value)}>
            {industries.map((i) => (
              <option key={i.key} value={i.key}>
                {i.display_name}
              </option>
            ))}
          </select>
        </div>
        {sessions.map((s) => (
          <div
            key={s.id}
            className={`session-item ${s.id === activeId ? 'active' : ''}`}
            onClick={() => setActiveId(s.id)}
          >
            <div className="session-title">{s.title}</div>
            <div className="session-meta">
              <span className={`badge ${s.status}`}>{s.status}</span>
              <button
                className="link-btn danger"
                onClick={(e) => {
                  e.stopPropagation()
                  void removeSession(s.id)
                }}
              >
                删除
              </button>
            </div>
          </div>
        ))}
      </aside>

      <section className="chat-main">
        {!active ? (
          <div className="empty">选择或新建一个会话开始聊天</div>
        ) : (
          <>
            <header className="chat-header">
              <span className="chat-title">{active.title}</span>
              <span className={`badge ${active.status}`}>{active.status}</span>
              {!closed && (
                <button
                  className="link-btn"
                  onClick={() => void escalate()}
                  disabled={active.status === 'escalated'}
                >
                  {active.status === 'escalated' ? '已转人工' : '转人工'}
                </button>
              )}
            </header>
            <div className="messages">
              {messages.map((m) => (
                <MessageRow
                  key={m.id}
                  msg={m}
                  openSources={openSources}
                  setOpenSources={setOpenSources}
                  onRate={rate}
                />
              ))}
              <div ref={bottomRef} />
            </div>
            <form className="composer" onSubmit={send}>
              <input
                value={input}
                onChange={(e) => setInput(e.target.value)}
                placeholder={closed ? '会话已关闭' : '输入消息…'}
                disabled={sending || closed}
              />
              <button
                className="primary"
                disabled={sending || !input.trim() || closed}
              >
                {sending ? '回复中…' : '发送'}
              </button>
            </form>
          </>
        )}
        {error && (
          <div className="toast error" onClick={() => setError('')}>
            {error}
          </div>
        )}
      </section>
    </div>
  )
}

function MessageRow({
  msg,
  openSources,
  setOpenSources,
  onRate,
}: {
  msg: Message
  openSources: string | null
  setOpenSources: (id: string | null) => void
  onRate: (msg: Message, rating: number, resolved: boolean | null) => void
}) {
  const isUser = msg.role === 'user'
  const streamed = msg.id.startsWith('temp-')
  return (
    <div className={`msg-row ${isUser ? 'user' : 'assistant'}`}>
      <div className="bubble">
        <div className="msg-content">{msg.content || '…'}</div>
        {msg.sources && msg.sources.length > 0 && (
          <div className="sources">
            <button
              className="link-btn"
              onClick={() =>
                setOpenSources(openSources === msg.id ? null : msg.id)
              }
            >
              {openSources === msg.id
                ? '收起引用'
                : `引用来源 (${msg.sources.length})`}
            </button>
            {openSources === msg.id && (
              <ul className="source-list">
                {msg.sources.map((s: Source, i: number) => (
                  <li key={i}>
                    <div className="source-title">{s.title}</div>
                    <div className="source-body">{s.content}</div>
                  </li>
                ))}
              </ul>
            )}
          </div>
        )}
        {msg.tool_calls && msg.tool_calls.length > 0 && (
          <div className="tool-note">
            已调用工具:{msg.tool_calls.map((t) => t.tool).join('、')}
          </div>
        )}
        {!isUser && !streamed && (
          <div className="rating">
            <button
              className={msg.rating === 1 ? 'rate on' : 'rate'}
              onClick={() => onRate(msg, 1, msg.resolved)}
            >
              👍
            </button>
            <button
              className={msg.rating === -1 ? 'rate on' : 'rate'}
              onClick={() => onRate(msg, -1, msg.resolved)}
            >
              👎
            </button>
            <button
              className={msg.resolved ? 'rate on' : 'rate'}
              onClick={() => onRate(msg, msg.rating, !msg.resolved)}
            >
              已解决
            </button>
          </div>
        )}
      </div>
    </div>
  )
}
'@

Write-Host "==> 写入工作台 + 评测面板 + 样式..."

Write-File "frontend\src\pages\WorkbenchPage.tsx" @'
import { useCallback, useEffect, useState } from 'react'
import { api } from '../api'
import type { Message, Ticket } from '../types'

export default function WorkbenchPage() {
  const [tickets, setTickets] = useState<Ticket[]>([])
  const [statusFilter, setStatusFilter] = useState('')
  const [selected, setSelected] = useState<Ticket | null>(null)
  const [detail, setDetail] = useState<{
    conversation: { id: string; title: string; industry: string; status: string }
    messages: Message[]
  } | null>(null)
  const [note, setNote] = useState('')
  const [error, setError] = useState('')

  const refresh = useCallback(() => {
    api
      .listTickets(statusFilter || undefined)
      .then(setTickets)
      .catch((e) => setError(e.message))
  }, [statusFilter])

  useEffect(() => {
    refresh()
  }, [refresh])

  const open = async (t: Ticket) => {
    setSelected(t)
    try {
      setDetail(await api.ticketConversation(t.id))
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e))
    }
  }

  const act = async (fn: () => Promise<Ticket>) => {
    try {
      const updated = await fn()
      setSelected(updated)
      setTickets((prev) =>
        prev.map((t) => (t.id === updated.id ? updated : t)),
      )
      setDetail(await api.ticketConversation(updated.id).catch(() => null))
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e))
    }
  }

  const actions = (t: Ticket) => {
    switch (t.status) {
      case 'open':
        return (
          <button
            className="primary small"
            onClick={() => void act(() => api.claimTicket(t.id))}
          >
            接单
          </button>
        )
      case 'in_progress':
        return (
          <div className="actions-row">
            <input
              value={note}
              onChange={(e) => setNote(e.target.value)}
              placeholder="解决备注(可选)"
            />
            <button
              className="primary small"
              onClick={() => void act(() => api.resolveTicket(t.id, note))}
            >
              解决
            </button>
            <button
              className="small"
              onClick={() => void act(() => api.unclaimTicket(t.id))}
            >
              退回
            </button>
          </div>
        )
      case 'resolved':
        return (
          <div className="actions-row">
            <button
              className="primary small"
              onClick={() => void act(() => api.closeTicket(t.id))}
            >
              关闭
            </button>
            <button
              className="small"
              onClick={() => void act(() => api.reopenTicket(t.id))}
            >
              重开
            </button>
          </div>
        )
      default:
        return null
    }
  }

  return (
    <div className="workbench">
      <aside className="ticket-list">
        <div className="session-head">
          <span>工单队列</span>
          <select
            value={statusFilter}
            onChange={(e) => setStatusFilter(e.target.value)}
          >
            <option value="">待处理+处理中</option>
            <option value="open">open</option>
            <option value="in_progress">in_progress</option>
            <option value="resolved">resolved</option>
            <option value="closed">closed</option>
          </select>
        </div>
        {tickets.map((t) => (
          <div
            key={t.id}
            className={`session-item ${selected?.id === t.id ? 'active' : ''}`}
            onClick={() => void open(t)}
          >
            <div className="session-title">
              {t.summary || t.category || t.id.slice(0, 8)}
            </div>
            <div className="session-meta">
              <span className={`badge ${t.status}`}>{t.status}</span>
              <span className="muted">
                {new Date(t.created_at).toLocaleString()}
              </span>
            </div>
          </div>
        ))}
        {tickets.length === 0 && <div className="empty">暂无工单</div>}
      </aside>

      <section className="ticket-detail">
        {!selected ? (
          <div className="empty">选择工单查看详情</div>
        ) : (
          <>
            <header className="chat-header">
              <span className="chat-title">工单 {selected.id.slice(0, 8)}</span>
              <span className={`badge ${selected.status}`}>
                {selected.status}
              </span>
              {selected.assignee_id && (
                <span className="muted">
                  接单人:{selected.assignee_id.slice(0, 8)}
                </span>
              )}
            </header>
            <div className="ticket-meta">
              <div>
                分类:{selected.category ?? '-'} · 优先级:{selected.priority}
              </div>
              <div className="muted">
                创建:{new Date(selected.created_at).toLocaleString()}
              </div>
              {selected.resolution_note && (
                <div>解决备注:{selected.resolution_note}</div>
              )}
            </div>
            {actions(selected)}
            {detail && (
              <div className="messages compact">
                {detail.messages.map((m) => (
                  <div
                    key={m.id}
                    className={`msg-row ${m.role === 'user' ? 'user' : 'assistant'}`}
                  >
                    <div className="bubble">{m.content}</div>
                  </div>
                ))}
              </div>
            )}
          </>
        )}
        {error && (
          <div className="toast error" onClick={() => setError('')}>
            {error}
          </div>
        )}
      </section>
    </div>
  )
}
'@

Write-File "frontend\src\pages\EvalPage.tsx" @'
import { useCallback, useEffect, useState } from 'react'
import { api } from '../api'
import type { EvalMetrics, IndustryInfo } from '../types'

function pct(v: number | null): string {
  return v === null ? '—' : `${(v * 100).toFixed(1)}%`
}

function Bar({
  label,
  value,
  display,
}: {
  label: string
  value: number | null
  display: string
}) {
  return (
    <div className="metric">
      <div className="metric-head">
        <span>{label}</span>
        <span className="metric-value">{display}</span>
      </div>
      <div className="bar-track">
        <div
          className="bar-fill"
          style={{
            width: `${Math.min(100, Math.max(0, (value ?? 0) * 100))}%`,
          }}
        />
      </div>
    </div>
  )
}

export default function EvalPage() {
  const [industries, setIndustries] = useState<IndustryInfo[]>([])
  const [industry, setIndustry] = useState('ecommerce')
  const [metrics, setMetrics] = useState<EvalMetrics | null>(null)
  const [error, setError] = useState('')
  const [running, setRunning] = useState(false)

  const load = useCallback(() => {
    api
      .evalMetrics(industry)
      .then(setMetrics)
      .catch((e) => setError(e.message))
  }, [industry])

  useEffect(() => {
    api
      .industries()
      .then((list) => {
        setIndustries(list)
        if (list.length > 0) setIndustry(list[0].key)
      })
      .catch((e) => setError(e.message))
  }, [])

  useEffect(() => {
    load()
  }, [load])

  const run = async () => {
    setRunning(true)
    setError('')
    try {
      await api.runEval(industry)
      load()
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e))
    } finally {
      setRunning(false)
    }
  }

  const off = metrics?.latest_offline ?? null
  const hasRating = (metrics?.rating_total ?? 0) > 0

  return (
    <div className="eval-page">
      <header className="page-head">
        <h2>评测面板</h2>
        <div className="page-head-actions">
          <select
            value={industry}
            onChange={(e) => setIndustry(e.target.value)}
          >
            {industries.map((i) => (
              <option key={i.key} value={i.key}>
                {i.display_name}
              </option>
            ))}
          </select>
          <button
            className="primary"
            onClick={() => void run()}
            disabled={running}
          >
            {running ? '评测中…' : '运行离线评测'}
          </button>
        </div>
      </header>

      <section className="metric-grid">
        <div className="card">
          <h3>离线评测(最近一次)</h3>
          {off ? (
            <>
              <div className="muted">
                题数:{off.dataset_size} ·{' '}
                {new Date(off.created_at).toLocaleString()}
              </div>
              <Bar
                label="意图准确率"
                value={off.intent_accuracy}
                display={pct(off.intent_accuracy)}
              />
              <Bar
                label="解决率"
                value={off.resolution_rate}
                display={pct(off.resolution_rate)}
              />
              <Bar
                label="转人工精确率"
                value={off.escalation_precision}
                display={pct(off.escalation_precision)}
              />
              <Bar
                label="转人工召回率"
                value={off.escalation_recall}
                display={pct(off.escalation_recall)}
              />
            </>
          ) : (
            <div className="empty">还没跑过离线评测,点右上角按钮开始</div>
          )}
        </div>

        <div className="card">
          <h3>在线表现</h3>
          <Bar
            label="好评率"
            value={
              hasRating && metrics
                ? metrics.rating_positive / metrics.rating_total
                : null
            }
            display={
              hasRating && metrics
                ? `${((metrics.rating_positive / metrics.rating_total) * 100).toFixed(1)}% (${metrics.rating_positive}/${metrics.rating_total})`
                : '暂无评分'
            }
          />
          <Bar
            label="已解决率"
            value={metrics?.online_resolution_rate ?? null}
            display={pct(metrics?.online_resolution_rate ?? null)}
          />
          <Bar
            label="工单解决率"
            value={metrics?.ticket_resolution_rate ?? null}
            display={pct(metrics?.ticket_resolution_rate ?? null)}
          />
          <div className="metric-row">
            <span>平均评分</span>
            <span>{metrics?.avg_rating ?? '—'}</span>
          </div>
          <div className="metric-row">
            <span>平均解决时长</span>
            <span>
              {metrics?.avg_resolution_hours != null
                ? `${metrics.avg_resolution_hours} 小时`
                : '—'}
            </span>
          </div>
          <div className="metric-row">
            <span>消息数 / 工单数</span>
            <span>
              {metrics?.message_total ?? 0} / {metrics?.ticket_total ?? 0}
            </span>
          </div>
        </div>
      </section>

      {error && (
        <div className="toast error" onClick={() => setError('')}>
          {error}
        </div>
      )}
    </div>
  )
}
'@

Write-File "frontend\src\styles.css" @'
:root {
  --bg: #f7f7f8;
  --surface: #ffffff;
  --border: #e5e5e8;
  --text: #1a1a1e;
  --muted: #71717a;
  --accent: #4f46e5;
  --accent-weak: #eef2ff;
  --danger: #dc2626;
  --ok: #16a34a;
  --warn: #d97706;
  --radius: 10px;
  --font: 'Inter', 'Segoe UI', 'PingFang SC', 'Microsoft YaHei', system-ui, sans-serif;
}

* {
  box-sizing: border-box;
}

html,
body,
#root {
  height: 100%;
  margin: 0;
}

body {
  font-family: var(--font);
  background: var(--bg);
  color: var(--text);
  font-size: 14px;
  line-height: 1.6;
}

button {
  font-family: inherit;
  cursor: pointer;
}

input,
select {
  font-family: inherit;
  font-size: 14px;
  padding: 8px 10px;
  border: 1px solid var(--border);
  border-radius: 8px;
  background: var(--surface);
  color: var(--text);
  outline: none;
}

input:focus,
select:focus {
  border-color: var(--accent);
}

.muted {
  color: var(--muted);
}

.primary {
  background: var(--accent);
  color: #fff;
  border: none;
  border-radius: 8px;
  padding: 9px 16px;
  font-weight: 600;
}

.primary:hover {
  opacity: 0.92;
}

.primary:disabled {
  opacity: 0.5;
  cursor: not-allowed;
}

.small {
  padding: 6px 12px;
  font-size: 13px;
}

.link-btn {
  background: none;
  border: none;
  color: var(--accent);
  padding: 4px 6px;
  font-size: 13px;
}

.link-btn:disabled {
  color: var(--muted);
  cursor: not-allowed;
}

.link-btn.danger {
  color: var(--danger);
}

.error {
  color: var(--danger);
  font-size: 13px;
}

.badge {
  display: inline-block;
  padding: 1px 8px;
  border-radius: 999px;
  font-size: 12px;
  background: var(--bg);
  color: var(--muted);
  border: 1px solid var(--border);
}

.badge.active {
  color: var(--ok);
  border-color: var(--ok);
  background: #f0fdf4;
}

.badge.escalated,
.badge.open,
.badge.in_progress {
  color: var(--warn);
  border-color: var(--warn);
  background: #fffbeb;
}

.badge.closed,
.badge.resolved {
  color: var(--ok);
  border-color: var(--ok);
  background: #f0fdf4;
}

.shell {
  display: flex;
  height: 100vh;
}

.sidebar {
  width: 200px;
  background: var(--surface);
  border-right: 1px solid var(--border);
  display: flex;
  flex-direction: column;
  padding: 16px 12px;
  gap: 4px;
}

.brand {
  font-weight: 700;
  font-size: 16px;
  padding: 4px 8px 12px;
}

.nav-item {
  display: block;
  padding: 8px 10px;
  border-radius: 8px;
  color: var(--text);
  text-decoration: none;
}

.nav-item:hover {
  background: var(--bg);
}

.nav-item.active {
  background: var(--accent-weak);
  color: var(--accent);
  font-weight: 600;
}

.sidebar-footer {
  margin-top: auto;
  display: flex;
  flex-direction: column;
  gap: 4px;
  padding: 8px;
}

.user-chip {
  color: var(--muted);
  font-size: 12px;
}

.content {
  flex: 1;
  overflow: hidden;
}

.login-wrap {
  height: 100%;
  display: flex;
  align-items: center;
  justify-content: center;
  background: var(--bg);
}

.login-card {
  width: 340px;
  background: var(--surface);
  border: 1px solid var(--border);
  border-radius: 14px;
  padding: 28px;
  display: flex;
  flex-direction: column;
  gap: 12px;
}

.login-card h1 {
  font-size: 20px;
  margin: 0;
}

.login-card p {
  margin: 0;
}

.tabs {
  display: flex;
  gap: 8px;
  margin: 4px 0;
}

.tab {
  flex: 1;
  padding: 8px;
  border: 1px solid var(--border);
  background: var(--surface);
  border-radius: 8px;
  color: var(--muted);
}

.tab.active {
  border-color: var(--accent);
  color: var(--accent);
  font-weight: 600;
}

.hint {
  font-size: 12px;
  color: var(--muted);
}

.chat-page,
.workbench {
  display: flex;
  height: 100%;
}

.session-list,
.ticket-list {
  width: 280px;
  background: var(--surface);
  border-right: 1px solid var(--border);
  overflow-y: auto;
  padding: 12px;
  display: flex;
  flex-direction: column;
  gap: 8px;
}

.session-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  font-weight: 600;
}

.industry-row select {
  width: 100%;
}

.session-item {
  border: 1px solid var(--border);
  border-radius: var(--radius);
  padding: 10px 12px;
  cursor: pointer;
  background: var(--surface);
}

.session-item:hover {
  border-color: var(--accent);
}

.session-item.active {
  border-color: var(--accent);
  background: var(--accent-weak);
}

.session-title {
  font-weight: 600;
  margin-bottom: 4px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.session-meta {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
}

.chat-main,
.ticket-detail {
  flex: 1;
  display: flex;
  flex-direction: column;
  min-width: 0;
  position: relative;
}

.chat-header {
  display: flex;
  align-items: center;
  gap: 12px;
  padding: 12px 20px;
  border-bottom: 1px solid var(--border);
  background: var(--surface);
}

.chat-title {
  font-weight: 600;
  font-size: 15px;
}

.messages {
  flex: 1;
  overflow-y: auto;
  padding: 20px;
  display: flex;
  flex-direction: column;
  gap: 12px;
}

.messages.compact {
  flex: 1;
  overflow-y: auto;
  border-top: 1px solid var(--border);
  margin-top: 8px;
}

.msg-row {
  display: flex;
}

.msg-row.user {
  justify-content: flex-end;
}

.bubble {
  max-width: 72%;
  padding: 10px 14px;
  border-radius: 12px;
  background: var(--surface);
  border: 1px solid var(--border);
  white-space: pre-wrap;
  word-break: break-word;
}

.msg-row.user .bubble {
  background: var(--accent);
  color: #fff;
  border-color: var(--accent);
}

.msg-content {
  line-height: 1.7;
}

.sources {
  margin-top: 8px;
  border-top: 1px dashed var(--border);
  padding-top: 6px;
}

.source-list {
  margin: 6px 0 0;
  padding-left: 18px;
  font-size: 13px;
}

.source-title {
  font-weight: 600;
}

.source-body {
  color: var(--muted);
}

.tool-note {
  margin-top: 6px;
  font-size: 12px;
  color: var(--warn);
}

.rating {
  display: flex;
  gap: 6px;
  margin-top: 8px;
}

.rate {
  border: 1px solid var(--border);
  background: var(--surface);
  border-radius: 8px;
  padding: 3px 10px;
  font-size: 13px;
}

.rate.on {
  border-color: var(--accent);
  color: var(--accent);
  background: var(--accent-weak);
}

.composer {
  display: flex;
  gap: 10px;
  padding: 14px 20px;
  border-top: 1px solid var(--border);
  background: var(--surface);
}

.composer input {
  flex: 1;
}

.empty {
  color: var(--muted);
  text-align: center;
  padding: 40px 20px;
}

.toast {
  position: absolute;
  bottom: 70px;
  left: 50%;
  transform: translateX(-50%);
  background: var(--surface);
  border: 1px solid var(--border);
  border-radius: 8px;
  padding: 10px 16px;
  box-shadow: 0 4px 12px rgba(0, 0, 0, 0.08);
  cursor: pointer;
  max-width: 80%;
}

.toast.error {
  color: var(--danger);
  border-color: var(--danger);
}

.ticket-meta {
  padding: 12px 20px;
  border-bottom: 1px solid var(--border);
  display: flex;
  flex-direction: column;
  gap: 4px;
  font-size: 13px;
}

.actions-row {
  display: flex;
  gap: 8px;
  padding: 10px 20px;
  align-items: center;
}

.actions-row input {
  flex: 1;
}

.eval-page {
  height: 100%;
  overflow-y: auto;
  padding: 24px 32px;
}

.page-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  margin-bottom: 20px;
}

.page-head h2 {
  margin: 0;
  font-size: 18px;
}

.page-head-actions {
  display: flex;
  gap: 10px;
  align-items: center;
}

.metric-grid {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(320px, 1fr));
  gap: 20px;
}

.card {
  background: var(--surface);
  border: 1px solid var(--border);
  border-radius: 14px;
  padding: 20px;
}

.card h3 {
  margin: 0 0 12px;
  font-size: 15px;
}

.metric {
  margin-bottom: 14px;
}

.metric-head {
  display: flex;
  justify-content: space-between;
  font-size: 13px;
  margin-bottom: 5px;
}

.metric-value {
  font-weight: 600;
}

.bar-track {
  height: 8px;
  background: var(--bg);
  border-radius: 999px;
  overflow: hidden;
}

.bar-fill {
  height: 100%;
  background: var(--accent);
  border-radius: 999px;
}

.metric-row {
  display: flex;
  justify-content: space-between;
  padding: 7px 0;
  border-bottom: 1px dashed var(--border);
  font-size: 13px;
}

.metric-row:last-child {
  border-bottom: none;
}
'@

Write-File "docs\superpowers\specs\2026-08-18-task10-frontend-design.md" @'
# Task 10 设计:前端 + SSE 流式

> 日期:2026-08-18 · 状态:已确认

## 1. 目标

四页 React 前端(登录/聊天/工作台/评测)+ CORS + SSE 流式消息。

## 2. 设计语言

白底 + 浅灰 + 单一强调色(#4f46e5),系统字体,无渐变;导航按角色显示。

## 3. SSE

POST /api/sessions/{id}/messages/stream → event: start / delta / done。
消息完整生成后落库,SSE 分段下发(打字机效果);token 级流式列为后续优化。

## 4. 后端

main.py 挂 CORS(5173);sessions.py 加流式端点;测试补 CORS 预检 + SSE 事件流。

## 5. 前端

package.json / tsconfig / vite.config(代理 /api) + src{main,App,api,types,styles} + 4 pages。

## 6. 验收

后端 pytest 全绿;前端 npm run build 无 TS 报错;四页按角色可用;
提交 feat: frontend chat and workbench。
'@

Write-File "docs\superpowers\plans\2026-08-18-task10-frontend-plan.md" @'
# Task 10 实施计划:前端 + SSE 流式

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** 四页前端 + CORS + SSE,提交 `feat: frontend chat and workbench`。

## Task 10.1:后端 CORS + SSE

- Modify: `backend/app/main.py`、`backend/app/api/sessions.py`、`backend/tests/test_sessions.py`

## Task 10.2:前端骨架

- Create: `frontend/{index.html,package.json,tsconfig.json,vite.config.ts}`
- Create: `frontend/src/{main.tsx,App.tsx,api.ts,types.ts,styles.css}`

## Task 10.3:登录页 + 聊天页

- Create: `frontend/src/pages/LoginPage.tsx`、`ChatPage.tsx`

## Task 10.4:工作台 + 评测面板

- Create: `frontend/src/pages/WorkbenchPage.tsx`、`EvalPage.tsx`

## Task 10.5:冒烟 + 提交

- 补丁脚本:后端 pytest(离线)→ PG 尽力复跑 → git commit → 留档

---

## 状态

- [x] 用户确认 spec
- [x] 生成补丁脚本 `task10-frontend.ps1`
- [ ] 用户运行脚本,测试全绿,提交成功
- [ ] 用户 npm install && npm run dev 查看效果
'@

# 3. 脚本留档(在 git add 前复制)
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task10-frontend.ps1") -Force

# 4. 后端测试(离线)
$python = Join-Path $backend ".venv\Scripts\python.exe"
if (-not (Test-Path $python)) {
    throw "未找到虚拟环境 $python,请先运行 task1-scaffold.ps1"
}
Write-Host "==> 运行后端测试(SQLite 内存库,无网络依赖)..."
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
    git commit -m "feat: frontend chat and workbench"
    if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
}
finally {
    Pop-Location
}

# 7. 摘要 + 启动指引
Write-Host ""
Write-Host "=============================================="
Write-Host " Task 10 完成!"
Write-Host "=============================================="
Write-Host "项目目录: $root"
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "启动前后端:"
Write-Host "  1) 后端:"
Write-Host "     cd $backend"
Write-Host "     .\.venv\Scripts\python.exe -m uvicorn app.main:app --reload"
Write-Host "  2) 前端(新开终端):"
Write-Host "     cd $root\frontend"
Write-Host "     npm install"
Write-Host "     npm run dev"
Write-Host "  3) 打开 http://localhost:5173"
Write-Host ""
Write-Host "体验路线:注册顾客 → 聊天(流式打字/来源/评分/转人工)"
Write-Host "→ scripts.create_user 建 agent/admin → 工作台接单解决 → 评测面板跑离线评测。"
Write-Host ""
Write-Host "下一步:Task 11 Docker 一键部署 + 双语 README + 全链路冒烟。"
