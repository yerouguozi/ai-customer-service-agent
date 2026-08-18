from pathlib import Path

import yaml

PROJECT_ROOT = Path(__file__).resolve().parents[2]


def test_ci_workflow_structure():
    wf = yaml.safe_load(
        (PROJECT_ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")
    )
    jobs = wf["jobs"]
    assert {"backend", "backend-pg", "frontend"} <= set(jobs)

    backend_steps = jobs["backend"]["steps"]
    assert any("pytest" in str(s.get("run", "")) for s in backend_steps)

    assert "services" in jobs["backend-pg"]
    assert "postgres" in jobs["backend-pg"]["services"]
    pg_steps = jobs["backend-pg"]["steps"]
    assert any("alembic upgrade head" in str(s.get("run", "")) for s in pg_steps)
    assert any("pytest" in str(s.get("run", "")) for s in pg_steps)

    frontend_steps = jobs["frontend"]["steps"]
    assert any("npm ci" in str(s.get("run", "")) for s in frontend_steps)
    assert any("npm run build" in str(s.get("run", "")) for s in frontend_steps)