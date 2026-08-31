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