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