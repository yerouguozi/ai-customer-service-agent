from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy.orm import Session

from app.api.deps import require_roles
from app.core.db import get_db
from app.models import User
from app.schemas.evaluation import RunEvalRequest
from app.services.evaluation.metrics import compute_metrics
from app.services.evaluation.offline import run_offline_eval
from app.services.industry.registry import get_industry

router = APIRouter(prefix="/api/evaluation", tags=["evaluation"])


@router.get("/metrics")
def metrics(
    industry: str = Query(..., min_length=1, max_length=32),
    db: Session = Depends(get_db),
    _: User = Depends(require_roles("admin")),
) -> dict:
    return compute_metrics(db, industry)


@router.post("/run")
def run_eval(
    payload: RunEvalRequest,
    db: Session = Depends(get_db),
    _: User = Depends(require_roles("admin")),
) -> dict:
    try:
        get_industry(payload.industry)
    except KeyError:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND, detail="未知行业"
        )
    run = run_offline_eval(db, payload.industry)
    return {
        "run_id": str(run.id),
        "industry": run.industry,
        "dataset_size": run.dataset_size,
        "intent_accuracy": run.intent_accuracy,
        "resolution_rate": run.resolution_rate,
        "escalation_precision": run.escalation_precision,
        "escalation_recall": run.escalation_recall,
    }