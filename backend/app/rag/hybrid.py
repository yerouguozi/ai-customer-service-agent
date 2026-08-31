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