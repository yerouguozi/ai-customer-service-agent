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