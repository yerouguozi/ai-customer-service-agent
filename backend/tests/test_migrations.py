import os
from pathlib import Path

from alembic import command
from alembic.config import Config

from app.core.config import get_settings


def test_alembic_upgrade_head_creates_core_tables(tmp_path):
    old_url = os.environ.get("DATABASE_URL")
    db_file = tmp_path / "migrate.db"
    try:
        os.environ["DATABASE_URL"] = f"sqlite+pysqlite:///{db_file.as_posix()}"
        get_settings.cache_clear()

        backend_dir = Path(__file__).resolve().parents[1]
        cfg = Config(str(backend_dir / "alembic.ini"))
        cfg.set_main_option("script_location", str(backend_dir / "alembic"))
        command.upgrade(cfg, "head")

        from sqlalchemy import create_engine, inspect

        engine = create_engine(os.environ["DATABASE_URL"])
        inspector = inspect(engine)
        tables = set(inspector.get_table_names())
        assert {"users", "conversations", "messages", "tickets"} <= tables
        assert {"eval_runs", "eval_results"} <= tables
        ticket_cols = {c["name"] for c in inspector.get_columns("tickets")}
        assert "resolution_note" in ticket_cols
        msg_cols = {c["name"] for c in inspector.get_columns("messages")}
        assert "resolved" in msg_cols
    finally:
        get_settings.cache_clear()
        if old_url is None:
            os.environ.pop("DATABASE_URL", None)
        else:
            os.environ["DATABASE_URL"] = old_url