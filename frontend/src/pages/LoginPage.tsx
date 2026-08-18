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