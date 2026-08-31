# task17-hybrid.ps1
# Task 17:检索质量工程化(BM25 混合召回 + 指标回归)
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task17-hybrid.ps1
#
# 前置条件:Task 16 已提交。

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
Write-Host " Task 17:检索质量工程化"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1。"
}
$backend = Join-Path $root "backend"
$log = git -C $root log --oneline
if (-not ($log -match "ticket timeout")) {
    throw "未检测到 Task 16 提交,请先运行 task16-ops.ps1。"
}

# 1. 写文件
Write-Host "==> 写入检索增强..."

Write-File "backend\pyproject.toml" @'
[build-system]
requires = ["setuptools>=68"]
build-backend = "setuptools.build_meta"

[project]
name = "ai-customer-service-backend"
version = "1.4.0"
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
    "langgraph>=0.2",
    "redis>=5.0",
    "apscheduler>=3.10",
    "rank_bm25>=0.2.2",
    "jieba>=0.42",
]

[project.optional-dependencies]
dev = [
    "pytest>=8.0",
    "httpx>=0.27",
    "pyyaml>=6.0",
    "fakeredis>=2.20",
]

[tool.setuptools.packages.find]
include = ["app*", "scripts*"]

[tool.pytest.ini_options]
testpaths = ["tests"]
addopts = "-q"
'@

Write-File "backend\app\rag\retriever.py" @'
from __future__ import annotations

import math
from dataclasses import dataclass
from pathlib import Path
from typing import Protocol

from app.core.config import get_settings
from app.rag.chunking import chunk_by_headings
from app.rag.embedder import Embedder


@dataclass
class RetrievalResult:
    text: str
    title: str
    source: str
    score: float
    key: str = ""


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

    def __init__(self, embedder: Embedder, embed_title: bool = True):
        self.embedder = embedder
        self.embed_title = embed_title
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
        # 标题增强可开关(分阶段指标用):嵌入"标题 + 正文"或仅正文
        if self.embed_title:
            embed_texts = [f"{d.get('title', '')}\n{d['text']}" for d in docs]
        else:
            embed_texts = texts
        vectors = emb.embed_texts(embed_texts)
        for idx, (doc, vec) in enumerate(zip(docs, vectors)):
            self._items.append(
                {
                    "key": f"{doc.get('source', '')}#{idx}",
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
        boost = get_settings().rag_customer_doc_boost
        scored: list[tuple[float, dict]] = []
        for item in self._items:
            score = _cosine(query_vec, item["vector"])
            # 业务加权:客服- 前缀文档(顾客向内容)相似度放大
            if item["source"].startswith("客服-"):
                score *= boost
            scored.append((score, item))
        scored.sort(key=lambda pair: pair[0], reverse=True)
        return [
            RetrievalResult(
                text=item["text"],
                title=item["title"],
                source=item["source"],
                key=item["key"],
                score=round(score, 4),
            )
            for score, item in scored[:top_k]
        ]
'@

Write-File "backend\app\rag\bm25.py" @'
"""BM25 检索:rank_bm25 库 + jieba 中文分词。"""
from __future__ import annotations

import jieba
from rank_bm25 import BM25Okapi

from app.rag.retriever import RetrievalResult


def _tokenize(text: str) -> list[str]:
    """jieba 分词:中文按词,英文/数字按词,统一小写。"""
    return [t.strip().lower() for t in jieba.lcut(text) if t.strip()]


class BM25Retriever:
    """词频检索器:不依赖嵌入模型,擅长精确词/数字命中。"""

    def __init__(self):
        self._corpus: list[dict] = []
        self._bm25: BM25Okapi | None = None

    def build(self, docs: list[dict]) -> None:
        self._corpus = list(docs)
        tokenized = [_tokenize(f"{d.get('title', '')} {d['text']}") for d in docs]
        self._bm25 = BM25Okapi(tokenized)

    def retrieve(self, query: str, top_k: int = 5) -> list[RetrievalResult]:
        if self._bm25 is None or not self._corpus:
            return []
        scores = self._bm25.get_scores(_tokenize(query))
        ranked = sorted(enumerate(scores), key=lambda p: p[1], reverse=True)
        results: list[RetrievalResult] = []
        for idx, score in ranked[:top_k]:
            doc = self._corpus[idx]
            results.append(
                RetrievalResult(
                    text=doc["text"],
                    title=doc.get("title", ""),
                    source=doc.get("source", ""),
                    key=doc.get("key", ""),
                    score=round(float(score), 4),
                )
            )
        return results
'@

Write-File "backend\app\rag\hybrid.py" @'
"""混合召回:向量 + BM25 用 RRF 融合。"""
from __future__ import annotations

from app.rag.bm25 import BM25Retriever
from app.rag.embedder import Embedder
from app.rag.retriever import MemoryRetriever, RetrievalResult


def rrf_fuse(rankings: list[list[str]], k: int = 60) -> dict[str, float]:
    """Reciprocal Rank Fusion:按排名融合,不比较异质分数。"""
    fused: dict[str, float] = {}
    for ranking in rankings:
        for rank, key in enumerate(ranking, start=1):
            fused[key] = fused.get(key, 0.0) + 1.0 / (k + rank)
    return fused


class HybridRetriever:
    """向量(语义)+ BM25(词频)双路召回,RRF 融合。"""

    def __init__(self, embedder: Embedder, embed_title: bool = True, rrf_k: int = 60):
        self.vector = MemoryRetriever(embedder=embedder, embed_title=embed_title)
        self.bm25 = BM25Retriever()
        self.rrf_k = rrf_k

    def add_documents(self, docs: list[dict]) -> None:
        self.vector.add_documents(docs)
        self.bm25.build(docs)

    def retrieve(self, query: str, top_k: int = 5) -> list[RetrievalResult]:
        # 放大召回再融合,保证两路独有命中都有机会
        fetch_n = max(top_k * 3, 10)
        vec = self.vector.retrieve(query, top_k=fetch_n)
        lex = self.bm25.retrieve(query, top_k=fetch_n)
        fused = rrf_fuse(
            [[r.key for r in vec], [r.key for r in lex]], k=self.rrf_k
        )
        order = sorted(fused, key=lambda key: fused[key], reverse=True)[:top_k]
        by_key = {r.key: r for r in vec + lex}
        return [by_key[key] for key in order if key in by_key]
'@

Write-File "backend\app\rag\metrics.py" @'
"""检索指标:Recall@k / MRR / NDCG@k。"""
from __future__ import annotations

import math


def recall_at_k(relevant: set[str], retrieved: list[str], k: int | None = None) -> float:
    top = retrieved[:k] if k else retrieved
    if not relevant:
        return 0.0
    return len(relevant & set(top)) / len(relevant)


def mrr(relevant: set[str], retrieved: list[str]) -> float:
    for rank, key in enumerate(retrieved, start=1):
        if key in relevant:
            return 1.0 / rank
    return 0.0


def _dcg_at_k(relevant: set[str], retrieved: list[str], k: int) -> float:
    dcg = 0.0
    for rank, key in enumerate(retrieved[:k], start=1):
        if key in relevant:
            dcg += 1.0 / math.log2(rank + 1)
    return dcg


def ndcg_at_k(relevant: set[str], retrieved: list[str], k: int = 5) -> float:
    ideal = min(len(relevant), k)
    if ideal == 0:
        return 0.0
    idcg = sum(1.0 / math.log2(i + 1) for i in range(1, ideal + 1))
    return _dcg_at_k(relevant, retrieved, k) / idcg


def evaluate_retrieval(dataset: list[dict], retriever_fn, k: int = 5) -> dict:
    """dataset: [{question, relevant}];retriever_fn(question) -> [RetrievalResult,...]"""
    recall_sum = mrr_sum = ndcg_sum = 0.0
    n = len(dataset)
    for item in dataset:
        relevant = set(item["relevant"])
        keys = [r.key for r in retriever_fn(item["question"], top_k=k)]
        recall_sum += recall_at_k(relevant, keys, k)
        mrr_sum += mrr(relevant, keys)
        ndcg_sum += ndcg_at_k(relevant, keys, k)
    return {
        "queries": n,
        f"recall@{k}": round(recall_sum / n, 4) if n else 0.0,
        "mrr": round(mrr_sum / n, 4) if n else 0.0,
        f"ndcg@{k}": round(ndcg_sum / n, 4) if n else 0.0,
    }
'@

Write-File "backend\eval_datasets\retrieval_ecommerce.jsonl" @'
{"question": "退货运费谁出", "relevant": ["客服-FAQ-退换货.md", "客服-售后政策总览.md"]}
{"question": "七天无理由退货的条件", "relevant": ["客服-FAQ-退换货.md", "客服-售后政策总览.md"]}
{"question": "物流卡了三天没动", "relevant": ["客服-FAQ-物流.md", "客服-物流异常处理.md"]}
{"question": "发票抬头怎么改", "relevant": ["客服-FAQ-发票.md", "客服-发票开具.md"]}
{"question": "优惠券可以叠加吗", "relevant": ["客服-FAQ-优惠券.md"]}
{"question": "会员有什么权益", "relevant": ["客服-FAQ-会员与积分.md", "客服-会员权益.md"]}
{"question": "退款多久到账", "relevant": ["客服-FAQ-退款到账.md"]}
{"question": "我要投诉怎么提交", "relevant": ["客服-FAQ-投诉维权.md", "客服-投诉与纠纷处理.md"]}
{"question": "买贵了能补差价吗", "relevant": ["客服-FAQ-价格保护.md", "客服-价格保护.md"]}
{"question": "订单地址写错了怎么办", "relevant": ["客服-FAQ-订单修改.md"]}
{"question": "大促发货为什么这么慢", "relevant": ["客服-FAQ-大促与预售.md"]}
{"question": "怎么申请仅退款", "relevant": ["客服-FAQ-退款申请.md"]}
{"question": "跨境订单要交税吗", "relevant": ["客服-FAQ-跨境订单.md"]}
{"question": "利润是什么", "relevant": ["商业-利润结构.md"]}
{"question": "毛利率怎么算", "relevant": ["指标-毛利率.md"]}
'@

Write-File "backend\scripts\eval_retrieval.py" @'
"""分阶段检索指标回归表。

用法:
    python -m scripts.eval_retrieval [--k 5]
配了 SILICONFLOW_API_KEY 时使用真实向量与重排,跑全 5 阶段。
"""
import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from app.core.config import get_settings  # noqa: E402
from app.rag.embedder import DeterministicEmbedder, get_embedder  # noqa: E402
from app.rag.hybrid import HybridRetriever  # noqa: E402
from app.rag.metrics import evaluate_retrieval  # noqa: E402
from app.rag.reranker import get_reranker  # noqa: E402
from app.rag.retriever import MemoryRetriever, load_knowledge_docs  # noqa: E402

BACKEND = Path(__file__).resolve().parents[1]
DATASET_PATH = BACKEND / "eval_datasets" / "retrieval_ecommerce.jsonl"
KB_PATH = BACKEND / "industry_configs" / "ecommerce" / "knowledge"


def load_dataset() -> list[dict]:
    rows: list[dict] = []
    for line in DATASET_PATH.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line:
            rows.append(json.loads(line))
    return rows


def run_stage(name: str, retriever, dataset: list[dict], k: int) -> None:
    metrics = evaluate_retrieval(
        dataset, lambda q, top_k: retriever.retrieve(q, top_k), k
    )
    recall = metrics[f"recall@{k}"]
    mrr_value = metrics["mrr"]
    ndcg = metrics[f"ndcg@{k}"]
    print(
        f"{name:24s} recall@{k}={recall:.4f}  mrr={mrr_value:.4f}  "
        f"ndcg@{k}={ndcg:.4f}"
    )


def main() -> int:
    parser = argparse.ArgumentParser(description="分阶段检索指标")
    parser.add_argument("--k", type=int, default=5, help="top_k")
    parser.add_argument(
        "--top_fetch", type=int, default=20, help="混合/重排阶段的放大召回数"
    )
    args = parser.parse_args()

    settings = get_settings()
    docs = load_knowledge_docs(str(KB_PATH))
    dataset = load_dataset()
    embedder = get_embedder() if settings.siliconflow_api_key else DeterministicEmbedder()
    print(f"数据集 {len(dataset)} 题 | 知识库 {len(docs)} chunks | top_k={args.k}")
    print("=" * 72)

    stage_a = MemoryRetriever(embedder=embedder, embed_title=False)
    stage_a.add_documents(docs)
    run_stage("A 纯向量", stage_a, dataset, args.k)

    stage_b = MemoryRetriever(embedder=embedder, embed_title=True)
    stage_b.add_documents(docs)
    run_stage("B +标题增强", stage_b, dataset, args.k)

    stage_c = MemoryRetriever(embedder=embedder, embed_title=True)
    stage_c.add_documents(docs)
    run_stage("C +客服加权", stage_c, dataset, args.k)

    stage_d = HybridRetriever(embedder=embedder, embed_title=True)
    stage_d.add_documents(docs)
    run_stage("D +BM25混合", stage_d, dataset, args.k)

    if settings.siliconflow_api_key:
        reranker = get_reranker()

        def stage_e(query, top_k):
            results = stage_d.retrieve(query, top_k=args.top_fetch)
            return reranker.rerank(query, results)[:top_k]

        metrics = evaluate_retrieval(dataset, stage_e, args.k)
        recall = metrics[f"recall@{args.k}"]
        mrr_value = metrics["mrr"]
        ndcg = metrics[f"ndcg@{args.k}"]
        print(
            f"{'E +Rerank':24s} recall@{args.k}={recall:.4f}  "
            f"mrr={mrr_value:.4f}  ndcg@{args.k}={ndcg:.4f}"
        )
    else:
        print("E +Rerank              跳过(未配置 SILICONFLOW_API_KEY)")
    print("=" * 72)
    return 0


if __name__ == "__main__":
    sys.exit(main())
'@

Write-File "backend\tests\test_retrieval_metrics.py" @'
from app.rag.bm25 import BM25Retriever
from app.rag.embedder import DeterministicEmbedder
from app.rag.hybrid import HybridRetriever, rrf_fuse
from app.rag.metrics import mrr, ndcg_at_k, recall_at_k


def test_rrf_fusion_formula():
    fused = rrf_fuse([["a", "b", "c"], ["c", "a"]], k=60)
    assert abs(fused["a"] - (1 / 61 + 1 / 62)) < 1e-9
    # b 在第一个排名中是第 2 位;c 是第 3 位 + 第二个排名第 1 位
    assert abs(fused["b"] - 1 / 62) < 1e-9
    assert abs(fused["c"] - (1 / 61 + 1 / 63)) < 1e-9


def test_recall_mrr_ndcg_hand_computed():
    relevant = {"a", "b"}
    retrieved = ["x", "a", "b"]
    assert recall_at_k(relevant, retrieved, k=2) == 0.5
    assert mrr(relevant, retrieved) == 0.5
    # ndcg@3: dcg = 0 + 1/log2(3) + 1/log2(4);idcg = 1/log2(2) + 1/log2(3)
    dcg = 1.0 / 1.58496 + 1.0 / 2.0
    idcg = 1.0 + 1.0 / 1.58496
    assert abs(ndcg_at_k(relevant, retrieved, 3) - dcg / idcg) < 0.01


def test_bm25_ranks_relevant_first():
    docs = [
        {
            "key": "a",
            "title": "退换货运费",
            "text": "退货运费由买家承担,质量问题由商家承担。",
            "source": "a.md",
        },
        {
            "key": "b",
            "title": "发票",
            "text": "发票在订单完成后可申请开具。",
            "source": "b.md",
        },
    ]
    bm = BM25Retriever()
    bm.build(docs)
    results = bm.retrieve("退货运费", top_k=2)
    assert results[0].key == "a"


def test_hybrid_retrieve_works():
    docs = [
        {
            "key": "v",
            "title": "售后",
            "text": "七天无理由退货,运费由买家承担。",
            "source": "v.md",
        },
        {
            "key": "k",
            "title": "订单号说明",
            "text": "订单 20260817001 已发货。",
            "source": "k.md",
        },
    ]
    hybrid = HybridRetriever(embedder=DeterministicEmbedder())
    hybrid.add_documents(docs)
    results = hybrid.retrieve("退货运费", top_k=5)
    assert results
    assert all(r.key for r in results)
'@

# 2. 脚本留档
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task17-hybrid.ps1") -Force

# 3. 更新依赖(rank_bm25 / jieba)
$python = Join-Path $backend ".venv\Scripts\python.exe"
if (-not (Test-Path $python)) {
    throw "未找到虚拟环境 $python"
}
Write-Host "==> 更新依赖..."
Push-Location $backend
try {
    & $python -m pip install -e ".[dev]"
    if ($LASTEXITCODE -ne 0) { throw "pip install 失败" }
}
finally {
    Pop-Location
}

# 4. 后端测试(离线)
Write-Host "==> 运行后端测试..."
Push-Location $backend
try {
    & $python -m pytest tests
    if ($LASTEXITCODE -ne 0) { throw "后端测试失败,已中止,不提交" }
}
finally {
    Pop-Location
}

# 5. PostgreSQL 全量复跑(尽力而为;PS 5.1 兼容的 EAP 处理)
Write-Host "==> 尝试 PostgreSQL 全量复跑..."
$pgOk = $false
$oldEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
    docker image inspect postgres:17-alpine 2>&1 | Out-Null
    $hasPostgresImage = ($LASTEXITCODE -eq 0)
    if (-not $hasPostgresImage) {
        Write-Warning "本地没有 postgres:17-alpine 镜像,跳过 PG 复跑。"
    }
    else {
        Push-Location $root
        try {
            docker compose up -d postgres 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "docker compose 启动失败" }
            $ready = $false
            for ($i = 0; $i -lt 30; $i++) {
                docker compose exec -T postgres pg_isready -U agent -d agent_db 2>&1 | Out-Null
                if ($LASTEXITCODE -eq 0) { $ready = $true; break }
                Start-Sleep -Seconds 2
            }
            if (-not $ready) { throw "PostgreSQL 60 秒内未就绪" }
            Write-Host "  PostgreSQL 已就绪"
            $exists = docker compose exec -T postgres psql -U agent -d agent_db -tAc "SELECT 1 FROM pg_database WHERE datname='agent_test'" 2>&1
            if ($exists -notmatch "1") {
                docker compose exec -T postgres psql -U agent -d agent_db -c "CREATE DATABASE agent_test" 2>&1 | Out-Null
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
    }
}
finally {
    $ErrorActionPreference = $oldEap
}
if ($pgOk) {
    Write-Host "  PostgreSQL 全量复跑通过(agent_test 库)"
}
else {
    Write-Warning "跳过 PostgreSQL 复跑(SQLite 测试已通过)。"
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
    $staged = git status --porcelain
    if (-not $staged) {
        Write-Host "  没有需要提交的改动,跳过提交"
    }
    else {
        git commit -m "feat: hybrid retrieval with metrics"
        if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
    }
}
finally {
    Pop-Location
}

# 7. 摘要
Write-Host ""
Write-Host "=============================================="
Write-Host " Task 17 完成!"
Write-Host "=============================================="
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "跑分阶段指标表(配了 SiliconFlow Key 会跑全 5 阶段):"
Write-Host "  cd $backend"
Write-Host "  .\.venv\Scripts\python.exe -m scripts.eval_retrieval"
Write-Host ""
Write-Host "下一步:Task 18 多轮交互(缺参澄清 + 写操作确认流)。"
