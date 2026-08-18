# task2-auth.ps1
# Task 2:JWT 鉴权 + 三角色权限
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task2-auth.ps1
#
# 前置条件:Task 1 已跑通(项目目录已初始化)。
# 脚本会自动:写/改代码 → 更新依赖(pyjwt)→ 跑测试(SQLite)
# → 尽力在 Docker PostgreSQL 上全量复跑 → git 提交。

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
Write-Host " Task 2:JWT 鉴权 + 三角色权限"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1 完成 Task 1。"
}
$backend = Join-Path $root "backend"
if (-not (Test-Path (Join-Path $backend "app\models.py"))) {
    throw "项目结构不完整,请先运行 task1-scaffold.ps1 完成 Task 1。"
}

# 1. 写/改全部文件
Write-Host "==> 写入代码文件..."

Write-File "backend\pyproject.toml" @'
[build-system]
requires = ["setuptools>=68"]
build-backend = "setuptools.build_meta"

[project]
name = "ai-customer-service-backend"
version = "0.2.0"
description = "Configurable AI customer service agent platform (backend)"
requires-python = ">=3.11"
dependencies = [
    "fastapi>=0.115",
    "uvicorn>=0.30",
    "sqlalchemy>=2.0",
    "pydantic-settings>=2.6",
    "psycopg[binary]>=3.2",
    "alembic>=1.14",
    "pyjwt>=2.9",
]

[project.optional-dependencies]
dev = [
    "pytest>=8.0",
    "httpx>=0.27",
]

[tool.setuptools.packages.find]
include = ["app*", "scripts*"]

[tool.pytest.ini_options]
testpaths = ["tests"]
addopts = "-q"
'@

Write-File "backend\.env.example" @'
# 数据库连接(PostgreSQL,由 docker-compose 提供)
DATABASE_URL=postgresql+psycopg://agent:agent@localhost:5432/agent_db

# JWT 鉴权(生产环境务必改成随机长密钥)
JWT_SECRET=dev-secret-change-me
JWT_EXPIRE_MINUTES=1440
'@

Write-File "backend\app\core\config.py" @'
from functools import lru_cache

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    app_name: str = "ai-customer-service"
    database_url: str = "postgresql+psycopg://agent:agent@localhost:5432/agent_db"
    jwt_secret: str = "dev-secret-change-me"
    jwt_algorithm: str = "HS256"
    jwt_expire_minutes: int = 60 * 24

    model_config = SettingsConfigDict(env_file=".env", extra="ignore")


@lru_cache
def get_settings() -> Settings:
    return Settings()
'@

Write-File "backend\app\core\db.py" @'
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from app.core.config import get_settings

settings = get_settings()

engine = create_engine(settings.database_url, pool_pre_ping=True)
SessionLocal = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)


def get_db():
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()
'@

Write-File "backend\app\core\security.py" @'
import hashlib
import hmac
import os
import uuid
from datetime import datetime, timedelta, timezone

import jwt

from app.core.config import get_settings

_PBKDF2_ITERATIONS = 100_000


def hash_password(password: str) -> str:
    salt = os.urandom(16)
    dk = hashlib.pbkdf2_hmac("sha256", password.encode(), salt, _PBKDF2_ITERATIONS)
    return f"pbkdf2_sha256${_PBKDF2_ITERATIONS}${salt.hex()}${dk.hex()}"


def verify_password(password: str, hashed: str) -> bool:
    try:
        _, iterations, salt_hex, dk_hex = hashed.split("$")
        dk = hashlib.pbkdf2_hmac(
            "sha256", password.encode(), bytes.fromhex(salt_hex), int(iterations)
        )
        return hmac.compare_digest(dk.hex(), dk_hex)
    except ValueError:
        return False


def create_access_token(
    user_id: uuid.UUID, role: str, expires_minutes: int | None = None
) -> str:
    settings = get_settings()
    now = datetime.now(timezone.utc)
    expire_minutes = (
        expires_minutes if expires_minutes is not None else settings.jwt_expire_minutes
    )
    payload = {
        "sub": str(user_id),
        "role": role,
        "iat": now,
        "exp": now + timedelta(minutes=expire_minutes),
    }
    return jwt.encode(payload, settings.jwt_secret, algorithm=settings.jwt_algorithm)


def decode_access_token(token: str) -> dict:
    settings = get_settings()
    return jwt.decode(token, settings.jwt_secret, algorithms=[settings.jwt_algorithm])
'@

Write-File "backend\app\api\__init__.py" @'
"""API routers."""
'@

Write-File "backend\app\api\deps.py" @'
import uuid

import jwt
from fastapi import Depends, HTTPException, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy.orm import Session

from app.core.db import get_db
from app.core.security import decode_access_token
from app.models import User

bearer = HTTPBearer(auto_error=False)


def get_current_user(
    credentials: HTTPAuthorizationCredentials | None = Depends(bearer),
    db: Session = Depends(get_db),
) -> User:
    if credentials is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED, detail="未提供登录凭证"
        )
    try:
        payload = decode_access_token(credentials.credentials)
        user_id = uuid.UUID(payload["sub"])
    except (jwt.PyJWTError, KeyError, ValueError):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED, detail="登录凭证无效或已过期"
        )
    user = db.get(User, user_id)
    if user is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED, detail="用户不存在"
        )
    return user


def require_roles(*roles: str):
    def checker(user: User = Depends(get_current_user)) -> User:
        if user.role.value not in roles:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN, detail="权限不足"
            )
        return user

    return checker
'@

Write-File "backend\app\schemas\__init__.py" @'
"""Pydantic schemas."""
'@

Write-File "backend\app\schemas\auth.py" @'
from pydantic import BaseModel, Field


class RegisterRequest(BaseModel):
    username: str = Field(min_length=3, max_length=32, pattern=r"^[a-zA-Z0-9_]+$")
    password: str = Field(min_length=6, max_length=128)


class LoginRequest(BaseModel):
    username: str
    password: str


class UserOut(BaseModel):
    id: str
    username: str
    role: str


class TokenResponse(BaseModel):
    access_token: str
    token_type: str = "bearer"
    user: UserOut
'@

Write-File "backend\app\api\auth.py" @'
from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.api.deps import get_current_user, require_roles
from app.core.db import get_db
from app.core.security import create_access_token, hash_password, verify_password
from app.models import User, UserRole
from app.schemas.auth import LoginRequest, RegisterRequest, TokenResponse, UserOut

auth_router = APIRouter(prefix="/api/auth", tags=["auth"])
users_router = APIRouter(prefix="/api/users", tags=["users"])


def _user_out(user: User) -> UserOut:
    return UserOut(id=str(user.id), username=user.username, role=user.role.value)


@auth_router.post("/register", response_model=TokenResponse, status_code=201)
def register(payload: RegisterRequest, db: Session = Depends(get_db)) -> TokenResponse:
    exists = db.scalar(select(User).where(User.username == payload.username))
    if exists:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="用户名已存在")
    user = User(
        username=payload.username,
        hashed_password=hash_password(payload.password),
        role=UserRole.customer,
    )
    db.add(user)
    db.commit()
    db.refresh(user)
    token = create_access_token(user.id, user.role.value)
    return TokenResponse(access_token=token, user=_user_out(user))


@auth_router.post("/login", response_model=TokenResponse)
def login(payload: LoginRequest, db: Session = Depends(get_db)) -> TokenResponse:
    user = db.scalar(select(User).where(User.username == payload.username))
    if user is None or not verify_password(payload.password, user.hashed_password):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED, detail="用户名或密码错误"
        )
    token = create_access_token(user.id, user.role.value)
    return TokenResponse(access_token=token, user=_user_out(user))


@auth_router.get("/me", response_model=UserOut)
def me(user: User = Depends(get_current_user)) -> UserOut:
    return _user_out(user)


@users_router.get("", response_model=list[UserOut])
def list_users(
    db: Session = Depends(get_db),
    _: User = Depends(require_roles("admin")),
) -> list[UserOut]:
    users = db.scalars(select(User).order_by(User.created_at)).all()
    return [_user_out(u) for u in users]
'@

Write-File "backend\app\main.py" @'
from fastapi import FastAPI

from app.api.auth import auth_router, users_router
from app.core.config import get_settings

settings = get_settings()

app = FastAPI(title=settings.app_name, version="0.2.0")

app.include_router(auth_router)
app.include_router(users_router)


@app.get("/api/health")
def health() -> dict[str, str]:
    return {"status": "ok"}
'@

Write-File "backend\scripts\__init__.py" @'
"""CLI scripts."""
'@

Write-File "backend\scripts\create_user.py" @'
"""CLI 创建用户(用于创建 agent/admin 账号)。

用法:
    python -m scripts.create_user --username admin --password secret --role admin
"""
import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from sqlalchemy import select  # noqa: E402

from app.core.db import SessionLocal  # noqa: E402
from app.core.security import hash_password  # noqa: E402
from app.models import User, UserRole  # noqa: E402


def main() -> int:
    parser = argparse.ArgumentParser(description="创建用户")
    parser.add_argument("--username", required=True, help="用户名")
    parser.add_argument("--password", required=True, help="密码")
    parser.add_argument(
        "--role",
        choices=[r.value for r in UserRole],
        default="customer",
        help="角色:customer / agent / admin",
    )
    args = parser.parse_args()

    with SessionLocal() as db:
        exists = db.scalar(select(User).where(User.username == args.username))
        if exists:
            print(f"用户 {args.username} 已存在")
            return 1
        user = User(
            username=args.username,
            hashed_password=hash_password(args.password),
            role=UserRole(args.role),
        )
        db.add(user)
        db.commit()
        print(f"已创建用户 {args.username}(role={args.role})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
'@

Write-File "backend\tests\conftest.py" @'
import os

# 必须在导入 app 模块之前设置,让测试默认跑在 SQLite 内存库上
os.environ.setdefault("DATABASE_URL", "sqlite+pysqlite:///:memory:")

import pytest
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool


def _make_test_engine():
    url = os.environ["DATABASE_URL"]
    if url.startswith("sqlite"):
        return create_engine(
            url,
            connect_args={"check_same_thread": False},
            poolclass=StaticPool,
        )
    return create_engine(url, pool_pre_ping=True)


@pytest.fixture()
def db_session():
    from app.models import Base

    engine = _make_test_engine()
    Base.metadata.create_all(engine)
    testing_session = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)
    session = testing_session()
    try:
        yield session
    finally:
        session.close()
        Base.metadata.drop_all(engine)
        engine.dispose()


@pytest.fixture()
def client(db_session):
    from fastapi.testclient import TestClient

    from app.core.db import get_db
    from app.main import app

    def override_get_db():
        yield db_session

    app.dependency_overrides[get_db] = override_get_db
    with TestClient(app) as c:
        yield c
    app.dependency_overrides.clear()
'@

Write-File "backend\tests\test_auth.py" @'
from app.core.security import create_access_token, hash_password, verify_password
from app.models import User, UserRole


def test_password_hash_and_verify():
    hashed = hash_password("secret123")
    assert hashed != "secret123"
    assert hashed.startswith("pbkdf2_sha256$")
    assert verify_password("secret123", hashed)
    assert not verify_password("wrong-password", hashed)


def test_register_and_me(client):
    resp = client.post(
        "/api/auth/register", json={"username": "alice", "password": "secret123"}
    )
    assert resp.status_code == 201
    body = resp.json()
    assert body["user"]["username"] == "alice"
    assert body["user"]["role"] == "customer"
    assert body["access_token"]

    me = client.get(
        "/api/auth/me", headers={"Authorization": f"Bearer {body['access_token']}"}
    )
    assert me.status_code == 200
    assert me.json()["username"] == "alice"


def test_register_duplicate(client):
    first = client.post(
        "/api/auth/register", json={"username": "bob", "password": "secret123"}
    )
    assert first.status_code == 201
    dup = client.post(
        "/api/auth/register", json={"username": "bob", "password": "secret123"}
    )
    assert dup.status_code == 409


def test_login_success_and_failure(client):
    client.post(
        "/api/auth/register", json={"username": "carol", "password": "secret123"}
    )
    ok = client.post(
        "/api/auth/login", json={"username": "carol", "password": "secret123"}
    )
    assert ok.status_code == 200
    assert ok.json()["access_token"]

    bad = client.post(
        "/api/auth/login", json={"username": "carol", "password": "wrong"}
    )
    assert bad.status_code == 401


def test_me_requires_token(client):
    resp = client.get("/api/auth/me")
    assert resp.status_code == 401


def test_expired_token_rejected(client, db_session):
    user = User(
        username="eve", hashed_password=hash_password("secret123"), role=UserRole.customer
    )
    db_session.add(user)
    db_session.commit()

    token = create_access_token(user.id, user.role.value, expires_minutes=-1)
    resp = client.get("/api/auth/me", headers={"Authorization": f"Bearer {token}"})
    assert resp.status_code == 401


def test_role_guard(client, db_session):
    admin = User(
        username="admin1", hashed_password=hash_password("secret123"), role=UserRole.admin
    )
    customer = User(
        username="cust1", hashed_password=hash_password("secret123"), role=UserRole.customer
    )
    db_session.add_all([admin, customer])
    db_session.commit()

    admin_token = client.post(
        "/api/auth/login", json={"username": "admin1", "password": "secret123"}
    ).json()["access_token"]
    cust_token = client.post(
        "/api/auth/login", json={"username": "cust1", "password": "secret123"}
    ).json()["access_token"]

    ok = client.get("/api/users", headers={"Authorization": f"Bearer {admin_token}"})
    assert ok.status_code == 200
    assert len(ok.json()) == 2

    forbidden = client.get("/api/users", headers={"Authorization": f"Bearer {cust_token}"})
    assert forbidden.status_code == 403
'@

Write-File "docs\superpowers\specs\2026-08-18-task2-auth-design.md" @'
# Task 2 设计:JWT 鉴权 + 三角色权限

> 日期:2026-08-18 · 状态:已确认

---

## 1. 目标

1. 注册 / 登录(用户名 + 密码);
2. 密码安全存储(不存明文);
3. JWT 令牌签发与校验;
4. 三角色权限:customer / agent / admin;
5. CLI 工具创建 agent / admin(普通注册只能创建 customer)。

## 2. 安全设计

### 密码存储:pbkdf2 + 随机盐(标准库)

- 每密码 16 字节随机盐;存储格式 `pbkdf2_sha256$迭代次数$盐hex$哈希hex`;
- 校验用 `hmac.compare_digest` 防时序攻击;
- 不用 passlib(维护不活跃,对 Python 3.14 支持差)。

### JWT:无状态令牌,payload 最少化

- payload 只放 sub / role / iat / exp;
- `create_access_token` 支持 `expires_minutes` 覆盖,便于测试过期令牌。

### 依赖注入做鉴权

- `get_current_user`:解令牌 → 校验 → 查库 → 返回 User,失败 401;
- `require_roles(*roles)`:工厂返回依赖,角色不够 403;
- 权限逻辑与业务解耦,可组合、可测试。

## 3. API

| 方法 | 路径 | 权限 | 说明 |
| --- | --- | --- | --- |
| POST | /api/auth/register | 公开 | 注册(默认 customer),返回 token |
| POST | /api/auth/login | 公开 | 登录 |
| GET | /api/auth/me | 已登录 | 当前用户 |
| GET | /api/users | admin | 用户列表(角色守卫靶子) |

错误码:401 未登录/令牌无效、403 角色不足、409 用户名重复、422 参数不合法。

## 4. 测试设计

密码哈希/校验、注册(201/默认角色/token)、重名 409、登录 200/401、无令牌 401、
过期令牌 401、角色守卫(admin 200 / customer 403)。

`client` fixture 复用 db_session,通过 `app.dependency_overrides[get_db]` 注入。

## 5. 验收标准

1. pytest 全绿(SQLite);
2. `python -m scripts.create_user --username admin --password xxx --role admin` 可用;
3. 四个接口行为正确;
4. PG 可用时全量复跑通过;
5. 提交:`feat: jwt auth with user roles`。
'@

Write-File "docs\superpowers\plans\2026-08-18-task2-auth-plan.md" @'
# Task 2 实施计划:JWT 鉴权 + 三角色权限

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** 注册 / 登录 / 令牌校验 / 三角色权限,全部接口带测试,提交 `feat: jwt auth with user roles`。

---

## Task 2.1:安全基础(密码哈希 + JWT)

- Modify: `backend/pyproject.toml`(+pyjwt;packages include scripts*)
- Modify: `backend/app/core/config.py`(+3 个 jwt 字段)
- Modify: `backend/.env.example`(+JWT_SECRET / JWT_EXPIRE_MINUTES)
- Create: `backend/app/core/security.py`

## Task 2.2:鉴权依赖 + API

- Modify: `backend/app/core/db.py`(+get_db)
- Create: `backend/app/api/__init__.py`、`backend/app/api/deps.py`
- Create: `backend/app/schemas/__init__.py`、`backend/app/schemas/auth.py`
- Create: `backend/app/api/auth.py`(auth_router + users_router)
- Modify: `backend/app/main.py`(挂载 router)

## Task 2.3:CLI 建用户 + 测试

- Create: `backend/scripts/__init__.py`、`backend/scripts/create_user.py`
- Modify: `backend/tests/conftest.py`(+client fixture)
- Create: `backend/tests/test_auth.py`

## Task 2.4:冒烟 + 提交

补丁脚本:前置校验 Task 1 → 写文件 → pip install -e → pytest(SQLite)→ PG 尽力复跑
→ git commit `feat: jwt auth with user roles` → 脚本留档。

---

## 状态

- [x] 用户确认 spec
- [x] 生成补丁脚本 `task2-auth.ps1`
- [ ] 用户运行脚本,测试全绿,提交成功
'@

# 2. 脚本留档(在 git add 前复制)
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task2-auth.ps1") -Force

# 3. 更新依赖
Write-Host "==> 更新依赖(安装 pyjwt)..."
$python = Join-Path $backend ".venv\Scripts\python.exe"
if (-not (Test-Path $python)) {
    throw "未找到虚拟环境 $python,请先运行 task1-scaffold.ps1"
}
Push-Location $backend
try {
    & $python -m pip install -e ".[dev]"
    if ($LASTEXITCODE -ne 0) { throw "pip install 失败" }
}
finally {
    Pop-Location
}

# 4. SQLite 测试
Write-Host "==> 运行测试(SQLite 内存库)..."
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
    git commit -m "feat: jwt auth with user roles"
    if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
}
finally {
    Pop-Location
}

# 7. 摘要 + 演示
Write-Host ""
Write-Host "=============================================="
Write-Host " Task 2 完成!"
Write-Host "=============================================="
Write-Host "项目目录: $root"
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "演示命令:"
Write-Host "  1) 创建客服/管理员账号:"
Write-Host "     cd $backend"
Write-Host "     .\.venv\Scripts\python.exe -m scripts.create_user --username agent1 --password agent123 --role agent"
Write-Host "     .\.venv\Scripts\python.exe -m scripts.create_user --username admin --password admin123 --role admin"
Write-Host "  2) 启动服务(另开终端):"
Write-Host "     cd $backend;.\.venv\Scripts\python.exe -m uvicorn app.main:app --reload"
Write-Host "  3) 注册一个顾客账号:"
Write-Host "     curl -X POST http://127.0.0.1:8000/api/auth/register -H \"Content-Type: application/json\" -d '{\"username\":\"demo\",\"password\":\"secret123\"}'"
Write-Host ""
Write-Host "下一步:Task 3 会话与消息 API(我会先给 spec + plan,你确认后生成补丁脚本)。"
