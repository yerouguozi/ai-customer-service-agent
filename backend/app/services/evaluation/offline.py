import json
from pathlib import Path

from sqlalchemy.orm import Session

from app.models import EvalResult, EvalRun
from app.services.agent.graph import run_agent

# backend/eval_datasets 目录
EVAL_ROOT = Path(__file__).resolve().parents[3] / "eval_datasets"


def _load_cases(industry: str, dataset_path: str | None = None) -> list[dict]:
    path = Path(dataset_path) if dataset_path else EVAL_ROOT / f"{industry}.jsonl"
    cases: list[dict] = []
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line:
            cases.append(json.loads(line))
    return cases


def run_offline_eval(
    db: Session, industry: str, llm=None, dataset_path: str | None = None
) -> EvalRun:
    """跑一遍评测集,计算指标并落库。无 LLM Key 时降级运行,指标仍可计算。"""
    cases = _load_cases(industry, dataset_path)
    results: list[dict] = []
    intent_correct = 0
    passed = 0
    tp = fp = fn = 0

    for case in cases:
        state = run_agent(industry, case["question"], llm=llm)
        predicted = state.get("intent") or ""
        escalated = bool(state.get("needs_escalation"))
        answer = (state.get("reply") or "").strip()
        keywords = case.get("keywords") or []
        keywords_hit = bool(answer) and all(k in answer for k in keywords)
        expected = case["intent"]
        expect_esc = bool(case.get("expect_escalation", False))

        if predicted == expected:
            intent_correct += 1
        if expect_esc:
            if escalated:
                tp += 1
            else:
                fn += 1
        elif escalated:
            fp += 1

        ok = escalated if expect_esc else (keywords_hit and not escalated)
        if ok:
            passed += 1

        results.append(
            {
                "question": case["question"],
                "expected_intent": expected,
                "predicted_intent": predicted,
                "answer": answer or None,
                "keywords_hit": keywords_hit,
                "escalated": escalated,
                "expected_escalation": expect_esc,
                "passed": ok,
            }
        )

    n = len(results)
    run = EvalRun(
        industry=industry,
        dataset_size=n,
        intent_accuracy=round(intent_correct / n, 4) if n else 0.0,
        resolution_rate=round(passed / n, 4) if n else 0.0,
        escalation_precision=round(tp / (tp + fp), 4) if tp + fp else None,
        escalation_recall=round(tp / (tp + fn), 4) if tp + fn else None,
    )
    db.add(run)
    db.flush()
    for item in results:
        db.add(EvalResult(run_id=run.id, **item))
    db.commit()
    db.refresh(run)
    return run