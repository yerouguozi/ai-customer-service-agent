#!/bin/sh
set -e

echo "==> 运行数据库迁移..."
alembic upgrade head

echo "==> 启动 uvicorn..."
exec uvicorn app.main:app --host 0.0.0.0 --port 8000