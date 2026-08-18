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