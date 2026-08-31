# 检索质量指标回归报告

> 日期:2026-08-31 · 状态:运行 `eval_retrieval` 后填写真实数字

## 背景

把"检索能搜到"升级为"可量化调优":每一步优化都对应固定评测集上的指标变化。
本文档是简历/面试中"量化结果"的载体。

## 五阶段

| 阶段 | 说明 |
| --- | --- |
| A 纯向量 | 无标题增强、无客服加权(embed_title=False,boost 关闭) |
| B +标题增强 | 嵌入"标题 + 正文",修复"标题含关键词但正文不含"的检索失效 |
| C +客服加权 | `客服-` 前缀文档相似度 ×1.15(可配置) |
| D +BM25混合 | 向量 + BM25(jieba 分词)按 RRF(k=60)融合 |
| E +Rerank | SiliconFlow bge-reranker-v2-m3 精排(需 Key) |

## 指标定义

- **Recall@k**:相关文档是否进入前 k;
- **MRR**:第一个相关文档位置的倒数均值;
- **NDCG@k**:按位置的归一化折损累积增益。

## 运行

```powershell
cd backend
.\.venv\Scripts\python.exe -m scripts.eval_retrieval --k 5
```

配了 `SILICONFLOW_API_KEY` 时跑全 5 阶段(真实向量 + 真实重排)。

## 结果表(运行后填写)

| 阶段 | Recall@5 | MRR | NDCG@5 |
| --- | --- | --- | --- |
| A 纯向量 |  |  |  |
| B +标题增强 |  |  |  |
| C +客服加权 |  |  |  |
| D +BM25混合 |  |  |  |
| E +Rerank |  |  |  |

## 诚实说明

- BM25 使用 `rank_bm25` + jieba 分词;
- 无 SiliconFlow Key 时向量为本地确定性降级(排序精度有限,召回仍可回归);
- Rerank 阶段依赖 Key,失败自动降级为原顺序。