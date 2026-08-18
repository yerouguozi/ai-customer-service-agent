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