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