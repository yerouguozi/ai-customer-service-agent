from fastapi import APIRouter, Depends, HTTPException, Query, status

from app.api.deps import get_current_user
from app.models import User
from app.rag.pipeline import get_pipeline

router = APIRouter(prefix="/api/rag", tags=["rag"])


@router.get("/search")
def search(
    industry: str = Query(..., description="行业标识,如 hr / ecommerce"),
    q: str = Query(..., min_length=1, max_length=200, description="查询内容"),
    top_k: int = Query(5, ge=1, le=10),
    _: User = Depends(get_current_user),
) -> list[dict]:
    try:
        pipeline = get_pipeline(industry)
    except KeyError:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND, detail=f"未知行业: {industry}"
        )
    results = pipeline.search(q, top_k)
    return [
        {"title": r.title, "content": r.text, "source": r.source, "score": r.score}
        for r in results
    ]