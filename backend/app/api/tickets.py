from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.api.deps import get_current_user, require_roles
from app.core.db import get_db
from app.models import Conversation, Message, Ticket, TicketStatus, User
from app.schemas.ticket import ResolveRequest, TicketOut
from app.services.tickets import (
    claim_ticket,
    close_ticket,
    get_ticket_or_404,
    reopen_ticket,
    resolve_ticket,
    unclaim_ticket,
)

router = APIRouter(prefix="/api/tickets", tags=["tickets"])


def _require_assignee_or_admin(ticket: Ticket, user: User) -> None:
    if user.role.value != "admin" and ticket.assignee_id != user.id:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN, detail="只能操作自己接的工单"
        )


def _run(operation, *args):
    """执行状态机操作,非法迁移转 409。"""
    try:
        return operation(*args)
    except ValueError as exc:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=str(exc))


@router.get("", response_model=list[TicketOut])
def list_tickets(
    ticket_status: TicketStatus | None = Query(default=None, alias="status"),
    db: Session = Depends(get_db),
    _: User = Depends(require_roles("agent", "admin")),
) -> list[TicketOut]:
    stmt = select(Ticket)
    if ticket_status is not None:
        stmt = stmt.where(Ticket.status == ticket_status)
    else:
        # 默认队列:未处理(open)优先,再处理中(in_progress)
        stmt = stmt.where(
            Ticket.status.in_([TicketStatus.open, TicketStatus.in_progress])
        )
    stmt = stmt.order_by(
        (Ticket.status == TicketStatus.open).desc(),
        Ticket.created_at.asc(),
    )
    tickets = db.scalars(stmt).all()
    return [TicketOut.model_validate(t) for t in tickets]


@router.get("/{ticket_id}", response_model=TicketOut)
def get_ticket(
    ticket_id: UUID,
    db: Session = Depends(get_db),
    _: User = Depends(require_roles("agent", "admin")),
) -> TicketOut:
    return TicketOut.model_validate(get_ticket_or_404(db, ticket_id))


@router.get("/{ticket_id}/conversation")
def get_ticket_conversation(
    ticket_id: UUID,
    db: Session = Depends(get_db),
    _: User = Depends(require_roles("agent", "admin")),
) -> dict:
    ticket = get_ticket_or_404(db, ticket_id)
    conv = db.get(Conversation, ticket.conversation_id)
    messages = db.scalars(
        select(Message)
        .where(Message.conversation_id == conv.id)
        .order_by(Message.created_at, Message.id)
    ).all()
    return {
        "conversation": {
            "id": str(conv.id),
            "title": conv.title,
            "industry": conv.industry,
            "status": conv.status.value,
        },
        "messages": [
            {
                "id": str(m.id),
                "role": m.role.value,
                "content": m.content,
                "intent": m.intent,
                "created_at": m.created_at.isoformat(),
            }
            for m in messages
        ],
    }


@router.post("/{ticket_id}/claim", response_model=TicketOut)
def claim(
    ticket_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(require_roles("agent", "admin")),
) -> TicketOut:
    ticket = get_ticket_or_404(db, ticket_id)
    ticket = _run(claim_ticket, db, ticket, user)
    return TicketOut.model_validate(ticket)


@router.post("/{ticket_id}/unclaim", response_model=TicketOut)
def unclaim(
    ticket_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(require_roles("agent", "admin")),
) -> TicketOut:
    ticket = get_ticket_or_404(db, ticket_id)
    _require_assignee_or_admin(ticket, user)
    ticket = _run(unclaim_ticket, db, ticket)
    return TicketOut.model_validate(ticket)


@router.post("/{ticket_id}/resolve", response_model=TicketOut)
def resolve(
    ticket_id: UUID,
    payload: ResolveRequest,
    db: Session = Depends(get_db),
    user: User = Depends(require_roles("agent", "admin")),
) -> TicketOut:
    ticket = get_ticket_or_404(db, ticket_id)
    _require_assignee_or_admin(ticket, user)
    ticket = _run(resolve_ticket, db, ticket, payload.note)
    return TicketOut.model_validate(ticket)


@router.post("/{ticket_id}/close", response_model=TicketOut)
def close(
    ticket_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(require_roles("agent", "admin")),
) -> TicketOut:
    ticket = get_ticket_or_404(db, ticket_id)
    _require_assignee_or_admin(ticket, user)
    conv = db.get(Conversation, ticket.conversation_id)
    ticket = _run(close_ticket, db, ticket, conv)
    return TicketOut.model_validate(ticket)


@router.post("/{ticket_id}/reopen", response_model=TicketOut)
def reopen(
    ticket_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(require_roles("agent", "admin")),
) -> TicketOut:
    ticket = get_ticket_or_404(db, ticket_id)
    _require_assignee_or_admin(ticket, user)
    ticket = _run(reopen_ticket, db, ticket)
    return TicketOut.model_validate(ticket)