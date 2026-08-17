# 通用 AI 客服 Agent 平台

可切换行业的 AI 客服 Agent 平台(电商 / HR)。

当前状态:Task 1 已完成——FastAPI 骨架、核心数据模型、Alembic 迁移、PostgreSQL 环境。

## 本地启动

```powershell
docker compose up -d postgres
cd backend
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -e ".[dev]"
python -m uvicorn app.main:app --reload
```

接口文档:http://127.0.0.1:8000/docs

## 测试

```powershell
cd backend
.\.venv\Scripts\python.exe -m pytest
```

完整双语 README 将在 Task 11 补充。