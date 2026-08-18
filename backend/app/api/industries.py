from fastapi import APIRouter

from app.services.industry.registry import list_industries

router = APIRouter(prefix="/api/industries", tags=["industries"])


def _industry_out(cfg) -> dict:
    return {
        "key": cfg.key,
        "display_name": cfg.display_name,
        "greeting": cfg.greeting,
        "intents": {
            k: {"description": v.description, "examples": v.examples}
            for k, v in cfg.intents.items()
        },
    }


@router.get("")
def list_all_industries() -> list[dict]:
    return [_industry_out(cfg) for cfg in list_industries()]