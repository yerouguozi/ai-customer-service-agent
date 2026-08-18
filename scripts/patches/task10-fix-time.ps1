# task10-fix-time.ps1
# 前端:对话气泡显示时间(MM-DD HH:mm,本地时区)
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task10-fix-time.ps1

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
Write-Host " 对话气泡加时间"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root "frontend\src\pages\ChatPage.tsx"))) {
    throw "未找到 ChatPage.tsx,请先运行 task10-frontend.ps1。"
}

# 1. 写前端文件
Write-Host "==> 写入 ChatPage + 样式..."

Write-File "frontend\src\pages\ChatPage.tsx" @'
import { type FormEvent, useCallback, useEffect, useRef, useState } from 'react'
import { api, streamMessage } from '../api'
import type { Conversation, Message, Source } from '../types'

const INDUSTRY_LABEL = '电商客服'

function intentLabel(intent: string | null): string | null {
  switch (intent) {
    case 'greet':
      return '寒暄'
    case 'rag_qa':
      return '知识问答'
    case 'tool_query':
      return '工具查询'
    case 'escalate':
      return '转人工'
    case 'fallback':
      return '未识别'
    default:
      return null
  }
}

function formatTime(iso: string): string {
  const d = new Date(iso)
  if (Number.isNaN(d.getTime())) return ''
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`
}

export default function ChatPage() {
  const [sessions, setSessions] = useState<Conversation[]>([])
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
    refreshSessions()
  }, [refreshSessions])

  useEffect(() => {
    if (!activeId) {
      setMessages([])
      return
    }
    setMessages([]) // 立即清空旧会话消息,避免闪烁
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
      const conv = await api.createSession('ecommerce')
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
          <span className="badge">电商客服</span>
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
              <span className="badge">{INDUSTRY_LABEL}</span>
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
  const label = intentLabel(msg.intent)
  const time = formatTime(msg.created_at)
  return (
    <div className={`msg-row ${isUser ? 'user' : 'assistant'}`}>
      <div className="bubble">
        {!isUser && label && <span className="badge">{label}</span>}
        <div className="msg-content">{msg.content || '…'}</div>
        {time && <div className="msg-time">{time}</div>}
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

.msg-time {
  font-size: 11px;
  color: var(--muted);
  margin-top: 4px;
}

.msg-row.user .msg-time {
  color: rgba(255, 255, 255, 0.75);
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

# 2. 脚本留档
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task10-fix-time.ps1") -Force

# 3. git 提交(纯前端改动,不需要后端测试)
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
        git commit -m "feat: show message timestamps in chat"
        if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
    }
}
finally {
    Pop-Location
}

# 4. 摘要
Write-Host ""
Write-Host "=============================================="
Write-Host " 完成!"
Write-Host "=============================================="
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "刷新前端页面即可看到每条消息下方的时间(MM-DD HH:mm,本地时区)。"
