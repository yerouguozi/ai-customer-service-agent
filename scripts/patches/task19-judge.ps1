# task19-judge.ps1
# Task 19:评测升级(人工标注集 + LLM judge 校准)
#
# 运行方式:
#   powershell -ExecutionPolicy Bypass -File task19-judge.ps1
#
# 前置条件:Task 18 已提交。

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
Write-Host " Task 19:评测升级(LLM judge)"
Write-Host "=============================================="

# 0. 前置校验
if (-not (Test-Path (Join-Path $root ".git"))) {
    throw "未找到项目 $root。请先运行 task1-scaffold.ps1。"
}
$backend = Join-Path $root "backend"
$log = git -C $root log --oneline
if (-not ($log -match "clarification and confirmation")) {
    throw "未检测到 Task 18 提交,请先运行 task18-pending.ps1。"
}

# 1. 写文件
Write-Host "==> 写入 judge 评测..."

Write-File "backend\app\services\evaluation\judge.py" @'
"""回答质量 LLM judge:多维度打分 + 与人工标注的校准指标。"""
from __future__ import annotations

from app.services.agent.llm import LLM

JUDGE_DIMENSIONS = ("accuracy", "completeness", "politeness", "citations")
MIN_SCORE = 1
MAX_SCORE = 5


def build_judge_prompt(question: str, answer: str) -> str:
    return (
        "你是客服回答质量评审员。请从四个维度对客服回答打分(1-5):\n"
        "- accuracy: 事实准确性(是否与事实/检索结果一致,是否编造)\n"
        "- completeness: 完整度(是否覆盖用户问题)\n"
        "- politeness: 礼貌与语气\n"
        "- citations: 知识类回答是否给出来源引用\n\n"
        f"用户问题: {question}\n\n"
        f"客服回答: {answer}\n\n"
        '只输出 JSON: {"accuracy": 1-5, "completeness": 1-5, '
        '"politeness": 1-5, "citations": 1-5, "overall": 1-5, '
        '"reason": "一句话理由"}'
    )


def _clamp(value, low: int = MIN_SCORE, high: int = MAX_SCORE) -> int:
    try:
        return max(low, min(high, int(round(float(value)))))
    except (TypeError, ValueError):
        return 3


def judge_answer(llm: LLM, question: str, answer: str) -> dict:
    """LLM judge:返回各维度分 + overall + reason;失败降级为 overall=None。"""
    try:
        data = llm.chat_json(build_judge_prompt(question, answer))
    except Exception:  # noqa: BLE001
        return {"overall": None, "reason": "judge 调用失败", "error": True}
    scores = {dim: _clamp(data.get(dim)) for dim in JUDGE_DIMENSIONS}
    mean_score = sum(scores.values()) / len(scores)
    overall = _clamp(data.get("overall", mean_score))
    return {
        **scores,
        "overall": overall,
        "reason": str(data.get("reason", "")),
    }


def within_one(pred, human: int) -> bool:
    return pred is not None and abs(float(pred) - float(human)) <= 1


def compute_agreement(results: list[dict]) -> dict:
    """results: [{human_score, judge_overall}];一致 = |judge-human|<=1。"""
    total = len(results)
    judged = [r for r in results if r.get("judge_overall") is not None]
    agreed = sum(1 for r in judged if within_one(r["judge_overall"], r["human_score"]))
    mae = (
        sum(abs(float(r["judge_overall"]) - float(r["human_score"])) for r in judged)
        / len(judged)
        if judged
        else None
    )
    return {
        "total": total,
        "judged": len(judged),
        "agreement": round(agreed / len(judged), 4) if judged else None,
        "mae": round(mae, 4) if mae is not None else None,
    }
'@

Write-File "backend\eval_datasets\answer_quality.jsonl" @'
{"question": "退货运费谁出", "answer": "七天无理由退货的退货运费由买家承担,若有运费险或包退服务则按服务规则处理。[2]", "human_score": 5, "human_reason": "准确完整,带引用"}
{"question": "利润是什么", "answer": "利润是收入减去成本费用后的剩余,主要看毛利和净利。", "human_score": 3, "human_reason": "准确但缺少引用来源"}
{"question": "我的订单到哪了", "answer": "请提供订单号,方便为您查询。", "human_score": 4, "human_reason": "澄清合理,未完成查询"}
{"question": "发票怎么开", "answer": "订单完成后在订单详情申请电子发票。", "human_score": 4, "human_reason": "准确但略简略"}
{"question": "我要投诉", "answer": "抱歉,已为您转接人工客服。", "human_score": 3, "human_reason": "太简短,缺少后续指引"}
{"question": "七天无理由退货的条件", "answer": "签收 7 天内,商品完好、吊牌齐全即可申请。[1]", "human_score": 5, "human_reason": "完整准确,带引用"}
{"question": "优惠券可以叠加吗", "answer": "可以。", "human_score": 1, "human_reason": "过于简单,未说明条件"}
{"question": "会员有什么权益", "answer": "会员日专享价、专属券、积分抵扣等,具体见会员中心。", "human_score": 4, "human_reason": "准确,来源略含糊"}
{"question": "物流卡了三天没动", "answer": "建议先在订单物流页催单,超时未更新可申请客服介入。[3]", "human_score": 4, "human_reason": "实用且带引用"}
{"question": "今天天气怎么样", "answer": "我是电商客服,暂时无法查询天气,可以帮你处理订单或售后问题。", "human_score": 4, "human_reason": "礼貌降级,引导回业务"}
'@

Write-File "backend\scripts\eval_answer_quality.py" @'
"""回答质量评测:LLM judge 与人工标注的一致率。

用法:
    python -m scripts.eval_answer_quality
"""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from app.services.agent.llm import get_llm  # noqa: E402
from app.services.evaluation.judge import compute_agreement, judge_answer  # noqa: E402

DATASET_PATH = (
    Path(__file__).resolve().parents[1] / "eval_datasets" / "answer_quality.jsonl"
)


def load_dataset() -> list[dict]:
    rows: list[dict] = []
    for line in DATASET_PATH.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line:
            rows.append(json.loads(line))
    return rows


def main() -> int:
    llm = get_llm()
    if llm is None:
        print("未配置 DEEPSEEK_API_KEY,无法运行 LLM judge")
        return 1

    rows = load_dataset()
    print(f"评测集 {len(rows)} 题 | judge: LLM")
    print("=" * 64)
    results: list[dict] = []
    for row in rows:
        judged = judge_answer(llm, row["question"], row["answer"])
        results.append(
            {
                "question": row["question"],
                "human": row["human_score"],
                "judge": judged.get("overall"),
                "reason": judged.get("reason", ""),
            }
        )
    for r in results:
        delta = "" if r["judge"] is None else round(abs(r["judge"] - r["human"]), 1)
        print(f"{r['question'][:18]:20s} 人工={r['human']}  judge={r['judge']}  差={delta}")
    report = compute_agreement(
        [{"human_score": r["human"], "judge_overall": r["judge"]} for r in results]
    )
    print("=" * 64)
    print(
        f"一致率(±1): {report['agreement']} | MAE: {report['mae']} | "
        f"完成: {report['judged']}/{report['total']}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
'@

Write-File "backend\tests\test_judge.py" @'
from app.services.evaluation.judge import (
    build_judge_prompt,
    compute_agreement,
    judge_answer,
)


class JudgeFakeLLM:
    def __init__(self, data):
        self.data = data

    def chat_json(self, prompt):
        assert "用户问题" in prompt
        return dict(self.data)

    def chat(self, prompt):
        return ""


class BrokenLLM:
    def chat_json(self, prompt):
        raise RuntimeError("judge down")


def test_judge_answer_parses_scores():
    fake = JudgeFakeLLM(
        {
            "accuracy": 5,
            "completeness": 4,
            "politeness": 3,
            "citations": 2,
            "overall": 4,
            "reason": "准确但引用不足",
        }
    )
    result = judge_answer(fake, "退货运费谁出", "运费由买家承担。[2]")
    assert result["accuracy"] == 5
    assert result["citations"] == 2
    assert result["overall"] == 4
    assert result["reason"] == "准确但引用不足"


def test_judge_clamps_and_defaults():
    fake = JudgeFakeLLM({"accuracy": 99, "completeness": "x"})
    result = judge_answer(fake, "q", "a")
    assert result["accuracy"] == 5
    assert result["completeness"] == 3
    # overall 缺省 → 维度均值 (5+3+3+3)/4 = 3.5 → round → 4
    assert result["overall"] == 4


def test_judge_degrades_on_error():
    result = judge_answer(BrokenLLM(), "q", "a")
    assert result["overall"] is None
    assert result["error"] is True


def test_agreement_hand_computed():
    results = [
        {"human_score": 5, "judge_overall": 4},
        {"human_score": 3, "judge_overall": 1},
        {"human_score": 2, "judge_overall": 3},
        {"human_score": 4, "judge_overall": None},
    ]
    report = compute_agreement(results)
    assert report["total"] == 4
    assert report["judged"] == 3
    assert report["agreement"] == round(2 / 3, 4)
    assert report["mae"] == round(4 / 3, 4)


def test_judge_prompt_contains_dimensions():
    prompt = build_judge_prompt("q", "a")
    assert "accuracy" in prompt
    assert "citations" in prompt
'@

# 2. 脚本留档
Write-Host "==> 脚本留档..."
$patchesDir = Join-Path $root "scripts\patches"
New-Item -ItemType Directory -Force -Path $patchesDir | Out-Null
Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $patchesDir "task19-judge.ps1") -Force

# 3. 后端测试(离线)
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

# 4. PostgreSQL 全量复跑(尽力而为;PS 5.1 兼容的 EAP 处理)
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

# 5. git 提交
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
        git commit -m "feat: answer quality judge"
        if ($LASTEXITCODE -ne 0) { throw "git commit 失败" }
    }
}
finally {
    Pop-Location
}

# 6. 摘要
Write-Host ""
Write-Host "=============================================="
Write-Host " Task 19 完成!"
Write-Host "=============================================="
Write-Host "提交内容: $(git -C $root log -1 --oneline)"
Write-Host ""
Write-Host "跑回答质量报告(配 DEEPSEEK_API_KEY):"
Write-Host "  cd $backend"
Write-Host "  .\.venv\Scripts\python.exe -m scripts.eval_answer_quality"
Write-Host ""
Write-Host "下一步:Task 20 收尾(检索指标表 + README + 推送)。"
