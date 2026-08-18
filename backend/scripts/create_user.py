"""CLI 创建用户(用于创建 agent/admin 账号)。

用法:
    python -m scripts.create_user --username admin --password secret --role admin
"""
import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from sqlalchemy import select  # noqa: E402

from app.core.db import SessionLocal  # noqa: E402
from app.core.security import hash_password  # noqa: E402
from app.models import User, UserRole  # noqa: E402


def main() -> int:
    parser = argparse.ArgumentParser(description="创建用户")
    parser.add_argument("--username", required=True, help="用户名")
    parser.add_argument("--password", required=True, help="密码")
    parser.add_argument(
        "--role",
        choices=[r.value for r in UserRole],
        default="customer",
        help="角色:customer / agent / admin",
    )
    args = parser.parse_args()

    with SessionLocal() as db:
        exists = db.scalar(select(User).where(User.username == args.username))
        if exists:
            print(f"用户 {args.username} 已存在")
            return 1
        user = User(
            username=args.username,
            hashed_password=hash_password(args.password),
            role=UserRole(args.role),
        )
        db.add(user)
        db.commit()
        print(f"已创建用户 {args.username}(role={args.role})")
    return 0


if __name__ == "__main__":
    sys.exit(main())