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