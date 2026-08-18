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