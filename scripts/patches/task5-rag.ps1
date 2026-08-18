# task5-rag.ps1
# Task 5:RAG 管线(标题分块 → 向量化 → 检索 → 重排)
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task5-rag.ps1
#
# 前置条件:Task 1-4 已提交。
# 脚本会自动:写 RAG 代码 → 更新依赖(httpx)→ 跑测试(离线)
# → 尽力 PG 复跑 → git 提交。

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
Write-Host " Task 5:RAG 管线"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1。"
}
$backend = Join-Path $root "backend"
if (-not (Test-Path (Join-Path $backend "industry_configs\hr\config.py"))) {
    throw "未检测到 Task 4 代码,请先运行 task4-industry.ps1。"
}
$log = git -C $root log --oneline
if (-not ($log -match "pluggable industry")) {
    throw "未检测到 Task 4 提交,请先运行 task4-industry.ps1。"
}

# 1. 写全部文件
Write-Host "==> 写入 RAG 代码..."

Write-File "backend\pyproject.toml" @'
[build-system]
requires = ["setuptools>=68"]
build-backend = "setuptools.build_meta"

[project]
name = "ai-customer-service-backend"
version = "0.5.0"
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
    "httpx>=0.27",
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

# RAG 检索(缺 Key 时自动降级为本地确定性向量,功能不受影响)
RETRIEVER=memory
SILICONFLOW_API_KEY=
SILICONFLOW_BASE_URL=https://api.siliconflow.cn/v1
SILICONFLOW_EMBEDDING_MODEL=BAAI/bge-m3
SILICONFLOW_RERANK_MODEL=BAAI/bge-reranker-v2-m3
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
    retriever: str = "memory"
    siliconflow_api_key: str = ""
    siliconflow_base_url: str = "https://api.siliconflow.cn/v1"
    siliconflow_embedding_model: str = "BAAI/bge-m3"
    siliconflow_rerank_model: str = "BAAI/bge-reranker-v2-m3"

    model_config = SettingsConfigDict(env_file=".env", extra="ignore")


@lru_cache
def get_settings() -> Settings:
    return Settings()
'@

Write-File "backend\app\rag\__init__.py" @'
"""RAG:分块 / 向量化 / 检索 / 重排。"""
'@

Write-File "backend\app\rag\chunking.py" @'
import re
from dataclasses import dataclass

HEADING_RE = re.compile(r"^(#{1,6})\s+(.+)$")


@dataclass
class Chunk:
    title: str
    content: str
    source: str


def chunk_by_headings(text: str, source: str) -> list[Chunk]:
    """把 Markdown 文档切成 '标题 + 内容' 的检索单元。

    - `# 文档标题` 作为总标题;
    - 每个 `## 小节` 生成一个 chunk,标题为 `文档标题 - 小节标题`;
    - 没有小节标题的内容归入文档标题下;
    - `>` 开头的行为元信息(更新日期/适用范围),不进入 chunk。
    """
    doc_title = ""
    sections: list[tuple[str, list[str]]] = []
    current_heading = ""
    current_lines: list[str] = []

    for line in text.splitlines():
        if line.startswith(">"):
            continue
        m = HEADING_RE.match(line)
        if m:
            level = len(m.group(1))
            heading = m.group(2).strip()
            if level == 1:
                doc_title = heading
                current_heading = ""
            else:
                if current_heading or current_lines:
                    sections.append((current_heading, current_lines))
                current_heading = heading
                current_lines = []
        else:
            if not doc_title and not current_heading and not current_lines:
                continue
            current_lines.append(line)

    if current_heading or current_lines:
        sections.append((current_heading, current_lines))

    chunks: list[Chunk] = []
    if not doc_title and not sections:
        return chunks

    base_title = doc_title or source
    for heading, lines in sections:
        body = "\n".join(lines).strip()
        if not body:
            continue
        title = f"{base_title} - {heading}" if heading else base_title
        chunks.append(Chunk(title=title, content=body, source=source))
    return chunks
'@

Write-File "backend\app\rag\embedder.py" @'
from __future__ import annotations

from typing import Protocol

import httpx

from app.core.config import get_settings


class Embedder(Protocol):
    def embed_texts(self, texts: list[str]) -> list[list[float]]: ...


class SiliconFlowEmbedder:
    """OpenAI 兼容 Embedding 接口(默认硅基流动 bge-m3)。"""

    def __init__(
        self,
        api_key: str | None = None,
        base_url: str | None = None,
        model: str | None = None,
    ):
        settings = get_settings()
        self.api_key = api_key if api_key is not None else settings.siliconflow_api_key
        self.base_url = base_url if base_url is not None else settings.siliconflow_base_url
        self.model = model if model is not None else settings.siliconflow_embedding_model

    def embed_texts(self, texts: list[str]) -> list[list[float]]:
        if not self.api_key:
            raise RuntimeError("SILICONFLOW_API_KEY 未配置,无法调用真实向量服务")
        resp = httpx.post(
            f"{self.base_url}/embeddings",
            headers={"Authorization": f"Bearer {self.api_key}"},
            json={"model": self.model, "input": texts},
            timeout=30,
        )
        resp.raise_for_status()
        data = resp.json()
        return [item["embedding"] for item in data["data"]]


class DeterministicEmbedder:
    """离线/降级用:字符袋哈希 + 归一化,同文本永远同向量。

    用 '字符 → 向量桶' 的累加,同一字出现越多权重越大,
    保证关键词重叠的文本余弦相似度更高(检索测试可复现)。
    """

    DIM = 256

    def embed_texts(self, texts: list[str]) -> list[list[float]]:
        vectors: list[list[float]] = []
        for text in texts:
            vec = [0.0] * self.DIM
            for ch in text:
                vec[ord(ch) % self.DIM] += 1.0
            norm = sum(v * v for v in vec) ** 0.5 or 1.0
            vectors.append([v / norm for v in vec])
        return vectors


def get_embedder() -> Embedder:
    """有 Key 用真实向量,无 Key 自动降级(保持可用、可测)。"""
    settings = get_settings()
    if settings.siliconflow_api_key:
        return SiliconFlowEmbedder()
    return DeterministicEmbedder()
'@

Write-File "backend\app\rag\retriever.py" @'
from __future__ import annotations

import math
from dataclasses import dataclass
from pathlib import Path
from typing import Protocol

from app.rag.chunking import chunk_by_headings
from app.rag.embedder import Embedder


@dataclass
class RetrievalResult:
    text: str
    title: str
    source: str
    score: float


class Retriever(Protocol):
    def add_documents(self, docs: list[dict], embedder: Embedder | None = None) -> None: ...

    def retrieve(self, query: str, top_k: int = 5) -> list[RetrievalResult]: ...


def _cosine(a: list[float], b: list[float]) -> float:
    dot = sum(x * y for x, y in zip(a, b))
    na = math.sqrt(sum(x * x for x in a)) or 1.0
    nb = math.sqrt(sum(x * x for x in b)) or 1.0
    return dot / (na * nb)


def load_knowledge_docs(knowledge_dir: str) -> list[dict]:
    """读取目录下所有 md 文档并做标题分块,返回检索器可接收的文档列表。"""
    docs: list[dict] = []
    for path in sorted(Path(knowledge_dir).glob("*.md")):
        text = path.read_text(encoding="utf-8")
        for chunk in chunk_by_headings(text, source=path.name):
            docs.append(
                {"text": chunk.content, "title": chunk.title, "source": chunk.source}
            )
    return docs


class MemoryRetriever:
    """进程内向量检索:embedding + 余弦相似度,适合中小知识库。"""

    def __init__(self, embedder: Embedder):
        self.embedder = embedder
        self._items: list[dict] = []

    def add_documents(
        self, docs: list[dict], embedder: Embedder | None = None
    ) -> None:
        emb = embedder or self.embedder
        if emb is None:
            raise ValueError("需要提供 embedder")
        texts = [d["text"] for d in docs]
        if not texts:
            return
        vectors = emb.embed_texts(texts)
        for doc, vec in zip(docs, vectors):
            self._items.append(
                {
                    "text": doc["text"],
                    "title": doc.get("title", ""),
                    "source": doc.get("source", ""),
                    "vector": vec,
                }
            )

    def retrieve(self, query: str, top_k: int = 5) -> list[RetrievalResult]:
        if not self._items:
            return []
        query_vec = self.embedder.embed_texts([query])[0]
        scored: list[tuple[float, dict]] = []
        for item in self._items:
            scored.append((_cosine(query_vec, item["vector"]), item))
        scored.sort(key=lambda pair: pair[0], reverse=True)
        return [
            RetrievalResult(
                text=item["text"],
                title=item["title"],
                source=item["source"],
                score=round(score, 4),
            )
            for score, item in scored[:top_k]
        ]
'@

Write-File "backend\app\rag\reranker.py" @'
from __future__ import annotations

from typing import Protocol

import httpx

from app.core.config import get_settings
from app.rag.retriever import RetrievalResult


class Reranker(Protocol):
    def rerank(
        self, query: str, results: list[RetrievalResult]
    ) -> list[RetrievalResult]: ...


class NoopReranker:
    """默认重排:原样返回(无 Key / 不需要重排时)。"""

    def rerank(
        self, query: str, results: list[RetrievalResult]
    ) -> list[RetrievalResult]:
        return results


class SiliconFlowReranker:
    """硅基流动重排 API;失败时原样返回候选(优雅降级)。"""

    def __init__(
        self,
        api_key: str | None = None,
        base_url: str | None = None,
        model: str | None = None,
    ):
        settings = get_settings()
        self.api_key = api_key if api_key is not None else settings.siliconflow_api_key
        self.base_url = base_url if base_url is not None else settings.siliconflow_base_url
        self.model = model if model is not None else settings.siliconflow_rerank_model

    def rerank(
        self, query: str, results: list[RetrievalResult]
    ) -> list[RetrievalResult]:
        if not self.api_key or not results:
            return results
        try:
            resp = httpx.post(
                f"{self.base_url}/rerank",
                headers={"Authorization": f"Bearer {self.api_key}"},
                json={
                    "model": self.model,
                    "query": query,
                    "documents": [r.text for r in results],
                    "top_n": len(results),
                },
                timeout=30,
            )
            resp.raise_for_status()
            data = resp.json()
        except Exception:
            return results

        index_to_score: dict[int, float] = {}
        for item in data.get("results", []):
            try:
                index_to_score[int(item["index"])] = float(item["relevance_score"])
            except (KeyError, TypeError, ValueError):
                continue

        ranked = sorted(
            enumerate(results),
            key=lambda pair: index_to_score.get(pair[0], 0.0),
            reverse=True,
        )
        return [results[i] for i, _ in ranked]


def get_reranker() -> Reranker:
    settings = get_settings()
    if settings.siliconflow_api_key:
        return SiliconFlowReranker()
    return NoopReranker()
'@

Write-File "backend\app\rag\pipeline.py" @'
from functools import lru_cache

from app.rag.embedder import Embedder, get_embedder
from app.rag.reranker import Reranker, get_reranker
from app.rag.retriever import (
    MemoryRetriever,
    RetrievalResult,
    load_knowledge_docs,
)
from app.services.industry.registry import get_industry


class RetrievalPipeline:
    """一个行业的检索管线:构建索引 + 检索 + 重排。"""

    def __init__(
        self,
        industry_key: str,
        embedder: Embedder | None = None,
        reranker: Reranker | None = None,
    ):
        self.cfg = get_industry(industry_key)
        self.embedder = embedder or get_embedder()
        self.reranker = reranker or get_reranker()
        self.retriever = MemoryRetriever(embedder=self.embedder)

    def build(self) -> None:
        docs = load_knowledge_docs(self.cfg.knowledge_dir)
        self.retriever.add_documents(docs)

    def search(self, query: str, top_k: int = 5) -> list[RetrievalResult]:
        results = self.retriever.retrieve(query, top_k)
        return self.reranker.rerank(query, results)


@lru_cache
def get_pipeline(industry_key: str) -> RetrievalPipeline:
    """每行业只构建一次索引(进程级缓存)。"""
    pipeline = RetrievalPipeline(industry_key)
    pipeline.build()
    return pipeline
'@

Write-File "backend\app\api\rag.py" @'
from fastapi import APIRouter, Depends, HTTPException, Query, status

from app.api.deps import get_current_user
from app.models import User
from app.rag.pipeline import get_pipeline

router = APIRouter(prefix="/api/rag", tags=["rag"])


@router.get("/search")
def search(
    industry: str = Query(..., description="行业标识,如 hr / ecommerce"),
    q: str = Query(..., min_length=1, max_length=200, description="查询内容"),
    top_k: int = Query(5, ge=1, le=10),
    _: User = Depends(get_current_user),
) -> list[dict]:
    try:
        pipeline = get_pipeline(industry)
    except KeyError:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND, detail=f"未知行业: {industry}"
        )
    results = pipeline.search(q, top_k)
    return [
        {"title": r.title, "content": r.text, "source": r.source, "score": r.score}
        for r in results
    ]
'@

Write-File "backend\app\main.py" @'
from fastapi import FastAPI

from app.api.auth import auth_router, users_router
from app.api.industries import router as industries_router
from app.api.rag import router as rag_router
from app.api.sessions import router as sessions_router
from app.core.config import get_settings

settings = get_settings()

app = FastAPI(title=settings.app_name, version="0.5.0")

app.include_router(auth_router)
app.include_router(users_router)
app.include_router(sessions_router)
app.include_router(industries_router)
app.include_router(rag_router)


@app.get("/api/health")
def health() -> dict[str, str]:
    return {"status": "ok"}
'@

Write-File "backend\tests\test_chunking.py" @'
from app.rag.chunking import chunk_by_headings


def test_chunk_by_headings_basic():
    text = """# 售后政策
> 更新日期:2026-08-18

## 七天无理由
7 天内可退。

## 质量问题
15 天内可换。
"""
    chunks = chunk_by_headings(text, source="售后.md")
    assert len(chunks) == 2
    assert chunks[0].title == "售后政策 - 七天无理由"
    assert "7 天内可退" in chunks[0].content
    assert chunks[1].title == "售后政策 - 质量问题"
    assert chunks[0].source == "售后.md"


def test_no_sections_keeps_doc_title():
    chunks = chunk_by_headings("# 简短文\n直接内容。", source="a.md")
    assert len(chunks) == 1
    assert chunks[0].title == "简短文"
    assert "直接内容" in chunks[0].content


def test_metadata_only_ignored():
    text = "# 空壳\n> 更新日期:2026-08-18\n> 适用范围:示例\n"
    assert chunk_by_headings(text, source="b.md") == []


def test_empty_doc():
    assert chunk_by_headings("", source="c.md") == []
'@

Write-File "backend\tests\test_rag.py" @'
import math

from app.rag.embedder import DeterministicEmbedder, get_embedder
from app.rag.pipeline import RetrievalPipeline
from app.rag.reranker import NoopReranker
from app.rag.retriever import MemoryRetriever


def test_deterministic_embedder():
    emb = DeterministicEmbedder()
    v1 = emb.embed_texts(["年假怎么休"])[0]
    v2 = emb.embed_texts(["年假怎么休"])[0]
    v3 = emb.embed_texts(["报销流程"])[0]
    assert v1 == v2
    assert v1 != v3
    norm = math.sqrt(sum(x * x for x in v1))
    assert abs(norm - 1.0) < 1e-6


def test_get_embedder_without_key_degrades():
    # 测试环境无 SILICONFLOW_API_KEY,应返回确定性实现
    assert isinstance(get_embedder(), DeterministicEmbedder)


def test_memory_retriever_relevant_first():
    docs = [
        {"text": "年假:连续工作满一年享受带薪年假。", "title": "HR-年假制度", "source": "HR-年假制度.md"},
        {"text": "报销:提交申请后 5-10 个工作日到账。", "title": "HR-报销流程", "source": "HR-报销流程.md"},
    ]
    retriever = MemoryRetriever(embedder=DeterministicEmbedder())
    retriever.add_documents(docs)
    results = retriever.retrieve("年假有几天", top_k=2)
    assert results[0].source == "HR-年假制度.md"
    assert results[0].score > 0


def test_noop_reranker_keeps_order():
    docs = [
        {"text": "A 内容", "title": "a", "source": "a.md"},
        {"text": "B 内容", "title": "b", "source": "b.md"},
    ]
    retriever = MemoryRetriever(embedder=DeterministicEmbedder())
    retriever.add_documents(docs)
    results = retriever.retrieve("A", top_k=2)
    reranked = NoopReranker().rerank("A", results)
    assert [r.source for r in reranked] == [r.source for r in results]


def test_pipeline_hr_search():
    pipeline = RetrievalPipeline(
        "hr", embedder=DeterministicEmbedder(), reranker=NoopReranker()
    )
    pipeline.build()
    results = pipeline.search("年假", top_k=5)
    assert results
    assert any("年假" in r.title or "年假" in r.text for r in results[:3])


def test_rag_search_api(client):
    resp = client.post(
        "/api/auth/register", json={"username": "raguser", "password": "secret123"}
    )
    token = resp.json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}

    ok = client.get("/api/rag/search?industry=hr&q=年假", headers=headers)
    assert ok.status_code == 200
    assert ok.json()

    bad = client.get("/api/rag/search?industry=space&q=年假", headers=headers)
    assert bad.status_code == 404
'@

Write-File "docs\superpowers\specs\2026-08-18-task5-rag-design.md" @'
# Task 5 设计:RAG 管线(标题分块 → 向量化 → 检索 → 重排)

> 日期:2026-08-18 · 状态:已确认

## 1. 目标

标题分块 / 向量化 / 检索 / 重排,全部可降级,测试离线可跑;调试接口 GET /api/rag/search。

## 2. 组件

- chunking:chunk_by_headings(标题 + 内容,> 元信息忽略)
- embedder:Embedder Protocol + SiliconFlowEmbedder(bge-m3)+ DeterministicEmbedder(字符袋哈希,无 Key 降级)
- retriever:MemoryRetriever(归一化向量 + 余弦)+ load_knowledge_docs
- reranker:NoopReranker(默认)/ SiliconFlowReranker(失败原样返回)
- pipeline:RetrievalPipeline + get_pipeline 每行业 lru_cache

## 3. 配置

RETRIEVER=memory;SILICONFLOW_API_KEY/BASE_URL/EMBEDDING_MODEL/RERANK_MODEL。

## 4. 测试

分块结构 / 确定性向量一致性与归一化 / 检索相关优先 / Noop 保序 /
HR pipeline 搜索 / API 200+404 / 无 Key 降级。

## 5. 验收

pytest 全绿(离线);/api/rag/search 可用;提交 feat: rag pipeline with retriever abstraction。
'@

Write-File "docs\superpowers\plans\2026-08-18-task5-rag-plan.md" @'
# Task 5 实施计划:RAG 管线

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** 分块 → 向量化 → 检索 → 重排,提交 `feat: rag pipeline with retriever abstraction`。

## Task 5.1:分块

- Create: `backend/app/rag/{__init__,chunking}.py`
- Create: `backend/tests/test_chunking.py`

## Task 5.2:向量化 + 检索

- Modify: `backend/app/core/config.py` / `backend/.env.example` / `backend/pyproject.toml`(+httpx)
- Create: `backend/app/rag/embedder.py` / `backend/app/rag/retriever.py`

## Task 5.3:重排 + Pipeline

- Create: `backend/app/rag/reranker.py` / `backend/app/rag/pipeline.py`
- Create: `backend/tests/test_rag.py`

## Task 5.4:调试 API + 冒烟 + 提交

- Create: `backend/app/api/rag.py`;Modify: `backend/app/main.py`
- 补丁脚本:pytest(离线)→ PG 尽力复跑 → git commit → 留档

---

## 状态

- [x] 用户确认 spec
- [x] 生成补丁脚本 `task5-rag.ps1`
- [ ] 用户运行脚本,测试全绿,提交成功
'@

# 2. 脚本留档(在 git add 前复制)
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task5-rag.ps1") -Force

# 3. 更新依赖(httpx)
Write-Host "==> 更新依赖..."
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

# 4. SQLite 测试(离线)
Write-Host "==> 运行测试(SQLite 内存库,无网络依赖)..."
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
    git commit -m "feat: rag pipeline with retriever abstraction"
    if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
}
finally {
    Pop-Location
}

# 7. 摘要 + 演示
Write-Host ""
Write-Host "=============================================="
Write-Host " Task 5 完成!"
Write-Host "=============================================="
Write-Host "项目目录: $root"
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "演示(先启动服务并注册拿到 token):"
Write-Host "  cd $backend;.\.venv\Scripts\python.exe -m uvicorn app.main:app --reload"
Write-Host '  1) 注册:'
Write-Host '     curl -X POST http://127.0.0.1:8000/api/auth/register -H "Content-Type: application/json" -d ''{"username":"ragdemo","password":"secret123"}'''
Write-Host '  2) 检索(把 <token> 换成返回的 access_token):'
Write-Host '     curl "http://127.0.0.1:8000/api/rag/search?industry=hr&q=年假" -H "Authorization: Bearer <token>"'
Write-Host '     curl "http://127.0.0.1:8000/api/rag/search?industry=ecommerce&q=七天无理由" -H "Authorization: Bearer <token>"'
Write-Host ""
Write-Host "下一步:Task 6 LangGraph 客服链路(意图路由 / RAG 回答 / 审查员 / 转人工)。"
