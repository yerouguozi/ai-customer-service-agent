"""CLI:把超时未处理的工单标记为高优先级。

用法:
    python -m scripts.flag_stale_tickets
    python -m scripts.flag_stale_tickets --hours 48
"""
import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from app.core.db import SessionLocal  # noqa: E402
from app.services.tickets import flag_stale_tickets  # noqa: E402


def main() -> int:
    parser = argparse.ArgumentParser(description="升级超时工单优先级")
    parser.add_argument("--hours", type=int, default=None, help="超时阈值(小时)")
    args = parser.parse_args()

    with SessionLocal() as db:
        count = flag_stale_tickets(db, hours=args.hours)
        print(f"已升级 {count} 个超时工单为高优先级")
    return 0


if __name__ == "__main__":
    sys.exit(main())