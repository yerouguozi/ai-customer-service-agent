# task10-fix-chat.ps1
# 修复:身份类问题(你是谁/你是人工吗)被误判为兜底/转人工
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task10-fix-chat.ps1
#
# 改动:
#   1. 行业配置新增 self_introduction,机器人能自我介绍;
#   2. route 增加身份预检(优先于转人工关键词),"你是谁/你是人工吗"→ greet+自我介绍;
#   3. 转人工关键词改精确(去掉裸"人工"/"HR"),避免"你是人工吗"误转人工;
#   4. 兜底话术改中性,不再谎称"已记录转人工跟进"。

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
Write-Host " 修复:身份问题误判 + 兜底话术"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1。"
}
$backend = Join-Path $root "backend"
if (-not (Test-Path (Join-Path $backend "app\services\agent\graph.py"))) {
    throw "未找到 Agent 代码,请先运行 task6-agent.ps1。"
}

# 1. 写修复后的文件
Write-Host "==> 写入修复..."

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
    self_introduction: str = ""
    escalation_keywords: list[str] = field(default_factory=list)
    intents: dict[str, IntentSpec] = field(default_factory=dict)
    knowledge_dir: str | None = None  # 注册表自动填入
'@

Write-File "backend\industry_configs\ecommerce\config.py" @'
from app.services.industry.base import IndustryConfig, IntentSpec

config = IndustryConfig(
    key="ecommerce",
    display_name="电商客服",
    greeting="您好,我是电商智能客服,可以帮您查询订单物流、解答售后退换问题。",
    fallback="抱歉,我暂时没太明白你的问题。你可以换个说法,或者直接回复'转人工'联系人工客服。",
    self_introduction="我是电商智能客服助手,可以帮你查订单、查物流、解答售后退换货问题。需要人工服务时,直接说'转人工'即可。",
    escalation_keywords=["转人工", "人工客服", "人工服务", "找人工", "接人工", "投诉", "举报", "差评", "骗子", "垃圾", "气死", "无语"],
    intents={
        "greet": IntentSpec(
            description="打招呼、寒暄、开场白、询问身份",
            examples=["你好", "在吗", "hi", "您好", "你是谁"],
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
    fallback="抱歉,我暂时没太明白你的问题。你可以换个说法,或者回复'转人工'联系 HR 同事。",
    self_introduction="我是 HR 智能助手,可以解答考勤、假期、报销、社保、个税等问题。需要人工时,回复'转人工'即可。",
    escalation_keywords=["转人工", "找HR", "HR在吗", "人工客服", "投诉", "申诉", "紧急", "气死"],
    intents={
        "greet": IntentSpec(
            description="打招呼、寒暄、询问身份",
            examples=["你好", "在吗", "您好", "你是谁"],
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

Write-File "backend\app\services\agent\graph.py" @'
from __future__ import annotations

from typing import TypedDict

from langgraph.graph import END, START, StateGraph

from app.rag.pipeline import get_pipeline
from app.services.agent.llm import LLM, get_llm
from app.services.industry.registry import get_industry
from app.tools.registry import get_tool_registry

# 身份类问题:直接自我介绍,优先级高于转人工关键词
IDENTITY_PATTERNS = (
    "你是谁",
    "你叫什么",
    "你是机器人",
    "你是人",
    "你是人工",
    "你是真人",
    "是不是机器人",
    "你是什么",
    "你做什么的",
    "你是干嘛的",
)


class AgentState(TypedDict, total=False):
    industry: str
    user_message: str
    history: list[dict]
    intent: str
    confidence: float
    reply: str
    sources: list[dict]
    tool_calls: list[dict]
    needs_escalation: bool
    retries: int
    decision: str


def _build_route_prompt(cfg, user_message: str, history: list[dict]) -> str:
    lines = ["你是客服意图识别器。请判断用户最新消息属于哪个意图:", ""]
    for key, spec in cfg.intents.items():
        lines.append(f"- {key}: {spec.description}")
    lines.append("")
    lines.append("行业示例:")
    for key, spec in cfg.intents.items():
        for ex in spec.examples:
            lines.append(f'  "{ex}" -> {key}')
    lines.append("")
    if history:
        lines.append("最近对话:")
        for item in history[-4:]:
            lines.append(f'  {item["role"]}: {item["content"]}')
        lines.append("")
    lines.append(f"用户消息: {user_message}")
    lines.append('输出 JSON: {"intent": "...", "confidence": 0.0-1.0}')
    return "\n".join(lines)


def _build_rag_prompt(cfg, state: AgentState, sources: list[dict]) -> str:
    lines = [
        f"你是{cfg.display_name}。请基于下面的参考资料回答用户问题。",
        "规则:只依据资料回答,不要编造;资料不足时明确说明并建议转人工;",
        "回答简洁、礼貌,引用来源时标注 [序号]。",
        "",
        "参考资料:",
    ]
    for i, src in enumerate(sources, start=1):
        lines.append(f"[{i}] 标题:{src['title']}")
        lines.append(src["content"])
    lines.append("")
    if state.get("history"):
        lines.append("最近对话:")
        for item in state["history"][-4:]:
            lines.append(f'  {item["role"]}: {item["content"]}')
        lines.append("")
    lines.append(f"用户问题: {state['user_message']}")
    return "\n".join(lines)


def _build_tool_plan_prompt(cfg, state: AgentState) -> str:
    registry = get_tool_registry(cfg.key)
    lines = [
        "你是工具调用规划器。根据用户消息选择工具并填写参数。",
        "",
        "可用工具:",
    ]
    for name in registry.list():
        spec = registry.get(name)
        lines.append(f"- {spec.name}: {spec.description};参数: {spec.args_schema}")
    lines.append("")
    lines.append(f"用户消息: {state['user_message']}")
    lines.append('只输出 JSON: {"tool": "...", "args": {...}}')
    return "\n".join(lines)


def _build_tool_answer_prompt(cfg, state: AgentState, tool_name: str, result: dict) -> str:
    lines = [
        f"你是{cfg.display_name}。下面是一次只读工具查询返回的真实数据,请据此回答用户,不要编造。",
        f"工具: {tool_name}",
        f"返回数据: {result}",
        "",
        "回答要求:简洁、礼貌;若返回数据包含 error 字段,礼貌说明需要补充什么信息;",
        "引用状态值时使用返回数据中的原文。",
        "",
        f"用户消息: {state['user_message']}",
    ]
    return "\n".join(lines)


def build_graph(industry: str, llm: LLM | None = None):
    cfg = get_industry(industry)

    def route(state: AgentState) -> dict:
        text = state["user_message"]
        # 1) 身份预检:直接自我介绍,优先于一切
        if any(p in text for p in IDENTITY_PATTERNS):
            return {"intent": "greet", "confidence": 1.0}
        # 2) 确定性预检:命中转人工关键词,不花 LLM 调用
        if any(kw in text for kw in cfg.escalation_keywords):
            return {"intent": "escalate", "confidence": 1.0}
        if llm is None:
            return {"intent": "fallback", "confidence": 0.0}
        try:
            data = llm.chat_json(_build_route_prompt(cfg, text, state.get("history", [])))
            intent = str(data.get("intent", "fallback"))
            confidence = float(data.get("confidence", 0.0))
        except Exception:
            intent, confidence = "fallback", 0.0
        if intent not in cfg.intents:
            intent = "fallback"
        if confidence < 0.5:
            intent = "fallback"
        return {"intent": intent, "confidence": confidence}

    def greet(state: AgentState) -> dict:
        if any(p in state["user_message"] for p in IDENTITY_PATTERNS):
            return {"reply": cfg.self_introduction}
        return {"reply": cfg.greeting}

    def rag(state: AgentState) -> dict:
        if llm is None:
            return {"reply": cfg.fallback, "sources": []}
        pipeline = get_pipeline(state["industry"])
        results = pipeline.search(state["user_message"], top_k=5)
        sources = [
            {"title": r.title, "content": r.text, "source": r.source, "score": r.score}
            for r in results
        ]
        if not sources:
            return {"reply": cfg.fallback, "sources": []}
        try:
            reply = llm.chat(_build_rag_prompt(cfg, state, sources))
        except Exception:
            reply = ""
        return {"reply": reply, "sources": sources}

    def tool(state: AgentState) -> dict:
        """工具节点:LLM 规划 → 执行 handler(事实来源)→ LLM 格式化回答。"""
        if llm is None:
            return {"reply": cfg.fallback, "tool_calls": []}
        try:
            plan = llm.chat_json(_build_tool_plan_prompt(cfg, state))
            tool_name = str(plan.get("tool", ""))
            args = plan.get("args") or {}
        except Exception:
            return {
                "reply": "抱歉,暂时无法处理该查询,建议转人工客服。",
                "tool_calls": [],
                "needs_escalation": True,
            }
        registry = get_tool_registry(cfg.key)
        spec = registry.get(tool_name)
        if spec is None:
            return {
                "reply": "抱歉,该查询类型暂不支持,建议转人工客服。",
                "tool_calls": [{"tool": tool_name, "error": "unknown_tool"}],
                "needs_escalation": True,
            }
        try:
            result = spec.handler(args)
        except Exception:
            result = {"error": "工具执行失败,请稍后再试。"}
        tool_call = {"tool": spec.name, "args": args, "result": result}
        try:
            reply = llm.chat(_build_tool_answer_prompt(cfg, state, spec.name, result))
        except Exception:
            reply = ""
        return {"reply": reply, "tool_calls": [tool_call]}

    def fallback(state: AgentState) -> dict:
        return {"reply": cfg.fallback}

    def escalate(state: AgentState) -> dict:
        # 审查员判定转人工时已给出兜底回复,保留它;直接路由过来则用默认文案
        reply = state.get("reply") or "正在为您转接人工客服,请稍候。"
        return {"reply": reply, "needs_escalation": True}

    def review(state: AgentState) -> dict:
        """确定性审查:回复非空、rag_qa 必须有引用、tool_query 必须有工具调用且状态值入回答。"""
        reply = (state.get("reply") or "").strip()
        bad = (not reply) or ("【" in reply)
        intent = state.get("intent")
        if intent == "rag_qa" and not (state.get("sources") or []):
            bad = True
        if intent == "tool_query":
            tool_calls = state.get("tool_calls") or []
            if not tool_calls:
                bad = True
            else:
                result = tool_calls[-1].get("result") or {}
                status = result.get("status")
                if status and status not in reply:
                    bad = True
        if not bad:
            return {"decision": "pass"}
        retries = state.get("retries", 0) + 1
        if retries >= 2:
            return {
                "decision": "escalate",
                "retries": retries,
                "reply": cfg.fallback,
                "needs_escalation": True,
            }
        return {"decision": "retry", "retries": retries, "reply": ""}

    def route_next(state: AgentState) -> str:
        return state["intent"]

    def review_next(state: AgentState) -> str:
        decision = state["decision"]
        if decision == "escalate":
            return "escalate"
        if decision == "retry":
            return "tool" if state.get("intent") == "tool_query" else "rag"
        return "pass"

    builder = StateGraph(AgentState)
    builder.add_node("route", route)
    builder.add_node("greet", greet)
    builder.add_node("rag", rag)
    builder.add_node("tool", tool)
    builder.add_node("fallback", fallback)
    builder.add_node("escalate", escalate)
    builder.add_node("review", review)

    builder.add_edge(START, "route")
    builder.add_conditional_edges(
        "route",
        route_next,
        {
            "greet": "greet",
            "rag_qa": "rag",
            "tool_query": "tool",
            "escalate": "escalate",
            "fallback": "fallback",
        },
    )
    builder.add_edge("greet", END)
    builder.add_edge("fallback", END)
    builder.add_edge("escalate", END)
    builder.add_edge("rag", "review")
    builder.add_edge("tool", "review")
    builder.add_conditional_edges(
        "review",
        review_next,
        {"pass": END, "escalate": "escalate", "rag": "rag", "tool": "tool"},
    )
    return builder.compile()


def run_agent(
    industry: str,
    user_message: str,
    history: list[dict] | None = None,
    llm: LLM | None = None,
) -> AgentState:
    """跑一遍客服链路,返回最终状态(含 reply / sources / tool_calls / intent)。"""
    llm = llm if llm is not None else get_llm()
    graph = build_graph(industry, llm)
    initial: AgentState = {
        "industry": industry,
        "user_message": user_message,
        "history": history or [],
        "retries": 0,
    }
    return graph.invoke(initial)
'@

Write-File "backend\tests\test_agent.py" @'
from app.services.agent.graph import run_agent
from app.services.agent.llm import get_llm
from app.services.industry.registry import get_industry


class FakeLLM:
    """脚本化假 LLM:按顺序返回 chat_json / chat 结果,便于测多轮链路。"""

    def __init__(self, route=None, replies=None, json_replies=None):
        self.route_result = route or {"intent": "rag_qa", "confidence": 0.9}
        self.replies = list(replies or [])
        self.json_replies = list(json_replies or [])
        self.chat_calls = 0
        self.chat_json_calls = 0

    def chat_json(self, prompt):
        self.chat_json_calls += 1
        if self.json_replies:
            return self.json_replies.pop(0)
        return dict(self.route_result)

    def chat(self, prompt):
        self.chat_calls += 1
        if self.replies:
            return self.replies.pop(0)
        return "根据知识库,连续工作满一年可享受带薪年假。[1]"


def test_get_llm_without_key_returns_none():
    assert get_llm() is None


def test_identity_question_gets_introduction():
    """身份预检优先:即使 LLM 误判 escalate,也应自我介绍而不是转人工。"""
    fake = FakeLLM(route={"intent": "escalate", "confidence": 0.9})
    result = run_agent("ecommerce", "你是谁", llm=fake)
    assert result["intent"] == "greet"
    assert result["reply"] == get_industry("ecommerce").self_introduction


def test_are_you_human_not_escalate():
    """'你是人工吗'不应命中转人工(关键词已收紧 + 身份预检优先)。"""
    fake = FakeLLM(route={"intent": "escalate", "confidence": 0.9})
    result = run_agent("ecommerce", "你是人工吗", llm=fake)
    assert result["intent"] == "greet"
    assert result["reply"] == get_industry("ecommerce").self_introduction


def test_keyword_precheck_escalates_without_llm():
    result = run_agent("hr", "我要转人工!", llm=None)
    assert result["intent"] == "escalate"
    assert result["needs_escalation"] is True
    assert "转接人工" in result["reply"]


def test_route_to_greet():
    fake = FakeLLM(route={"intent": "greet", "confidence": 0.9})
    result = run_agent("hr", "你好", llm=fake)
    assert result["intent"] == "greet"
    assert result["reply"] == get_industry("hr").greeting


def test_rag_answer_with_sources():
    fake = FakeLLM(route={"intent": "rag_qa", "confidence": 0.9})
    result = run_agent("hr", "年假怎么算", llm=fake)
    assert result["intent"] == "rag_qa"
    assert result["sources"]
    assert result["reply"]
    assert result["reply"] != get_industry("hr").fallback


def test_reviewer_retries_then_passes():
    fake = FakeLLM(
        route={"intent": "rag_qa", "confidence": 0.9},
        replies=["", "根据知识库,年假五天。[1]"],
    )
    result = run_agent("hr", "年假几天", llm=fake)
    assert fake.chat_calls == 2
    assert result["retries"] == 1
    assert "年假五天" in result["reply"]


def test_reviewer_escalates_after_two_failures():
    fake = FakeLLM(
        route={"intent": "rag_qa", "confidence": 0.9},
        replies=["", ""],
    )
    result = run_agent("hr", "年假几天", llm=fake)
    assert result["retries"] >= 2
    assert result["needs_escalation"] is True
    assert result["reply"] == get_industry("hr").fallback


def test_fallback_without_llm():
    result = run_agent("hr", "随便聊聊", llm=None)
    assert result["intent"] == "fallback"
    assert result["reply"] == get_industry("hr").fallback


def test_tool_query_flow():
    fake = FakeLLM(
        json_replies=[
            {"intent": "tool_query", "confidence": 0.9},
            {"tool": "query_order", "args": {"order_id": "20260817001"}},
        ],
        replies=["您的订单 20260817001 已发货,顺丰速运,单号 SF1234567890。"],
    )
    result = run_agent("ecommerce", "我的订单到哪了", llm=fake)
    assert result["intent"] == "tool_query"
    assert result["tool_calls"]
    assert result["tool_calls"][0]["tool"] == "query_order"
    assert "已发货" in result["reply"]


def test_tool_reviewer_retries():
    fake = FakeLLM(
        json_replies=[
            {"intent": "tool_query", "confidence": 0.9},
            {"tool": "query_order", "args": {"order_id": "20260817001"}},
            {"tool": "query_order", "args": {"order_id": "20260817001"}},
        ],
        replies=["", "您的订单 20260817001 已发货。"],
    )
    result = run_agent("ecommerce", "订单呢", llm=fake)
    assert fake.chat_calls == 2
    assert result["retries"] == 1
    assert "已发货" in result["reply"]


def test_tool_unknown_tool_escalates():
    fake = FakeLLM(
        json_replies=[
            {"intent": "tool_query", "confidence": 0.9},
            {"tool": "query_magic", "args": {}},
        ],
    )
    result = run_agent("ecommerce", "帮我查一下魔法", llm=fake)
    assert result["needs_escalation"] is True
    assert "暂不支持" in result["reply"]


def test_tool_without_llm_falls_back():
    result = run_agent("ecommerce", "我的订单到哪了", llm=None)
    assert result["intent"] == "fallback"
    assert result["reply"] == get_industry("ecommerce").fallback


def test_api_rag_message_with_fake_llm(client, monkeypatch):
    from app.services.agent import graph as graph_mod

    fake = FakeLLM(route={"intent": "rag_qa", "confidence": 0.9})
    monkeypatch.setattr(graph_mod, "get_llm", lambda: fake)

    resp = client.post(
        "/api/auth/register", json={"username": "agentuser", "password": "secret123"}
    )
    token = resp.json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}

    sid = client.post(
        "/api/sessions", json={"industry": "hr"}, headers=headers
    ).json()["id"]
    msg = client.post(
        f"/api/sessions/{sid}/messages",
        json={"content": "年假几天"},
        headers=headers,
    )
    assert msg.status_code == 201
    msgs = msg.json()
    assert msgs[1]["role"] == "assistant"
    assert msgs[1]["intent"] == "rag_qa"
    assert msgs[1]["sources"]


def test_api_tool_message_with_fake_llm(client, monkeypatch):
    from app.services.agent import graph as graph_mod

    fake = FakeLLM(
        json_replies=[
            {"intent": "tool_query", "confidence": 0.9},
            {"tool": "query_leave_balance", "args": {"employee_id": "E1001"}},
        ],
        replies=["您当前剩余年假 5 天,病假 3 天。"],
    )
    monkeypatch.setattr(graph_mod, "get_llm", lambda: fake)

    resp = client.post(
        "/api/auth/register", json={"username": "tooluser", "password": "secret123"}
    )
    token = resp.json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}

    sid = client.post(
        "/api/sessions", json={"industry": "hr"}, headers=headers
    ).json()["id"]
    msg = client.post(
        f"/api/sessions/{sid}/messages",
        json={"content": "我还有几天年假"},
        headers=headers,
    )
    assert msg.status_code == 201
    msgs = msg.json()
    assert msgs[1]["intent"] == "tool_query"
    assert msgs[1]["tool_calls"]
    assert msgs[1]["tool_calls"][0]["tool"] == "query_leave_balance"
'@

# 2. 脚本留档
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task10-fix-chat.ps1") -Force

# 3. 后端测试(离线)
$python = Join-Path $backend ".venv\Scripts\python.exe"
if (-not (Test-Path $python)) {
    throw "未找到虚拟环境 $python"
}
Write-Host "==> 运行后端测试..."
Push-Location $backend
try {
    & $python -m pytest tests -q
    if ($LASTEXITCODE -ne 0) { throw "后端测试失败,已中止,不提交" }
}
finally {
    Pop-Location
}

# 4. git 提交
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
    git commit -m "fix: identity questions and neutral fallback copy"
    if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
}
finally {
    Pop-Location
}

# 5. 摘要
Write-Host ""
Write-Host "=============================================="
Write-Host " 修复完成!"
Write-Host "=============================================="
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "下一步:重启后端后验证:"
Write-Host "  1) 新会话问'你是谁' → 应返回自我介绍;"
Write-Host "  2) 问'你是人工吗' → 应返回自我介绍(不再转人工);"
Write-Host "  3) 说'转人工' → 才真正转人工。"
