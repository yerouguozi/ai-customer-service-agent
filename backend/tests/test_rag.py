import math

from app.rag.embedder import DeterministicEmbedder, get_embedder
from app.rag.pipeline import RetrievalPipeline
from app.rag.reranker import NoopReranker
from app.rag.retriever import MemoryRetriever


def test_deterministic_embedder():
    emb = DeterministicEmbedder()
    v1 = emb.embed_texts(["年假怎么休"])[0]
    v2 = emb.embed_texts(["年假怎么休"])[0]
    v3 = emb.embed_texts(["报销流程"])[0]
    assert v1 == v2
    assert v1 != v3
    norm = math.sqrt(sum(x * x for x in v1))
    assert abs(norm - 1.0) < 1e-6


def test_get_embedder_without_key_degrades():
    # 测试环境无 SILICONFLOW_API_KEY,应返回确定性实现
    assert isinstance(get_embedder(), DeterministicEmbedder)


def test_memory_retriever_relevant_first():
    docs = [
        {"text": "年假:连续工作满一年享受带薪年假。", "title": "HR-年假制度", "source": "HR-年假制度.md"},
        {"text": "报销:提交申请后 5-10 个工作日到账。", "title": "HR-报销流程", "source": "HR-报销流程.md"},
    ]
    retriever = MemoryRetriever(embedder=DeterministicEmbedder())
    retriever.add_documents(docs)
    results = retriever.retrieve("年假有几天", top_k=2)
    assert results[0].source == "HR-年假制度.md"
    assert results[0].score > 0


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


def test_pipeline_hr_search():
    pipeline = RetrievalPipeline(
        "hr", embedder=DeterministicEmbedder(), reranker=NoopReranker()
    )
    pipeline.build()
    results = pipeline.search("年假", top_k=5)
    assert results
    assert any("年假" in r.title or "年假" in r.text for r in results[:3])


def test_rag_search_api(client):
    resp = client.post(
        "/api/auth/register", json={"username": "raguser", "password": "secret123"}
    )
    token = resp.json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}

    ok = client.get("/api/rag/search?industry=hr&q=年假", headers=headers)
    assert ok.status_code == 200
    assert ok.json()

    bad = client.get("/api/rag/search?industry=space&q=年假", headers=headers)
    assert bad.status_code == 404