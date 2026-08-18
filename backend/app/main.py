from contextlib import asynccontextmanager

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware

from app.api.auth import auth_router, users_router
from app.api.evaluation import router as evaluation_router
from app.api.industries import router as industries_router
from app.api.rag import router as rag_router
from app.api.sessions import router as sessions_router
from app.api.tickets import router as tickets_router
from app.core.config import get_settings
from app.core.db import SessionLocal
from app.services.tickets import flag_stale_tickets

settings = get_settings()


def _run_stale_ticket_job() -> None:
    with SessionLocal() as db:
        flag_stale_tickets(db)


@asynccontextmanager
async def lifespan(app: FastAPI):
    scheduler = None
    if settings.scheduler_enabled:
        from apscheduler.schedulers.background import BackgroundScheduler

        scheduler = BackgroundScheduler()
        scheduler.add_job(_run_stale_ticket_job, "interval", hours=1)
        scheduler.start()
    yield
    if scheduler is not None:
        scheduler.shutdown(wait=False)


app = FastAPI(title=settings.app_name, version="1.3.0", lifespan=lifespan)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["http://localhost:5173", "http://127.0.0.1:5173"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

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