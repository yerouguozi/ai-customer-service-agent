from fastapi import FastAPI

from app.api.auth import auth_router, users_router
from app.api.evaluation import router as evaluation_router
from app.api.industries import router as industries_router
from app.api.rag import router as rag_router
from app.api.sessions import router as sessions_router
from app.api.tickets import router as tickets_router
from app.core.config import get_settings

settings = get_settings()

app = FastAPI(title=settings.app_name, version="0.9.0")

app.include_router(auth_router)
app.include_router(users_router)
app.include_router(sessions_router)
app.include_router(industries_router)
app.include_router(rag_router)
app.include_router(tickets_router)
app.include_router(evaluation_router)


@app.get("/api/health")
def health() -> dict[str, str]:
    return {"status": "ok"}