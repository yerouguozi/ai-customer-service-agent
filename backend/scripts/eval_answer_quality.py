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