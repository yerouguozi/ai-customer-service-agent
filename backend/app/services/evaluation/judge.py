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