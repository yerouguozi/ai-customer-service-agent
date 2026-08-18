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