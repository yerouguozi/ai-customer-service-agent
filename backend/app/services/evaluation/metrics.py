from sqlalchemy import select
from sqlalchemy.orm import Session

from app.models import Conversation, EvalRun, Message, Ticket, TicketStatus


def compute_metrics(db: Session, industry: str) -> dict:
    """在线指标:评分 / 已解决 / 工单解决率 / 平均解决时长 + 最近一次离线评测。"""
    msg_rows = db.execute(
        select(Message.rating, Message.resolved)
        .join(Conversation, Message.conversation_id == Conversation.id)
        .where(Conversation.industry == industry)
    ).all()

    rated = [r for r in msg_rows if r.rating is not None]
    positive = sum(1 for r in rated if r.rating > 0)
    negative = sum(1 for r in rated if r.rating < 0)
    resolved_count = sum(1 for r in msg_rows if r.resolved)
    total = len(msg_rows)

    tickets = db.scalars(
        select(Ticket)
        .join(Conversation, Ticket.conversation_id == Conversation.id)
        .where(Conversation.industry == industry)
    ).all()
    closed_count = sum(
        1 for t in tickets if t.status in (TicketStatus.resolved, TicketStatus.closed)
    )
    durations: list[float] = []
    for t in tickets:
        end = t.resolved_at or t.closed_at
        if end is not None:
            durations.append((end - t.created_at).total_seconds() / 3600)

    latest_run = db.scalars(
        select(EvalRun)
        .where(EvalRun.industry == industry)
        .order_by(EvalRun.created_at.desc())
        .limit(1)
    ).first()

    base = {
        "industry": industry,
        "rating_positive": positive,
        "rating_negative": negative,
        "rating_total": len(rated),
        "avg_rating": round(sum(r.rating for r in rated) / len(rated), 2) if rated else None,
        "resolved_count": resolved_count,
        "message_total": total,
        "online_resolution_rate": round(resolved_count / total, 4) if total else None,
        "ticket_total": len(tickets),
        "ticket_closed": closed_count,
        "ticket_resolution_rate": round(closed_count / len(tickets), 4) if tickets else None,
        "avg_resolution_hours": round(sum(durations) / len(durations), 2) if durations else None,
    }
    if latest_run is None:
        base["latest_offline"] = None
    else:
        base["latest_offline"] = {
            "run_id": str(latest_run.id),
            "dataset_size": latest_run.dataset_size,
            "intent_accuracy": latest_run.intent_accuracy,
            "resolution_rate": latest_run.resolution_rate,
            "escalation_precision": latest_run.escalation_precision,
            "escalation_recall": latest_run.escalation_recall,
            "created_at": latest_run.created_at.isoformat(),
        }
    return base