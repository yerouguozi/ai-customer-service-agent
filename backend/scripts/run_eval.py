"""CLI 离线评测。

用法:
    python -m scripts.run_eval --industry ecommerce
    python -m scripts.run_eval --industry hr
"""
import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from app.core.db import SessionLocal  # noqa: E402
from app.services.evaluation.offline import run_offline_eval  # noqa: E402


def main() -> int:
    parser = argparse.ArgumentParser(description="离线评测")
    parser.add_argument("--industry", required=True, help="ecommerce / hr")
    args = parser.parse_args()

    with SessionLocal() as db:
        run = run_offline_eval(db, args.industry)
        print(f"行业: {run.industry} | 题数: {run.dataset_size}")
        print(f"意图准确率: {run.intent_accuracy}")
        print(f"解决率: {run.resolution_rate}")
        print(f"转人工精确率: {run.escalation_precision}")
        print(f"转人工召回率: {run.escalation_recall}")
    return 0


if __name__ == "__main__":
    sys.exit(main())