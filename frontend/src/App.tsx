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