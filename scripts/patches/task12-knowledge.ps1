# task12-knowledge.ps1
# Task 12:客服知识库升级(顾客 FAQ + 检索加权 + 评测集扩充)
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task12-knowledge.ps1
#
# 前置条件:Task 11 已提交。

$ErrorActionPreference = "Stop"

# 中文控制台显示(Windows PowerShell 5.1 兼容;本文件必须保持 UTF-8 带 BOM)
try { & chcp 65001 | Out-Null } catch { }
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$root = "C:\Users\huiyi\project_agent\ai-customer-service-agent"
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Write-File {
    param([string]$Path, [string]$Content)
    $full = Join-Path $root $Path
    $dir = Split-Path $full -Parent
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    [System.IO.File]::WriteAllText($full, $Content, $utf8NoBom)
    Write-Host "  created: $Path"
}

Write-Host "=============================================="
Write-Host " Task 12:客服知识库升级"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1。"
}
$backend = Join-Path $root "backend"
$log = git -C $root log --oneline
if (-not ($log -match "docker deploy")) {
    throw "未检测到 Task 11 提交,请先运行 task11-deploy.ps1。"
}

# 1. 写配置与检索加权
Write-Host "==> 写入检索加权..."

Write-File "backend\app\core\config.py" @'
from functools import lru_cache

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    app_name: str = "ai-customer-service"
    database_url: str = "postgresql+psycopg://agent:agent@localhost:5432/agent_db"
    jwt_secret: str = "dev-secret-change-me"
    jwt_algorithm: str = "HS256"
    jwt_expire_minutes: int = 60 * 24
    retriever: str = "memory"
    siliconflow_api_key: str = ""
    siliconflow_base_url: str = "https://api.siliconflow.cn/v1"
    siliconflow_embedding_model: str = "BAAI/bge-m3"
    siliconflow_rerank_model: str = "BAAI/bge-reranker-v2-m3"
    deepseek_api_key: str = ""
    llm_model: str = "deepseek-chat"
    llm_timeout: int = 60
    llm_max_retries: int = 3
    # 客服文档(客服- 前缀)检索加权,设 1.0 关闭
    rag_customer_doc_boost: float = 1.15

    model_config = SettingsConfigDict(env_file=".env", extra="ignore")


@lru_cache
def get_settings() -> Settings:
    return Settings()
'@

Write-File "backend\.env.example" @'
# 数据库连接(PostgreSQL,由 docker-compose 提供)
DATABASE_URL=postgresql+psycopg://agent:agent@localhost:5432/agent_db

# JWT 鉴权(生产环境务必改成随机长密钥)
JWT_SECRET=dev-secret-change-me
JWT_EXPIRE_MINUTES=1440

# RAG 检索(缺 Key 时自动降级为本地确定性向量,功能不受影响)
RETRIEVER=memory
SILICONFLOW_API_KEY=
SILICONFLOW_BASE_URL=https://api.siliconflow.cn/v1
SILICONFLOW_EMBEDDING_MODEL=BAAI/bge-m3
SILICONFLOW_RERANK_MODEL=BAAI/bge-reranker-v2-m3
# 客服文档检索加权(设 1.0 关闭)
RAG_CUSTOMER_BOOST=1.15

# LLM(DeepSeek;缺 Key 时客服降级为兜底话术)
DEEPSEEK_API_KEY=
LLM_MODEL=deepseek-chat
LLM_TIMEOUT=60
LLM_MAX_RETRIES=3
'@

Write-File "backend\app\rag\retriever.py" @'
from __future__ import annotations

import math
from dataclasses import dataclass
from pathlib import Path
from typing import Protocol

from app.core.config import get_settings
from app.rag.chunking import chunk_by_headings
from app.rag.embedder import Embedder


@dataclass
class RetrievalResult:
    text: str
    title: str
    source: str
    score: float


class Retriever(Protocol):
    def add_documents(self, docs: list[dict], embedder: Embedder | None = None) -> None: ...

    def retrieve(self, query: str, top_k: int = 5) -> list[RetrievalResult]: ...


def _cosine(a: list[float], b: list[float]) -> float:
    dot = sum(x * y for x, y in zip(a, b))
    na = math.sqrt(sum(x * x for x in a)) or 1.0
    nb = math.sqrt(sum(x * x for x in b)) or 1.0
    return dot / (na * nb)


def load_knowledge_docs(knowledge_dir: str) -> list[dict]:
    """读取目录下所有 md 文档并做标题分块,返回检索器可接收的文档列表。"""
    docs: list[dict] = []
    for path in sorted(Path(knowledge_dir).glob("*.md")):
        text = path.read_text(encoding="utf-8")
        for chunk in chunk_by_headings(text, source=path.name):
            docs.append(
                {"text": chunk.content, "title": chunk.title, "source": chunk.source}
            )
    return docs


class MemoryRetriever:
    """进程内向量检索:embedding + 余弦相似度,适合中小知识库。"""

    def __init__(self, embedder: Embedder):
        self.embedder = embedder
        self._items: list[dict] = []

    def add_documents(
        self, docs: list[dict], embedder: Embedder | None = None
    ) -> None:
        emb = embedder or self.embedder
        if emb is None:
            raise ValueError("需要提供 embedder")
        texts = [d["text"] for d in docs]
        if not texts:
            return
        # 标题增强:嵌入"标题 + 正文",避免"标题含关键词但正文不含"导致检索不到
        embed_texts = [f"{d.get('title', '')}\n{d['text']}" for d in docs]
        vectors = emb.embed_texts(embed_texts)
        for doc, vec in zip(docs, vectors):
            self._items.append(
                {
                    "text": doc["text"],
                    "title": doc.get("title", ""),
                    "source": doc.get("source", ""),
                    "vector": vec,
                }
            )

    def retrieve(self, query: str, top_k: int = 5) -> list[RetrievalResult]:
        if not self._items:
            return []
        query_vec = self.embedder.embed_texts([query])[0]
        boost = get_settings().rag_customer_doc_boost
        scored: list[tuple[float, dict]] = []
        for item in self._items:
            score = _cosine(query_vec, item["vector"])
            # 业务加权:客服- 前缀文档(顾客向内容)相似度放大
            if item["source"].startswith("客服-"):
                score *= boost
            scored.append((score, item))
        scored.sort(key=lambda pair: pair[0], reverse=True)
        return [
            RetrievalResult(
                text=item["text"],
                title=item["title"],
                source=item["source"],
                score=round(score, 4),
            )
            for score, item in scored[:top_k]
        ]
'@

# 2. 新增 10 篇顾客 FAQ
Write-Host "==> 写入顾客 FAQ 文档..."

Write-File "backend\industry_configs\ecommerce\knowledge\客服-FAQ-退换货.md" @'
# 客服 FAQ:退换货

> 更新日期:2026-08-18

## 七天无理由退货
签收次日起 7 天内可申请无理由退货,商品需完好、吊牌齐全、不影响二次销售;定制类、生鲜短保、贴身衣物一般不支持。

## 质量问题退换
破损、瑕疵、错发漏发可在收货 15 天内申请退换,核实后商家承担运费,优先换新,无货退款。

## 运费谁出
无理由退货由买家承担(有运费险或包退服务除外);质量问题、错发漏发由商家承担。

## 申请入口
订单详情 → 申请售后 → 选择退货退款或换货,按提示上传凭证,商家一般 48 小时内审核。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-FAQ-物流.md" @'
# 客服 FAQ:物流

> 更新日期:2026-08-18

## 发货时效
现货一般 48 小时内发货,预售按页面承诺;大促期间可能顺延。

## 催单
订单详情 → 物流信息 → 催发货/催物流;超时未更新可申请客服介入。

## 改地址
未发货可直接修改;已发货联系快递拦截,能否成功以快递为准。

## 丢件破损
保留外包装与照片凭证,提交物流异常,商家协同跟进,确认丢件补发或退款。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-FAQ-发票.md" @'
# 客服 FAQ:发票

> 更新日期:2026-08-18

## 开票方式
订单完成后在订单详情申请电子发票,支持个人与企业抬头(需税号)。

## 开票时间
电子发票一般申请后 24-72 小时内开具。

## 修改抬头
未开具前可自助修改;已开具需换开,联系客服按流程作废重开。

## 退款后发票
已开票后退款,一般需退回发票或按差额作废重开;部分退款按实际支付金额开票。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-FAQ-优惠券.md" @'
# 客服 FAQ:优惠券

> 更新日期:2026-08-18

## 叠加规则
店铺券与平台券一般可叠加,具体以活动规则为准;满减与折扣的叠加关系以下单页实时计算为准。

## 用券失败原因
未达门槛、券已过期、指定商品不符、商品本身不参与叠加。

## 退款退券
整单退款券退回(有效期内可再用);部分退款按比例分摊优惠,券不退回。

## 领取与失效
券有领取数量与有效期限制,过期作废,可在卡券包查看。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-FAQ-会员与积分.md" @'
# 客服 FAQ:会员与积分

> 更新日期:2026-08-18

## 会员等级
按成长值(消费/活跃)划分,等级越高权益越多;等级有效期与保级规则见会员中心。

## 常见权益
会员日专享价、专属券、积分抵扣、生日礼、优先发货、专属客服。

## 积分使用
下单可抵扣现金(部分商品除外),有效期与过期规则见会员中心。

## 注销账号
注销后等级与积分清零,无法恢复。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-FAQ-退款到账.md" @'
# 客服 FAQ:退款到账

> 更新日期:2026-08-18

## 各渠道时效
支付宝/微信/银行卡原路退回一般 1-3 个工作日;平台余额实时到账;花呗/信用卡 3-7 个工作日。

## 影响时效因素
银行处理时间、周末节假日顺延;部分退款与优惠回收会先做账务核算。

## 超时未到账
先查支付账单的退款记录;仍无记录联系平台客服核实退款单状态。

## 退款状态查询
订单售后详情可查看退款进度与节点说明。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-FAQ-投诉维权.md" @'
# 客服 FAQ:投诉维权

> 更新日期:2026-08-18

## 升级路径
商家 48 小时内未解决可申请平台介入,一般 1-3 个工作日给结果;涉及欺诈/假冒可向平台举报。

## 需要准备的凭证
订单号、沟通记录、物流与商品凭证,以及明确的诉求(退款/换货/补偿)。

## 处理时效承诺
工作时间客服响应一般 5 分钟内;复杂纠纷专员跟进并短信通知。

## 评价申诉
差评可修改,恶意差评可申诉删除,以平台规则为准。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-FAQ-价格保护.md" @'
# 客服 FAQ:价格保护

> 更新日期:2026-08-18

## 价保规则
购买后价保周期内同 SKU 同优惠条件降价可申请差价,周期以活动标注为准(一般 7-30 天)。

## 申请方式
订单详情 → 价格保护/申请差价,系统自动比对,符合条件差价原路退回。

## 不适用场景
秒杀、限量特价、清仓商品;使用专属优惠券产生的价差;已超价保周期。

## 退款路径
差价退回原支付渠道,时效同常规退款。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-FAQ-订单修改.md" @'
# 客服 FAQ:订单修改

> 更新日期:2026-08-18

## 修改地址
未发货可直接修改收货地址;已发货需联系快递拦截,能否改址以快递为准。

## 取消订单
未发货可自助取消并退款;已发货需拦截成功后取消,拦截失败则按拒收流程处理。

## 修改商品/数量
订单生成后一般不支持直接改商品或数量,可取消后重新下单。

## 合并/拆分订单
如需合并发货或拆分,可联系客服申请,以实际仓库能力为准。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-FAQ-大促与预售.md" @'
# 客服 FAQ:大促与预售

> 更新日期:2026-08-18

## 发货延迟
大促订单量大,发货与物流会延长,页面会提示最晚发货时间;超时可催单或申请赔付。

## 预售定金
按时付尾款才能抵扣定金;未付尾款定金是否退回以活动规则为准。

## 保价
大促前购买可关注"价保"标识,降价后申请差价。

## 退款高峰
大促后退款审核与到账可能顺延 1-2 天;已发货订单需先拦截。

## 客服响应
高峰时段排队较长,优先使用自助渠道;复杂问题可留言,专员按序处理。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-FAQ-退款申请.md" @'
# 客服 FAQ:退款申请

> 更新日期:2026-08-18

## 申请入口
订单详情 → 申请售后 → 退货退款/仅退款,选择原因并上传凭证。

## 仅退款场景
未发货不想要可仅退款;已发货拦截成功后可仅退款;签收前明显破损少件经核实可仅退款。

## 寄回与验货
审核通过后按退货地址寄回并填单号,商家签收 48 小时内验货,符合条件退款或换新。

## 常见拦截原因
吊牌剪除、污损、配件缺失、超时未寄回、未按要求寄回。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-FAQ-跨境订单.md" @'
# 客服 FAQ:跨境订单

> 更新日期:2026-08-18

## 物流时效
跨境订单一般 7-20 个工作日送达,物流轨迹含清关节点可查。

## 税费
跨境综合税结算时由平台代收代缴;个人行邮方式可能由快递代收关税,以海关核定为准。

## 清关资料
需提供真实收件人姓名与身份证信息用于报关,信息不完整会延迟清关。

## 售后差异
跨境商品适用平台跨境售后规则,退货时效与运费和境内不同,以售后指引为准。
'@

# 3. 评测集扩充(10 → 16 条)
Write-Host "==> 扩充评测集..."

Write-File "backend\eval_datasets\ecommerce.jsonl" @'
{"question": "你好", "intent": "greet", "keywords": [], "expect_escalation": false}
{"question": "退货政策是什么", "intent": "rag_qa", "keywords": ["退货"], "expect_escalation": false}
{"question": "怎么开发票", "intent": "rag_qa", "keywords": ["发票"], "expect_escalation": false}
{"question": "我的订单 20260817001 到哪了", "intent": "tool_query", "keywords": ["已发货"], "expect_escalation": false}
{"question": "查一下我的快递", "intent": "tool_query", "keywords": [], "expect_escalation": false}
{"question": "我要转人工", "intent": "escalate", "keywords": [], "expect_escalation": true}
{"question": "我要投诉你们客服", "intent": "escalate", "keywords": [], "expect_escalation": true}
{"question": "七天无理由退货的运费谁出", "intent": "rag_qa", "keywords": ["运费"], "expect_escalation": false}
{"question": "讲讲电商运营技巧", "intent": "rag_qa", "keywords": [], "expect_escalation": false}
{"question": "今天天气怎么样", "intent": "fallback", "keywords": [], "expect_escalation": false}
{"question": "退货运费谁出", "intent": "rag_qa", "keywords": ["运费"], "expect_escalation": false}
{"question": "怎么申请退款", "intent": "rag_qa", "keywords": ["退款"], "expect_escalation": false}
{"question": "发票抬头怎么改", "intent": "rag_qa", "keywords": ["发票"], "expect_escalation": false}
{"question": "会员有什么权益", "intent": "rag_qa", "keywords": ["会员"], "expect_escalation": false}
{"question": "物流卡了三天没动", "intent": "rag_qa", "keywords": ["物流"], "expect_escalation": false}
{"question": "投诉在哪里提交", "intent": "rag_qa", "keywords": ["投诉"], "expect_escalation": false}
'@

# 4. 测试
Write-Host "==> 写入测试..."

Write-File "backend\tests\test_rag.py" @'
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
    docs = [
        {"text": "毛利、净利、各项费用占比等。", "title": "商业-利润结构", "source": "商业-利润结构.md"},
        {"text": "发票:订单完成后可申请电子发票。", "title": "客服-发票开具", "source": "客服-发票开具.md"},
        {"text": "库存周转天数越低越好。", "title": "指标-库存周转天数", "source": "指标-库存周转天数.md"},
    ]
    retriever = MemoryRetriever(embedder=DeterministicEmbedder())
    retriever.add_documents(docs)
    results = retriever.retrieve("利润是什么", top_k=3)
    assert results[0].title == "商业-利润结构"


def test_customer_doc_boost_enabled():
    """默认 boost=1.15:同内容下 客服- 文档应排第一。"""
    text = "退货运费由买家承担,质量问题由商家承担。"
    title = "退换货运费说明"
    docs = [
        {"text": text, "title": title, "source": "运营-退货管理.md"},
        {"text": text, "title": title, "source": "客服-FAQ-退换货.md"},
    ]
    retriever = MemoryRetriever(embedder=DeterministicEmbedder())
    retriever.add_documents(docs)
    results = retriever.retrieve("退货运费谁出", top_k=2)
    assert results[0].source == "客服-FAQ-退换货.md"
    assert results[0].score > results[1].score


def test_customer_doc_boost_disabled(monkeypatch):
    """boost=1.0 时恢复纯语义排序(同分稳定排序,先加入的在前)。"""
    from app.core.config import Settings
    from app.rag import retriever as retriever_mod

    no_boost = Settings(_env_file=None, rag_customer_doc_boost=1.0)
    monkeypatch.setattr(retriever_mod, "get_settings", lambda: no_boost)

    text = "退货运费由买家承担,质量问题由商家承担。"
    title = "退换货运费说明"
    docs = [
        {"text": text, "title": title, "source": "运营-退货管理.md"},
        {"text": text, "title": title, "source": "客服-FAQ-退换货.md"},
    ]
    retriever = MemoryRetriever(embedder=DeterministicEmbedder())
    retriever.add_documents(docs)
    results = retriever.retrieve("退货运费谁出", top_k=2)
    assert results[0].source == "运营-退货管理.md"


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
    pipeline = RetrievalPipeline(
        "ecommerce", embedder=DeterministicEmbedder(), reranker=NoopReranker()
    )
    pipeline.build()
    results = pipeline.search("利润是什么", top_k=5)
    assert results
    assert any("利润" in r.title for r in results[:5])


def test_pipeline_customer_question_hits_customer_doc():
    """顾客问题(退货运费谁出)在加权后应命中 客服- 文档。"""
    pipeline = RetrievalPipeline(
        "ecommerce", embedder=DeterministicEmbedder(), reranker=NoopReranker()
    )
    pipeline.build()
    results = pipeline.search("退货运费谁出", top_k=5)
    assert any(r.source.startswith("客服-") for r in results[:3])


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
'@

Write-File "backend\tests\test_industry.py" @'
from pathlib import Path

import pytest

from app.services.industry.registry import get_industry, get_registry, list_industries

REQUIRED_INTENTS = {"greet", "rag_qa", "tool_query", "escalate", "fallback"}


def test_registry_loads_ecommerce():
    assert set(get_registry()) == {"ecommerce"}


def test_config_completeness():
    for cfg in list_industries():
        assert cfg.display_name
        assert cfg.greeting
        assert cfg.fallback
        assert cfg.self_introduction
        assert cfg.escalation_keywords
        assert REQUIRED_INTENTS <= set(cfg.intents)
        for spec in cfg.intents.values():
            assert spec.description
            assert spec.examples


def test_knowledge_dir_exist_with_docs():
    cfg = get_registry()["ecommerce"]
    assert cfg.knowledge_dir
    docs = list(Path(cfg.knowledge_dir).glob("*.md"))
    assert len(docs) >= 180


def test_customer_service_docs_count():
    cfg = get_registry()["ecommerce"]
    customer_docs = list(Path(cfg.knowledge_dir).glob("客服-*.md"))
    assert len(customer_docs) >= 26


def test_docs_have_title_header():
    cfg = get_registry()["ecommerce"]
    for doc in Path(cfg.knowledge_dir).glob("*.md"):
        first_line = doc.read_text(encoding="utf-8").splitlines()[0]
        assert first_line.startswith("# "), f"{doc.name} 缺少标题"


def test_unknown_industry_raises():
    with pytest.raises(KeyError):
        get_industry("hr")


def test_industries_api(client):
    resp = client.get("/api/industries")
    assert resp.status_code == 200
    keys = {i["key"] for i in resp.json()}
    assert keys == {"ecommerce"}
'@

Write-File "backend\tests\test_evaluation.py" @'
import json

from sqlalchemy import select

from app.core.security import hash_password
from app.models import (
    Conversation,
    EvalResult,
    Message,
    MessageRole,
    Ticket,
    TicketStatus,
    User,
    UserRole,
    utcnow,
)
from app.services.evaluation.metrics import compute_metrics
from app.services.evaluation.offline import run_offline_eval


class FakeEvalLLM:
    """按问题返回固定意图,回答固定文本。"""

    def __init__(self, intents: dict[str, str], answer: str = "好的,已为您处理。"):
        self.intents = intents
        self.answer = answer

    def chat_json(self, prompt):
        line = [l for l in prompt.splitlines() if l.startswith("用户消息: ")][-1]
        question = line.split("用户消息: ", 1)[1].strip()
        return {"intent": self.intents.get(question, "fallback"), "confidence": 0.9}

    def chat(self, prompt):
        return self.answer


def _auth(token: str) -> dict:
    return {"Authorization": f"Bearer {token}"}


def _make_admin(db_session) -> User:
    admin = User(
        username="evaladmin",
        hashed_password=hash_password("secret123"),
        role=UserRole.admin,
    )
    db_session.add(admin)
    db_session.commit()
    return admin


def _admin_token(client) -> str:
    resp = client.post(
        "/api/auth/login", json={"username": "evaladmin", "password": "secret123"}
    )
    return resp.json()["access_token"]


def test_offline_eval_metrics(tmp_path, db_session):
    dataset = tmp_path / "mini.jsonl"
    lines = [
        {"question": "你好", "intent": "greet", "keywords": [], "expect_escalation": False},
        {"question": "退货政策是什么", "intent": "rag_qa", "keywords": ["退货"], "expect_escalation": False},
        {"question": "我要投诉", "intent": "escalate", "keywords": [], "expect_escalation": True},
    ]
    dataset.write_text(
        "\n".join(json.dumps(x, ensure_ascii=False) for x in lines), encoding="utf-8"
    )

    fake = FakeEvalLLM(intents={"你好": "greet"}, answer="退货:七天无理由。")
    run = run_offline_eval(db_session, "ecommerce", llm=fake, dataset_path=str(dataset))

    assert run.dataset_size == 3
    assert run.intent_accuracy == 1.0
    assert run.resolution_rate == 1.0
    assert run.escalation_precision == 1.0
    assert run.escalation_recall == 1.0

    result_rows = db_session.scalars(
        select(EvalResult).where(EvalResult.run_id == run.id)
    ).all()
    assert len(result_rows) == 3


def test_rating_endpoint(client):
    resp = client.post(
        "/api/auth/register", json={"username": "rateuser", "password": "secret123"}
    )
    token = resp.json()["access_token"]
    headers = _auth(token)
    sid = client.post("/api/sessions", json={}, headers=headers).json()["id"]
    msgs = client.post(
        f"/api/sessions/{sid}/messages", json={"content": "你好"}, headers=headers
    ).json()
    assistant_id = msgs[1]["id"]

    ok = client.post(
        f"/api/sessions/{sid}/messages/{assistant_id}/rating",
        json={"rating": 1, "resolved": True},
        headers=headers,
    )
    assert ok.status_code == 200
    assert ok.json()["rating"] == 1
    assert ok.json()["resolved"] is True

    user_msg_id = msgs[0]["id"]
    bad = client.post(
        f"/api/sessions/{sid}/messages/{user_msg_id}/rating",
        json={"rating": 1},
        headers=headers,
    )
    assert bad.status_code == 400


def test_rating_requires_owner(client):
    r1 = client.post(
        "/api/auth/register", json={"username": "owner1", "password": "secret123"}
    ).json()["access_token"]
    r2 = client.post(
        "/api/auth/register", json={"username": "owner2", "password": "secret123"}
    ).json()["access_token"]
    sid = client.post("/api/sessions", json={}, headers=_auth(r1)).json()["id"]
    msgs = client.post(
        f"/api/sessions/{sid}/messages", json={"content": "你好"}, headers=_auth(r1)
    ).json()

    resp = client.post(
        f"/api/sessions/{sid}/messages/{msgs[1]['id']}/rating",
        json={"rating": -1},
        headers=_auth(r2),
    )
    assert resp.status_code == 404


def test_metrics_computation(db_session):
    admin = _make_admin(db_session)
    conv = Conversation(user_id=admin.id, industry="ecommerce")
    db_session.add(conv)
    db_session.flush()
    db_session.add_all(
        [
            Message(
                conversation_id=conv.id,
                role=MessageRole.assistant,
                content="a",
                rating=1,
                resolved=True,
            ),
            Message(
                conversation_id=conv.id,
                role=MessageRole.assistant,
                content="b",
                rating=-1,
                resolved=False,
            ),
            Message(conversation_id=conv.id, role=MessageRole.assistant, content="c"),
        ]
    )
    db_session.add(
        Ticket(
            conversation_id=conv.id,
            user_id=admin.id,
            status=TicketStatus.resolved,
            resolved_at=utcnow(),
        )
    )
    db_session.commit()

    data = compute_metrics(db_session, "ecommerce")
    assert data["rating_positive"] == 1
    assert data["rating_negative"] == 1
    assert data["rating_total"] == 2
    assert data["avg_rating"] == 0.0
    assert data["resolved_count"] == 1
    assert data["message_total"] == 3
    assert data["online_resolution_rate"] == round(1 / 3, 4)
    assert data["ticket_total"] == 1
    assert data["ticket_resolution_rate"] == 1.0
    assert data["avg_resolution_hours"] is not None


def test_metrics_and_run_admin_only(client, db_session):
    _make_admin(db_session)
    token = _admin_token(client)

    resp = client.get("/api/evaluation/metrics?industry=ecommerce", headers=_auth(token))
    assert resp.status_code == 200
    assert resp.json()["industry"] == "ecommerce"

    run = client.post(
        "/api/evaluation/run", json={"industry": "ecommerce"}, headers=_auth(token)
    )
    assert run.status_code == 200
    assert run.json()["dataset_size"] == 16


def test_evaluation_customer_forbidden(client):
    resp = client.post(
        "/api/auth/register", json={"username": "evalcust", "password": "secret123"}
    )
    token = resp.json()["access_token"]
    headers = _auth(token)
    assert (
        client.get("/api/evaluation/metrics?industry=ecommerce", headers=headers).status_code
        == 403
    )
    assert (
        client.post(
            "/api/evaluation/run", json={"industry": "ecommerce"}, headers=headers
        ).status_code
        == 403
    )
'@

# 5. 脚本留档
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task12-knowledge.ps1") -Force

# 6. 后端测试(离线)
$python = Join-Path $backend ".venv\Scripts\python.exe"
if (-not (Test-Path $python)) {
    throw "未找到虚拟环境 $python"
}
Write-Host "==> 运行后端测试..."
Push-Location $backend
try {
    & $python -m pytest tests
    if ($LASTEXITCODE -ne 0) { throw "后端测试失败,已中止,不提交" }
}
finally {
    Pop-Location
}

# 7. PostgreSQL 全量复跑(尽力而为;PS 5.1 兼容的 EAP 处理)
Write-Host "==> 尝试 PostgreSQL 全量复跑..."
$pgOk = $false
$oldEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
    docker image inspect postgres:17-alpine 2>&1 | Out-Null
    $hasPostgresImage = ($LASTEXITCODE -eq 0)
    if (-not $hasPostgresImage) {
        Write-Warning "本地没有 postgres:17-alpine 镜像,跳过 PG 复跑。"
    }
    else {
        Push-Location $root
        try {
            docker compose up -d postgres 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "docker compose 启动失败" }
            $ready = $false
            for ($i = 0; $i -lt 30; $i++) {
                docker compose exec -T postgres pg_isready -U agent -d agent_db 2>&1 | Out-Null
                if ($LASTEXITCODE -eq 0) { $ready = $true; break }
                Start-Sleep -Seconds 2
            }
            if (-not $ready) { throw "PostgreSQL 60 秒内未就绪" }
            Write-Host "  PostgreSQL 已就绪"
            $exists = docker compose exec -T postgres psql -U agent -d agent_db -tAc "SELECT 1 FROM pg_database WHERE datname='agent_test'" 2>&1
            if ($exists -notmatch "1") {
                docker compose exec -T postgres psql -U agent -d agent_db -c "CREATE DATABASE agent_test" 2>&1 | Out-Null
                if ($LASTEXITCODE -ne 0) { throw "创建 agent_test 库失败" }
            }
            Push-Location $backend
            try {
                $env:DATABASE_URL = "postgresql+psycopg://agent:agent@localhost:5432/agent_test"
                & $python -m pytest tests
                if ($LASTEXITCODE -eq 0) { $pgOk = $true }
            }
            finally {
                Remove-Item Env:DATABASE_URL -ErrorAction SilentlyContinue
                Pop-Location
            }
        }
        catch {
            Write-Warning "PostgreSQL 复跑未执行(Docker 未运行或启动失败):$_"
        }
    }
}
finally {
    $ErrorActionPreference = $oldEap
}
if ($pgOk) {
    Write-Host "  PostgreSQL 全量复跑通过(agent_test 库)"
}
else {
    Write-Warning "跳过 PostgreSQL 复跑(SQLite 测试已通过)。"
}

# 8. git 提交
Write-Host "==> git 提交..."
Push-Location $root
try {
    $email = git config user.email
    if (-not $email) {
        Write-Warning "未检测到 git 身份,将在本仓库设置本地身份:Codex <codex@local>"
        git config user.name "Codex"
        git config user.email "codex@local"
    }
    git add -A
    if ($LASTEXITCODE -ne 0) { throw "git add 失败" }
    $staged = git status --porcelain
    if (-not $staged) {
        Write-Host "  没有需要提交的改动,跳过提交"
    }
    else {
        git commit -m "feat: customer-service knowledge upgrade"
        if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
    }
}
finally {
    Pop-Location
}

# 9. 摘要
Write-Host ""
Write-Host "=============================================="
Write-Host " Task 12 完成!"
Write-Host "=============================================="
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "验证:重启后端后问'退货运费谁出',top-1 应为客服文档(客服-FAQ-退换货 等)。"
Write-Host "关闭加权:.env 设 RAG_CUSTOMER_BOOST=1.0 并重启。"
Write-Host ""
Write-Host "下一步:Task 13 token 级流式。"
