import math

from app.rag.embedder import DeterministicEmbedder, get_embedder
from app.rag.pipeline import RetrievalPipeline
from app.rag.reranker import NoopReranker
from app.rag.retriever import MemoryRetriever


def test_deterministic_embedder():
    emb = DeterministicEmbedder()
    v1 = emb.embed_texts(["退货政策"])[0]
    v2 = emb.embed_texts(["退货政策"])[0]
    v3 = emb.embed_texts(["报销流程"])[0]
    assert v1 == v2
    assert v1 != v3
    norm = math.sqrt(sum(x * x for x in v1))
    assert abs(norm - 1.0) < 1e-6


def test_get_embedder_without_key_degrades():
    assert isinstance(get_embedder(), DeterministicEmbedder)


def test_memory_retriever_relevant_first():
    docs = [
        {"text": "七天无理由退货:签收后 7 天内可退。", "title": "客服-售后政策总览", "source": "客服-售后政策总览.md"},
        {"text": "发票:订单完成后可申请电子发票。", "title": "客服-发票开具", "source": "客服-发票开具.md"},
    ]
    retriever = MemoryRetriever(embedder=DeterministicEmbedder())
    retriever.add_documents(docs)
    results = retriever.retrieve("退货政策", top_k=2)
    assert results[0].source == "客服-售后政策总览.md"
    assert results[0].score > 0


def test_title_enhanced_retrieval():
    """标题含关键词但正文不含时,靠标题增强也能检索到(利润是什么的回归测试)。"""
    docs = [
        {"text": "毛利、净利、各项费用占比等。", "title": "商业-利润结构", "source": "商业-利润结构.md"},
        {"text": "发票:订单完成后可申请电子发票。", "title": "客服-发票开具", "source": "客服-发票开具.md"},
        {"text": "库存周转天数越低越好。", "title": "指标-库存周转天数", "source": "指标-库存周转天数.md"},
    ]
    retriever = MemoryRetriever(embedder=DeterministicEmbedder())
    retriever.add_documents(docs)
    results = retriever.retrieve("利润是什么", top_k=3)
    assert results[0].title == "商业-利润结构"


def test_noop_reranker_keeps_order():
    docs = [
        {"text": "A 内容", "title": "a", "source": "a.md"},
        {"text": "B 内容", "title": "b", "source": "b.md"},
    ]
    retriever = MemoryRetriever(embedder=DeterministicEmbedder())
    retriever.add_documents(docs)
    results = retriever.retrieve("A", top_k=2)
    reranked = NoopReranker().rerank("A", results)
    assert [r.source for r in reranked] == [r.source for r in results]


def test_pipeline_ecommerce_search():
    pipeline = RetrievalPipeline(
        "ecommerce", embedder=DeterministicEmbedder(), reranker=NoopReranker()
    )
    pipeline.build()
    results = pipeline.search("退货", top_k=5)
    assert results
    assert any("退货" in r.title or "退货" in r.text for r in results[:3])


def test_pipeline_finds_profit_docs():
    """利润是什么:标题增强后应命中 商业-利润结构 等文档。"""
    pipeline = RetrievalPipeline(
        "ecommerce", embedder=DeterministicEmbedder(), reranker=NoopReranker()
    )
    pipeline.build()
    results = pipeline.search("利润是什么", top_k=5)
    assert results
    assert any("利润" in r.title for r in results[:5])


def test_rag_search_api(client):
    resp = client.post(
        "/api/auth/register", json={"username": "raguser", "password": "secret123"}
    )
    token = resp.json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}

    ok = client.get("/api/rag/search?industry=ecommerce&q=退货", headers=headers)
    assert ok.status_code == 200
    assert ok.json()

    bad = client.get("/api/rag/search?industry=hr&q=退货", headers=headers)
    assert bad.status_code == 404