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