# Task 5 设计:RAG 管线(标题分块 → 向量化 → 检索 → 重排)

> 日期:2026-08-18 · 状态:已确认

## 1. 目标

标题分块 / 向量化 / 检索 / 重排,全部可降级,测试离线可跑;调试接口 GET /api/rag/search。

## 2. 组件

- chunking:chunk_by_headings(标题 + 内容,> 元信息忽略)
- embedder:Embedder Protocol + SiliconFlowEmbedder(bge-m3)+ DeterministicEmbedder(字符袋哈希,无 Key 降级)
- retriever:MemoryRetriever(归一化向量 + 余弦)+ load_knowledge_docs
- reranker:NoopReranker(默认)/ SiliconFlowReranker(失败原样返回)
- pipeline:RetrievalPipeline + get_pipeline 每行业 lru_cache

## 3. 配置

RETRIEVER=memory;SILICONFLOW_API_KEY/BASE_URL/EMBEDDING_MODEL/RERANK_MODEL。

## 4. 测试

分块结构 / 确定性向量一致性与归一化 / 检索相关优先 / Noop 保序 /
HR pipeline 搜索 / API 200+404 / 无 Key 降级。

## 5. 验收

pytest 全绿(离线);/api/rag/search 可用;提交 feat: rag pipeline with retriever abstraction。