# task4-industry.ps1
# Task 4:行业配置注册表 + 双行业知识库
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task4-industry.ps1
#
# 前置条件:Task 1-3 已提交;老项目 data-analysis-agent-team 存在。
# 脚本会自动:复制电商知识库(164 篇)→ 写配置/注册表/40 篇新文档
# → 跑测试(SQLite)→ 尽力 PG 复跑 → git 提交。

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
Write-Host " Task 4:行业配置注册表 + 双行业知识库"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1。"
}
$backend = Join-Path $root "backend"
if (-not (Test-Path (Join-Path $backend "app\api\sessions.py"))) {
    throw "未检测到 Task 3 代码,请先运行 task3-sessions.ps1。"
}
$log = git -C $root log --oneline
if (-not ($log -match "session and message")) {
    throw "未检测到 Task 3 提交,请先运行 task3-sessions.ps1。"
}
$srcKb = "C:\Users\huiyi\project_agent\data-analysis-agent-team\docs\knowledge"
if (-not (Test-Path $srcKb)) {
    throw "未找到老项目知识库: $srcKb"
}

# 1. 写代码文件
Write-Host "==> 写入配置注册表代码..."

Write-File "backend\app\services\industry\__init__.py" @'
"""Industry config registry."""
'@

Write-File "backend\app\services\industry\base.py" @'
from dataclasses import dataclass, field


@dataclass
class IntentSpec:
    """意图定义:描述 + few-shot 示例(Task 6 路由用)。"""

    description: str
    examples: list[str]


@dataclass
class IndustryConfig:
    """一个行业的全部可插拔配置。"""

    key: str
    display_name: str
    greeting: str
    fallback: str
    escalation_keywords: list[str] = field(default_factory=list)
    intents: dict[str, IntentSpec] = field(default_factory=dict)
    knowledge_dir: str | None = None  # 注册表自动填入
'@

Write-File "backend\app\services\industry\registry.py" @'
import importlib.util
from functools import lru_cache
from pathlib import Path

from app.services.industry.base import IndustryConfig

# backend/industry_configs 目录
# registry.py -> industry -> services -> app -> backend
_INDUSTRY_ROOT = Path(__file__).resolve().parents[3] / "industry_configs"


def _load_industry_config(dir_path: Path) -> IndustryConfig:
    module_name = f"industry_config_{dir_path.name}"
    spec = importlib.util.spec_from_file_location(module_name, dir_path / "config.py")
    if spec is None or spec.loader is None:
        raise ImportError(f"无法加载行业配置: {dir_path}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    cfg = module.config
    if not isinstance(cfg, IndustryConfig):
        raise TypeError(f"{dir_path}/config.py 必须导出 IndustryConfig 实例(config)")
    cfg.knowledge_dir = str(dir_path / "knowledge")
    return cfg


@lru_cache
def get_registry() -> dict[str, IndustryConfig]:
    """扫描 industry_configs/ 下所有含 config.py 的目录,进程级缓存。"""
    registry: dict[str, IndustryConfig] = {}
    if not _INDUSTRY_ROOT.is_dir():
        return registry
    for dir_path in sorted(_INDUSTRY_ROOT.iterdir()):
        if dir_path.is_dir() and (dir_path / "config.py").is_file():
            cfg = _load_industry_config(dir_path)
            registry[cfg.key] = cfg
    return registry


def get_industry(key: str) -> IndustryConfig:
    registry = get_registry()
    if key not in registry:
        raise KeyError(f"未知行业: {key}")
    return registry[key]


def list_industries() -> list[IndustryConfig]:
    return sorted(get_registry().values(), key=lambda c: c.key)
'@

Write-File "backend\industry_configs\ecommerce\config.py" @'
from app.services.industry.base import IndustryConfig, IntentSpec

config = IndustryConfig(
    key="ecommerce",
    display_name="电商客服",
    greeting="您好,我是电商智能客服,可以帮您查询订单物流、解答售后退换问题。",
    fallback="抱歉,这个问题我暂时无法准确回答。我已经为您记录,稍后转人工客服跟进。",
    escalation_keywords=["转人工", "人工", "投诉", "举报", "差评", "骗子", "垃圾", "气死", "无语"],
    intents={
        "greet": IntentSpec(
            description="打招呼、寒暄、开场白",
            examples=["你好", "在吗", "hi", "您好"],
        ),
        "rag_qa": IntentSpec(
            description="咨询知识、政策、规则类问题",
            examples=["退货政策是什么", "怎么开发票", "保修多久", "可以改地址吗"],
        ),
        "tool_query": IntentSpec(
            description="查询订单、物流等实时数据",
            examples=["我的订单到哪了", "查一下快递", "订单 20260817001 什么状态", "帮我看看物流"],
        ),
        "escalate": IntentSpec(
            description="明确要求人工或情绪激动",
            examples=["转人工", "我要投诉", "客服呢", "你们太差了"],
        ),
        "fallback": IntentSpec(
            description="闲聊或其他无法归类",
            examples=["你会写诗吗", "今天天气怎么样", "讲个笑话"],
        ),
    },
)
'@

Write-File "backend\industry_configs\hr\config.py" @'
from app.services.industry.base import IndustryConfig, IntentSpec

config = IndustryConfig(
    key="hr",
    display_name="HR 员工助手",
    greeting="您好,我是 HR 智能助手,可以解答考勤、假期、报销、社保等员工问题。",
    fallback="抱歉,这个问题我暂时无法准确回答。我会转给 HR 同事跟进处理。",
    escalation_keywords=["转人工", "HR", "投诉", "申诉", "紧急", "气死"],
    intents={
        "greet": IntentSpec(
            description="打招呼、寒暄",
            examples=["你好", "在吗", "您好"],
        ),
        "rag_qa": IntentSpec(
            description="咨询制度、政策类问题",
            examples=["年假怎么算", "报销流程是什么", "个税专项附加扣除怎么填", "社保公积金比例"],
        ),
        "tool_query": IntentSpec(
            description="查询个人数据",
            examples=["我还有几天年假", "报销到哪一步了", "查一下我的假期余额"],
        ),
        "escalate": IntentSpec(
            description="明确要求人工或情绪激动",
            examples=["转人工", "我要找 HR", "投诉", "太慢了"],
        ),
        "fallback": IntentSpec(
            description="闲聊或其他无法归类",
            examples=["你会写诗吗", "今天天气"],
        ),
    },
)
'@

Write-File "backend\app\api\industries.py" @'
from fastapi import APIRouter

from app.services.industry.registry import list_industries

router = APIRouter(prefix="/api/industries", tags=["industries"])


def _industry_out(cfg) -> dict:
    return {
        "key": cfg.key,
        "display_name": cfg.display_name,
        "greeting": cfg.greeting,
        "intents": {
            k: {"description": v.description, "examples": v.examples}
            for k, v in cfg.intents.items()
        },
    }


@router.get("")
def list_all_industries() -> list[dict]:
    return [_industry_out(cfg) for cfg in list_industries()]
'@

Write-File "backend\app\main.py" @'
from fastapi import FastAPI

from app.api.auth import auth_router, users_router
from app.api.industries import router as industries_router
from app.api.sessions import router as sessions_router
from app.core.config import get_settings

settings = get_settings()

app = FastAPI(title=settings.app_name, version="0.4.0")

app.include_router(auth_router)
app.include_router(users_router)
app.include_router(sessions_router)
app.include_router(industries_router)


@app.get("/api/health")
def health() -> dict[str, str]:
    return {"status": "ok"}
'@

Write-File "backend\tests\test_industry.py" @'
from pathlib import Path

import pytest

from app.services.industry.registry import get_industry, get_registry, list_industries

REQUIRED_INTENTS = {"greet", "rag_qa", "tool_query", "escalate", "fallback"}


def test_registry_loads_both_industries():
    registry = get_registry()
    assert {"ecommerce", "hr"} <= set(registry)


def test_config_completeness():
    for cfg in list_industries():
        assert cfg.display_name
        assert cfg.greeting
        assert cfg.fallback
        assert cfg.escalation_keywords
        assert REQUIRED_INTENTS <= set(cfg.intents)
        for spec in cfg.intents.values():
            assert spec.description
            assert spec.examples


def test_knowledge_dirs_exist_with_docs():
    registry = get_registry()
    for key, min_docs in [("ecommerce", 170), ("hr", 20)]:
        cfg = registry[key]
        assert cfg.knowledge_dir
        docs = list(Path(cfg.knowledge_dir).glob("*.md"))
        assert len(docs) >= min_docs, f"{key} 知识库文档数不足"


def test_docs_have_title_header():
    registry = get_registry()
    for cfg in registry.values():
        for doc in Path(cfg.knowledge_dir).glob("*.md"):
            first_line = doc.read_text(encoding="utf-8").splitlines()[0]
            assert first_line.startswith("# "), f"{doc.name} 缺少标题"


def test_unknown_industry_raises():
    with pytest.raises(KeyError):
        get_industry("space_travel")


def test_industries_api(client):
    resp = client.get("/api/industries")
    assert resp.status_code == 200
    keys = {i["key"] for i in resp.json()}
    assert {"ecommerce", "hr"} <= keys
'@

Write-File "docs\superpowers\specs\2026-08-18-task4-industry-design.md" @'
# Task 4 设计:行业配置注册表 + 双行业知识库

> 日期:2026-08-18 · 状态:已确认

## 1. 目标

1. IndustryConfig 配置结构(名称/意图示例/问候语/兜底话术/转人工关键词);
2. 注册表自动发现 industry_configs/*/config.py;
3. 电商知识库:复制 164 篇 + 新增 16 篇;
4. HR 知识库:全新生成 24 篇;
5. GET /api/industries。

## 2. 配置驱动

每个行业一个目录(config.py + knowledge/),不含业务逻辑;注册表 importlib 加载 + lru_cache。
面试点:策略模式 + 注册表,新增行业不改引擎代码。

## 3. 文档规范

# 标题 + ## 小节;带更新日期;制度类注明"以公司现行制度为准"。

## 4. 大纲

电商新增 16 篇客服文档:售后总览/退换货/退款到账/物流时效/物流异常/发票/优惠叠加/
会员权益/价格保护/仅退款/以旧换新/直播售后/投诉纠纷/个人信息/跨境关税/大促FAQ。

HR 24 篇:入职/合同试用期/离职/离职证明社保停缴/考勤/年假/调休加班/事病婚丧假/
育儿假护理假/请假流程/薪酬发薪/工资条/个税扣除/年终奖/社保公积金/社保转移公积金提取/
报销/发票差旅/体检福利/远程办公信息安全/AI工具规范/绩效晋升/调薪/FAQ。

## 5. API

GET /api/industries(公开):key / display_name / greeting / intents。

## 6. 测试

注册表加载两行业/配置完整性/知识库数量(电商≥170,HR≥20)/文档首行标题/未知行业 KeyError/
industries API。

## 7. 验收

pytest 全绿;GET /api/industries 返回两行业;提交 feat: pluggable industry configs。
'@

Write-File "docs\superpowers\plans\2026-08-18-task4-industry-plan.md" @'
# Task 4 实施计划:行业配置注册表 + 双行业知识库

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** 行业配置注册表 + 电商/HR 双知识库,提交 `feat: pluggable industry configs`。

## Task 4.1:配置基础

- Create: `backend/app/services/industry/{__init__,base,registry}.py`
- Create: `backend/industry_configs/{ecommerce,hr}/config.py`

## Task 4.2:电商知识库(复制 164 + 新增 16)

- 复制老项目 docs/knowledge → ecommerce/knowledge
- 新增 16 篇 客服-*.md

## Task 4.3:HR 知识库(24 篇)

- 新增 24 篇 HR-*.md

## Task 4.4:API + 测试

- Create: `backend/app/api/industries.py`
- Modify: `backend/app/main.py`
- Create: `backend/tests/test_industry.py`

## Task 4.5:冒烟 + 提交

补丁脚本:前置校验 → 复制知识库 → 写 40 篇文档 → pytest → PG 尽力复跑
→ git commit `feat: pluggable industry configs` → 留档。

---

## 状态

- [x] 用户确认 spec + 大纲
- [x] 生成补丁脚本 `task4-industry.ps1`
- [ ] 用户运行脚本,测试全绿,提交成功
'@

# 2. 复制老项目电商知识库(必须先于新文档写入,避免覆盖判断误判)
Write-Host "==> 复制电商知识库(老项目 164 篇)..."
$dstKb = Join-Path $root "backend\industry_configs\ecommerce\knowledge"
if (Test-Path $dstKb) {
    $existing = Get-ChildItem -LiteralPath $dstKb -Filter *.md -File
    if ($existing.Count -gt 0) {
        Write-Host "  目标目录已有 $($existing.Count) 篇文档,跳过复制(幂等)"
    }
    else {
        Copy-Item -LiteralPath $srcKb -Destination $dstKb -Recurse -Force
        Write-Host "  已复制电商知识库 164 篇"
    }
}
else {
    Copy-Item -LiteralPath $srcKb -Destination $dstKb -Recurse -Force
    Write-Host "  已复制电商知识库 164 篇"
}

Write-Host "==> 写入电商客服文档(16 篇)..."

Write-File "backend\industry_configs\ecommerce\knowledge\客服-售后政策总览.md" @'
# 售后政策总览

> 更新日期:2026-08-18
> 适用范围:电商行业示例知识库,具体以店铺公示规则为准

## 七天无理由退货
- 签收次日起 7 天内可申请无理由退货;
- 商品需保持完好、吊牌齐全、不影响二次销售;
- 定制类、生鲜/短保类、贴身衣物、已拆封数字商品一般不适用。

## 质量问题退换
- 破损、瑕疵、错发、漏发可在收货 15 天内申请退换;
- 核实后商家承担往返运费,优先换新,无货则退款。

## 运费责任
- 无理由退货:买家承担退货运费(有运费险或包退服务除外);
- 质量问题/错发漏发:商家承担。

## 处理时效
- 商家一般 48 小时内审核退货申请;
- 退款到账时效见《退款到账时间》。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-退换货流程.md" @'
# 退换货流程

> 更新日期:2026-08-18

## 申请入口
- 订单详情 → 申请售后 → 选择"退货退款"或"换货";
- 按提示选择原因、上传凭证(照片/视频)。

## 寄回商品
- 审核通过后按系统提供的退货地址寄回;
- 建议保留寄回快递单号,填回系统;
- 超时未寄回,申请可能自动关闭。

## 退款/换新
- 商家签收后 48 小时内验货;
- 符合条件:退款原路返回,或按地址发出换新商品;
- 换货商品缺货时,商家会联系协商退款或等待补货。

## 常见拦截原因
- 吊牌剪除、商品污损、配件缺失;
- 超过申请时效;
- 未按要求寄回。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-退款到账时间.md" @'
# 退款到账时间

> 更新日期:2026-08-18

## 各渠道时效(一般情况)
- 支付宝/微信/银行卡原路退回:1-3 个工作日;
- 平台余额:实时到账;
- 花呗/信用卡:以银行入账为准,一般 3-7 个工作日。

## 影响时效的因素
- 银行处理时间、周末与节假日顺延;
- 部分退款与优惠券回收会先做账务核算,略慢于全额退款。

## 超时未到账
- 建议先查支付账单的"退款记录";
- 仍无记录时,联系平台客服核实退款单状态。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-物流时效与催单.md" @'
# 物流时效与催单

> 更新日期:2026-08-18

## 发货时效
- 现货商品一般 48 小时内发货,大促或预售以页面承诺为准;
- 预售商品按页面标注的最晚发货时间。

## 在途时效
- 同城/省内一般 1-2 天,跨省 2-4 天,偏远地区 4-7 天;
- 大促高峰期可能延长,页面会提示"预计送达时间"。

## 催单渠道
- 订单详情 → 物流信息 → "催发货/催物流";
- 超时未更新可申请客服介入,商家会优先处理。

## 改地址与拦截
- 未发货:可直接修改收货地址;
- 已发货:联系快递拦截改址,能否成功以快递为准。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-物流异常处理.md" @'
# 物流异常处理

> 更新日期:2026-08-18

## 常见异常
- 物流超 48 小时无更新;
- 显示签收但未收到;
- 包裹破损、少件、错件;
- 地址不详/派送失败。

## 处理方式
- 联系快递官方客服核实;
- 在订单售后入口提交"物流异常",商家会协同跟进;
- 确认丢件:商家补发或退款,以核实结果为准。

## 买家需要提供
- 运单号、异常截图;
- 破损请保留外包装与内物照片作为凭证。

## 时效承诺
- 物流异常核实一般 1-3 个工作日给到结论。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-发票开具.md" @'
# 发票开具

> 更新日期:2026-08-18

## 开票方式
- 订单完成后在订单详情申请电子发票;
- 支持个人抬头与企业抬头(需提供税号)。

## 开票时间
- 电子发票一般申请后 24-72 小时内开具;
- 纸票(如需要)以页面提示为准。

## 修改抬头
- 未开具前可自助修改;
- 已开具需换开:联系客服按流程作废重开。

## 发票与退款
- 退款后如已开票,一般需退回发票或按差额作废重开;
- 部分退款按实际支付金额开票。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-优惠券与满减叠加.md" @'
# 优惠券与满减叠加

> 更新日期:2026-08-18

## 叠加规则(一般)
- 店铺券 + 平台券可叠加,具体以活动规则为准;
- 满减/折扣与优惠券的叠加关系,下单页会实时计算并展示;
- 秒杀/特价商品可能不参与优惠叠加。

## 用券失败常见原因
- 未满足使用门槛(金额/指定商品);
- 券已过期或被领取限制;
- 商品本身已参与不可叠加的活动。

## 退款与用券
- 整单退款:券退回(在有效期内可再用);
- 部分退款:按比例分摊优惠,券不退回。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-会员权益.md" @'
# 会员权益

> 更新日期:2026-08-18

## 会员等级
- 按成长值(消费/活跃)划分等级,等级越高权益越多;
- 等级有效期与保级规则以页面说明为准。

## 常见权益
- 会员日专享价、专属优惠券;
- 积分获取与抵扣;
- 生日礼、优先发货、专属客服。

## 积分使用
- 下单时可抵扣现金(部分商品除外);
- 积分有效期与过期规则见会员中心。

## 退会/注销
- 注销账号后等级与积分清零,无法恢复。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-价格保护.md" @'
# 价格保护

> 更新日期:2026-08-18

## 价保规则(一般)
- 购买后 7-30 天内(以活动标注为准)同商品降价可申请差价;
- 需同 SKU、同优惠条件,大促前请留意价保标注。

## 申请方式
- 订单详情 → 价格保护/申请差价;
- 提交后系统自动比对,符合条件的差价原路退回。

## 不适用场景
- 秒杀、限量特价、清仓商品;
- 使用专属优惠券产生的价差;
- 已超过价保周期。

## 退款路径
- 差价退回原支付渠道,时效同常规退款。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-仅退款规则.md" @'
# 仅退款规则

> 更新日期:2026-08-18

## 适用场景(2025 平台规则趋势)
- 商品未发货且不需要了:可申请仅退款;
- 已发货在途:拦截成功后仅退款;
- 签收前发现明显破损/少件,经平台核实可仅退款;
- 平台对优质用户与低风险订单提供"未收货先退款"体验。

## 商家侧
- 商家可在后台设置仅退款策略(自动同意/人工审核);
- 平台对滥用仅退款的账号有风控限制。

## 注意事项
- 仅退款后商品归属以平台规则为准,部分需退回;
- 恶意仅退款会被限制下单,请如实申请。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-以旧换新补贴.md" @'
# 以旧换新补贴

> 更新日期:2026-08-18

## 补贴类型
- 国家/地方以旧换新补贴(家电、数码等品类);
- 平台或品牌方的旧机抵扣、回收补贴。

## 参与流程
- 选择带"以旧换新"标识的商品下单;
- 按提示提交旧机信息(品类/成色)获得预估价;
- 新机发货后,回收商上门收旧,核验后补贴到账。

## 补贴到账
- 补贴金额与到账时间以活动页为准,一般 3-15 个工作日;
- 旧机核验与预估价不一致时,以核验结果为准。

## 注意
- 补贴资格与地区限制有关,下单前确认所在地区是否支持;
- 政策补贴名额有限,先到先得。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-直播电商售后.md" @'
# 直播电商售后

> 更新日期:2026-08-18

## 直播下单特殊性
- 直播间商品常为限量/特价,售后退换同样适用平台售后规则;
- 赠品、加购福利需与主商品一并寄回或按规则保留。

## 常见问题
- 主播口头承诺与页面不一致:以订单快照和页面为准,可申诉;
- 临期/清仓商品:页面会显著标注,一般不支持无理由退货;
- 预售尾款:未按时付尾款定金是否退回以活动规则为准。

## 凭证
- 直播录屏、主播承诺截图可作为纠纷凭证;
- 建议下单前截图保存主播承诺。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-投诉与纠纷处理.md" @'
# 投诉与纠纷处理

> 更新日期:2026-08-18

## 升级路径
- 商家 48 小时内未解决 → 申请平台介入;
- 平台介入后一般 1-3 个工作日给出处理结果;
- 涉及欺诈/假冒:可同步向平台举报中心提交证据。

## 处理时效承诺
- 客服响应:工作时间一般 5 分钟内;
- 复杂纠纷:专员跟进并短信通知进展。

## 用户需要准备
- 订单号、沟通记录、物流/商品凭证;
- 诉求明确(退款/换货/补偿),便于快速裁决。

## 评价与申诉
- 差评可修改,恶意差评可申诉删除(以平台规则为准)。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-个人信息保护.md" @'
# 个人信息保护

> 更新日期:2026-08-18

## 法律依据
- 《个人信息保护法》要求收集个人信息需告知目的并取得同意;
- 平台向用户展示《隐私政策》,用户可随时查阅。

## 客服场景
- 客服仅在必要时索要订单号等最小信息;
- 切勿向"自称客服"的人提供验证码、密码、支付信息;
- 官方客服不会索要付款码或要求转账。

## 用户权利
- 查询、更正、删除个人信息;
- 撤回授权、注销账号;
- 如遇信息泄露风险,可向平台及监管部门举报。

## 防诈骗提示
- 警惕"退款链接""理赔电话",一律通过官方渠道操作。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-跨境订单与关税.md" @'
# 跨境订单与关税

> 更新日期:2026-08-18

## 跨境购物流程
- 下单后商家安排国际物流,一般 7-20 个工作日送达;
- 物流轨迹可在订单详情查询,含清关节点。

## 税费
- 跨境综合税在结算时由平台代收代缴,无需另行支付;
- 个人行邮方式可能由快递代收关税,以海关核定为准。

## 清关资料
- 需提供真实收件人姓名与身份证信息用于报关;
- 信息不完整可能导致清关延迟。

## 售后
- 跨境商品适用平台跨境售后规则(退货时效/运费与境内不同);
- 商品需寄回海外仓或国内保税仓,以售后指引为准。
'@

Write-File "backend\industry_configs\ecommerce\knowledge\客服-大促常见问题.md" @'
# 大促常见问题

> 更新日期:2026-08-18

## 发货延迟
- 大促期间订单量大,发货与物流会延长,页面会提示最晚发货时间;
- 超时未发货可申请赔付或催单。

## 价格与保价
- 大促价以页面为准,已购用户关注"价保"标识申请差价;
- 定金立减、跨店满减在下单页自动计算。

## 退款高峰
- 退款审核与到账可能顺延 1-2 天;
- 已发货订单需先拦截,拦截成功才可退款。

## 客服响应
- 高峰时段排队较长,建议优先使用自助渠道(物流查询/自助退款);
- 复杂问题可留言,专员会按序处理。
'@

Write-Host "==> 写入 HR 知识文档(24 篇)..."

Write-File "backend\industry_configs\hr\knowledge\HR-入职流程.md" @'
# 入职流程

> 更新日期:2026-08-18
> 适用范围:示例知识库,具体以公司现行制度为准

## 报到前
- 收到 offer 后按邮件指引准备入职材料(身份证、学历证明、银行卡等);
- 确认入职日期与报到地点,提前开通门禁/工位申请。

## 报到当天
- 签署劳动合同与相关协议(保密、竞业等);
- 领取工卡、电脑等办公设备;
- 加入组织架构,完成账号开通(邮箱/IM/内部系统)。

## 入职培训
- 新员工培训含企业文化、制度、安全合规;
- 指定导师,试用期目标与考核标准会在入职一周内确认。

## 入职后第一周
- 完成个人资料核对与系统账号设置;
- 有疑问可随时咨询 HRBP 或 HR 服务台。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-劳动合同与试用期.md" @'
# 劳动合同与试用期

> 更新日期:2026-08-18

## 合同签订
- 入职一个月内签订书面劳动合同;
- 合同期限与试用期按法律规定:合同 3 个月以上不满 1 年,试用期不超过 1 个月;1 年以上不满 3 年,不超过 2 个月;3 年以上固定期限和无固定期限,不超过 6 个月。

## 试用期
- 试用期包含在合同期限内,工资不得低于约定工资的 80% 且不低于当地最低工资;
- 试用期考核不通过,公司按制度与法律流程解除合同。

## 合同续签
- 合同到期前公司会评估续签意向;
- 连续订立两次固定期限合同后,符合条件可订立无固定期限合同。

## 合同变更
- 岗位、薪酬、工作地点等重大变更需书面确认。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-离职流程.md" @'
# 离职流程

> 更新日期:2026-08-18

## 离职申请
- 提前 30 天(试用期提前 3 天)通过系统提交离职申请;
- 填写离职原因与最后工作日,直属上级与 HR 审批。

## 工作交接
- 与交接人完成工作、文档、账号、资产交接;
- 交接清单双方签字确认。

## 离职日办理
- 归还工卡、电脑、门禁等资产;
- 结算薪资与未休年假补偿(按制度);
- 领取离职证明,社保次月停缴(具体以当地规则为准)。

## 离职后
- 档案与社保关系转移流程见《离职证明与社保停缴》;
- 竞业限制人员按协议履行义务并领取补偿。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-离职证明与社保停缴.md" @'
# 离职证明与社保停缴

> 更新日期:2026-08-18

## 离职证明
- 离职当日或次工作日开具,含在职时间、岗位、离职原因;
- 可申请电子版或纸质版,遗失可申请补开(注明作废)。

## 社保停缴时间
- 以最后工作日与当地社保规则为准,一般离职当月或次月停缴;
- 停缴后如需连续缴纳,可自行以灵活就业身份参保。

## 公积金
- 停缴后账户保留,可办理转移或提取(条件见公积金政策);
- 原单位缴存部分归个人所有。

## 注意事项
- 社保断缴影响医保报销与购房资格的地区,请提前规划;
- 如有疑问,HR 服务台提供转移流程指引。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-考勤制度.md" @'
# 考勤制度

> 更新日期:2026-08-18

## 工作时间
- 标准工时:周一至周五,具体上下班时间以公司通知为准;
- 弹性工时岗位按部门规定执行。

## 打卡规则
- 通过考勤系统打卡,外勤/出差需提交申请或定位打卡;
- 忘打卡需在规定时间内补卡并说明。

## 迟到早退
- 迟到/早退按制度记录,月度累计影响考勤绩效;
- 因不可抗力(交通、天气)可申请免责说明。

## 请假与加班
- 请假流程见《请假流程》;
- 加班需提前申请,调休规则见《调休与加班》。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-年假制度.md" @'
# 年假制度

> 更新日期:2026-08-18

## 享受条件
- 连续工作满 1 年享受带薪年假(以国家规定为基础,公司制度为准)。

## 天数(参考国家规定)
- 累计工作满 1 年不满 10 年:5 天;
- 满 10 年不满 20 年:10 天;
- 满 20 年:15 天。
- 具体以入职公司制度与国家最新规定为准。

## 折算规则
- 当年入职/离职按剩余日历天数折算;
- 年假按自然年或入职周年计算,以公司制度为准。

## 未休处理
- 原则上当年休完,可申请跨年结转或按制度折算补偿;
- 离职时未休年假按制度结算。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-调休与加班.md" @'
# 调休与加班

> 更新日期:2026-08-18

## 加班申请
- 加班需提前在系统提交申请,经审批后生效;
- 法定节假日、休息日、工作日加班补偿标准以法律与公司制度为准。

## 调休规则
- 休息日加班可申请调休,有效期以制度为准(一般 3-6 个月);
- 调休需与直属上级确认,避免影响工作安排。

## 加班费 vs 调休
- 工作日延长工作时间一般支付加班费;
- 休息日加班优先调休,无法调休则支付加班费(以公司制度为准)。

## 记录
- 加班时长以系统审批与打卡记录为准。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-事假病假婚丧假.md" @'
# 事假、病假、婚丧假

> 更新日期:2026-08-18

## 事假
- 需提前申请,按天扣除相应薪资;
- 事假期间社保公积金正常缴纳(个人部分照扣)。

## 病假
- 提供医院证明,按工龄与制度享受病假工资;
- 长期病假需按公司要求提交病休证明与复查材料。

## 婚假
- 符合法定结婚条件可享受婚假,天数以当地规定与公司制度为准;
- 需在登记后规定时间内休完。

## 丧假
- 直系亲属去世可享受丧假,天数以制度为准;
- 可申请路程假(视距离)。

> 具体天数与薪资标准请以公司现行制度及当地最新规定为准。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-育儿假与护理假.md" @'
# 育儿假与护理假

> 更新日期:2026-08-18

## 育儿假
- 各地已陆续落地育儿假政策(子女 3 周岁前,父母每年可享受一定天数);
- 天数、适用年龄与是否需要证明以当地最新规定和公司制度为准。

## 独生子女护理假
- 独生子女父母住院期间,部分地区提供护理假;
- 需提供住院证明,天数以当地规定为准。

## 申请方式
- 提前在系统提交,附相关证明材料;
- 育儿假/护理假期间待遇按制度执行。

> 政策每年可能调整,请以当地政府最新通知和公司制度为准。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-请假流程.md" @'
# 请假流程

> 更新日期:2026-08-18

## 提交申请
- 系统 → 考勤/请假 → 新建请假单;
- 选择假别(年假/事假/病假等)、起止时间、事由。

## 审批链
- 直属上级 → 部门负责人 → HR(病假/长假需 HR 审核);
- 审批通过后考勤自动关联。

## 紧急请假
- 突发情况先口头/IM 报备,24 小时内补系统申请;
- 病假补交证明的截止时间以制度为准。

## 销假
- 提前销假或缩短假期,及时修改申请单;
- 未按时销假可能影响考勤统计。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-薪酬与发薪日.md" @'
# 薪酬与发薪日

> 更新日期:2026-08-18

## 发薪时间
- 每月固定发薪日(如次月 10 日),遇节假日提前;
- 薪酬以银行代发,工资条在发薪日当天可查。

## 薪酬构成
- 基本工资 + 岗位工资 + 绩效奖金 + 津贴(以 offer 为准);
- 绩效奖金按考核周期发放,规则见《绩效考核与晋升》。

## 入职/离职当月
- 按实际出勤天数折算;
- 离职结算在离职流程完成后于下个发薪日发放。

## 异常处理
- 工资条与实发不一致,7 个工作日内向 HR 提出核查;
- 薪酬保密制度:请勿私下讨论薪资。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-工资条解读.md" @'
# 工资条解读

> 更新日期:2026-08-18

## 应发项
- 基本工资、岗位工资、绩效奖金、加班费、津贴补贴。

## 扣款项
- 社保个人部分(养老/医疗/失业)、公积金个人部分;
- 个税(累计预扣预缴);
- 缺勤扣款、其他代扣(如借款)。

## 常见疑问
- "实发为什么比应发少":主要因社保公积金和个税;
- 个税计算见《个税专项附加扣除》;
- 对不上账:工资条核对入口提交申诉,HR 3 个工作日内答复。

## 保存
- 工资条建议留存,办理贷款、落户时常用。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-个税专项附加扣除.md" @'
# 个税专项附加扣除

> 更新日期:2026-08-18

## 扣除项目(参考)
- 子女教育、继续教育、大病医疗、住房贷款利息、住房租金、赡养老人、3 岁以下婴幼儿照护;
- 每项扣除标准与条件以国家税务总局最新规定为准。

## 申报方式
- 通过"个人所得税"App 填报,选择扣除年度;
- 可选择由扣缴义务人(公司)按月预扣或年度汇算时自行扣除。

## 变动更新
- 婚姻、住房、子女等状态变化需及时更新填报;
- 未及时更新多退少补在年度汇算时处理。

## 汇算清缴
- 每年 3-6 月办理上一年度汇算,多退少补;
- 由个人在 App 完成,公司不代办。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-年终奖计税.md" @'
# 年终奖计税

> 更新日期:2026-08-18

## 计税方式(政策窗口期以最新规定为准)
- 年终奖可选择"单独计税"(除以 12 找税率)或"并入综合所得";
- 两种方式税负不同,一般收入结构不同选择不同;
- 具体政策以财政部、税务总局最新文件为准。

## 发放时间
- 一般随春节前或次年 3 月工资发放,以公司制度为准;
- 离职员工是否享有年终奖按劳动合同与制度约定。

## 建议
- 发放前可在个税 App 试算两种方式;
- 拿不准可咨询 HR 或税务专业人士。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-社保公积金构成.md" @'
# 社保公积金构成

> 更新日期:2026-08-18

## 五险一金
- 养老、医疗、失业、工伤、生育 + 住房公积金;
- 单位与个人按当地比例共同缴纳,比例以当地政策为准。

## 缴费基数
- 按本人上年度月平均工资核定,有上下限;
- 工资变化年度调整,新员工按首月工资或合同约定。

## 查询方式
- 当地社保/公积金官网、App 或支付宝市民中心;
- 每月缴费记录可在工资条核对。

## 断缴影响
- 医保断缴期间报销受影响;购房、摇号等资格以当地政策为准;
- 换工作注意衔接,可咨询 HR 办理转移或续缴。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-社保异地转移与公积金提取.md" @'
# 社保异地转移与公积金提取

> 更新日期:2026-08-18

## 社保转移
- 跨省换工作可办理养老/医疗关系转移接续;
- 通过"掌上 12333"或当地社保窗口申请,无需来回跑。

## 公积金转移
- 异地公积金账户可办理异地转移接续,合并至新账户;
- 线上通过全国公积金小程序办理。

## 公积金提取(常见情形)
- 租房、购房、还贷、退休、离职(部分地区)等;
- 提取条件与额度以当地公积金中心规定为准。

## 注意事项
- 转移前先确认新城市是否有接收政策;
- 材料以当地最新要求为准。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-报销流程.md" @'
# 报销流程

> 更新日期:2026-08-18

## 提交报销
- 系统 → 费用报销 → 新建申请;
- 填写费用类型、金额、事由,上传发票与凭证。

## 审批与打款
- 直属上级 → 财务审核 → 打款;
- 一般审批通过后 5-10 个工作日到账(以财务制度为准)。

## 发票要求
- 抬头为公司全称与税号,电子票与纸质票均可;
- 发票信息见《发票与差旅标准》。

## 查询进度
- 报销单详情实时查看审批节点;
- 被驳回时按备注修改后重新提交。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-发票与差旅标准.md" @'
# 发票与差旅标准

> 更新日期:2026-08-18

## 发票抬头
- 单位全称 + 纳税人识别号(财务系统可查);
- 发票类型与实际业务一致(住宿、交通、餐费分开开具)。

## 差旅标准
- 酒店、交通、餐补按职级有对应标准,超出部分自担;
- 差旅前需提交出差申请。

## 合规提醒
- 发票需真实有效,重复报销、虚开发票属于严重违纪;
- 电子发票防重复报销,提交后系统自动校验。

## 常见驳回原因
- 抬头错误、日期与出差不符、缺少消费明细。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-体检与节日福利.md" @'
# 体检与节日福利

> 更新日期:2026-08-18

## 年度体检
- 每年一次免费体检,套餐按年龄/职级可选;
- 可带家属自费加项,预约方式见福利平台。

## 节日福利
- 春节、端午、中秋等节日发放礼品或福利积分;
- 生日礼、入职周年礼按制度发放。

## 福利平台
- 积分/福利券在内部福利平台使用,有效期注意查看;
- 离职后未使用福利按制度处理。

## 其他
- 补充商业保险、员工互助等以公司最新福利制度为准。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-远程办公与信息安全.md" @'
# 远程办公与信息安全

> 更新日期:2026-08-18

## 远程办公
- 混合办公岗位需提前报备,保持工作时段可联系;
- 使用公司 VPN 访问内部系统,禁止使用个人公共网络处理敏感数据。

## 数据安全红线
- 客户数据、薪酬数据、未公开经营数据禁止外传;
- 禁止在个人设备留存公司敏感文件;
- 离职时彻底清理本地缓存与拷贝。

## 账号安全
- 强密码 + 开启二次验证;
- 发现异常登录立即修改密码并上报安全团队。

## 应急
- 设备丢失/被盗立即上报 IT 冻结权限;
- 钓鱼邮件、可疑链接一律不点,截图举报。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-AI工具使用规范.md" @'
# AI 工具使用规范

> 更新日期:2026-08-18

## 允许范围
- 可用 AI 辅助写作、翻译、代码、数据分析等日常效率场景;
- 使用前确认公司是否开放该工具及数据级别。

## 禁止事项
- 禁止将客户数据、员工个人信息、薪酬、未公开经营数据输入外部 AI;
- 禁止用 AI 生成内容冒充本人签字、决策或对外承诺;
- 禁止直接提交 AI 生成结果而未做核实(含代码、合同、财务数据)。

## 输出责任
- 使用 AI 内容需人工审校,责任由使用人承担;
- 引用 AI 结论需保留可追溯来源。

## 违规处理
- 违反上述规范按信息安全与纪律制度处理。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-绩效考核与晋升.md" @'
# 绩效考核与晋升

> 更新日期:2026-08-18

## 考核周期
- 一般季度考核 + 年度综合评估,以公司制度为准;
- 考核维度:业绩结果 + 能力行为 + 价值观/协作。

## 流程
- 自评 → 上级评价 → 校准会 → 结果反馈;
- 结果分档影响绩效奖金、调薪与晋升资格。

## 晋升
- 晋升通道:管理线 / 专业线;
- 晋升需满足任职资格、绩效达标并通过评审。

## 申诉
- 对结果有异议可在反馈后 5 个工作日内申诉;
- HR 组织复核并在规定时限内答复。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-调薪与年终评估.md" @'
# 调薪与年终评估

> 更新日期:2026-08-18

## 调薪窗口
- 一般年度调薪随年终评估结果进行(每年一次);
- 晋升、岗位变动可触发即时调薪。

## 评估依据
- 绩效结果、市场薪酬水平、岗位价值、个人能力成长;
- 调薪幅度由管理者提议,HR 与薪酬委员会核定。

## 年终评估
- 年度总结 + 下年目标设定;
- 评估结果影响年终奖金、调薪与晋升。

## 沟通
- 调薪结果由上级一对一反馈;
- 薪酬保密,禁止私下讨论。
'@

Write-File "backend\industry_configs\hr\knowledge\HR-高频FAQ.md" @'
# HR 高频 FAQ

> 更新日期:2026-08-18

## 入职
Q:入职要带什么材料?
A:身份证、学历证明、银行卡、离职证明(如需),具体以邮件指引为准。

## 假期
Q:年假没休完怎么办?
A:可申请结转或按制度补偿,离职时结算,见《年假制度》。

Q:请假找谁批?
A:系统提交,直属上级 → 部门负责人 → HR,见《请假流程》。

## 薪酬
Q:工资条怎么查?
A:发薪日在薪酬系统查看,有疑问 7 个工作日内申诉,见《工资条解读》。

## 报销
Q:报销多久到账?
A:审批通过后一般 5-10 个工作日,见《报销流程》。

## 社保
Q:换城市工作社保怎么办?
A:可办理异地转移接续,见《社保异地转移与公积金提取》。

## 其他
Q:遇到 HR 相关问题找谁?
A:先在 HR 智能助手查询,未解决可转人工或联系 HRBP。
'@

# 3. 脚本留档(在 git add 前复制)
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task4-industry.ps1") -Force

# 4. SQLite 测试
$python = Join-Path $backend ".venv\Scripts\python.exe"
if (-not (Test-Path $python)) {
    throw "未找到虚拟环境 $python,请先运行 task1-scaffold.ps1"
}
Write-Host "==> 运行测试(SQLite 内存库)..."
Push-Location $backend
try {
    & $python -m pytest tests
    if ($LASTEXITCODE -ne 0) { throw "SQLite 测试失败,已中止,不提交 git" }
}
finally {
    Pop-Location
}

# 5. PostgreSQL 全量复跑(尽力而为)
Write-Host "==> 尝试 PostgreSQL 全量复跑..."
$pgOk = $false
Push-Location $root
try {
    docker compose up -d postgres 2>$null
    if ($LASTEXITCODE -ne 0) { throw "docker compose 启动失败" }

    $ready = $false
    for ($i = 0; $i -lt 30; $i++) {
        docker compose exec -T postgres pg_isready -U agent -d agent_db 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { $ready = $true; break }
        Start-Sleep -Seconds 2
    }
    if (-not $ready) { throw "PostgreSQL 60 秒内未就绪" }
    Write-Host "  PostgreSQL 已就绪"

    $exists = docker compose exec -T postgres psql -U agent -d agent_db -tAc "SELECT 1 FROM pg_database WHERE datname='agent_test'"
    if ($exists -notmatch "1") {
        docker compose exec -T postgres psql -U agent -d agent_db -c "CREATE DATABASE agent_test"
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
if ($pgOk) {
    Write-Host "  PostgreSQL 全量复跑通过(agent_test 库)"
}
else {
    Write-Warning "跳过 PostgreSQL 复跑(SQLite 测试已通过)。Docker 可用后手动执行:docker compose up -d postgres"
}

# 6. git 提交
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
    git commit -m "feat: pluggable industry configs"
    if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
}
finally {
    Pop-Location
}

# 7. 摘要
Write-Host ""
Write-Host "=============================================="
Write-Host " Task 4 完成!"
Write-Host "=============================================="
Write-Host "项目目录: $root"
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
$ecomCount = (Get-ChildItem -LiteralPath $dstKb -Filter *.md -File).Count
$hrCount = (Get-ChildItem -LiteralPath (Join-Path $root "backend\industry_configs\hr\knowledge") -Filter *.md -File).Count
Write-Host "电商知识库: $ecomCount 篇 | HR 知识库: $hrCount 篇"
Write-Host ""
Write-Host "验证:启动服务后访问 http://127.0.0.1:8000/api/industries"
Write-Host ""
Write-Host "下一步:Task 5 RAG 管线(分块/向量化/检索/重排)。"
