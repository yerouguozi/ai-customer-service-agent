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