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