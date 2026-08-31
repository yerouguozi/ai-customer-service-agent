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