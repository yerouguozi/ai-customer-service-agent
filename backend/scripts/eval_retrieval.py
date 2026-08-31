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