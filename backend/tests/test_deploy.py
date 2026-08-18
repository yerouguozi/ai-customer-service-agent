from pathlib import Path

import yaml

BACKEND_DIR = Path(__file__).resolve().parents[1]
PROJECT_ROOT = BACKEND_DIR.parent


def test_compose_has_expected_services():
    compose = yaml.safe_load(
        (PROJECT_ROOT / "docker-compose.yml").read_text(encoding="utf-8")
    )
    assert {"postgres", "backend", "frontend"} <= set(compose["services"])
    assert "healthcheck" in compose["services"]["postgres"]
    env = compose["services"]["backend"]["environment"]
    assert env["DATABASE_URL"].startswith("postgresql+psycopg://")
    assert "postgres" in env["DATABASE_URL"]


def test_dockerfiles_exist():
    assert (BACKEND_DIR / "Dockerfile").is_file()
    assert (PROJECT_ROOT / "frontend" / "Dockerfile").is_file()
    assert (BACKEND_DIR / "docker-entrypoint.sh").is_file()
    assert (PROJECT_ROOT / "frontend" / "nginx.conf").is_file()


def test_entrypoint_runs_migrations_and_uvicorn():
    content = (BACKEND_DIR / "docker-entrypoint.sh").read_text(encoding="utf-8")
    assert "alembic upgrade head" in content
    assert "uvicorn app.main:app" in content


def test_bilingual_readme():
    assert (PROJECT_ROOT / "README.md").is_file()
    assert (PROJECT_ROOT / "README.en.md").is_file()