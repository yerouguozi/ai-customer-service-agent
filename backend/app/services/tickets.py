from datetime import timedelta
from uuid import UUID

from fastapi import HTTPException, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.core.config import get_settings
from app.models import (
    Conversation,
    ConversationStatus,
    Ticket,
    TicketPriority,
    TicketStatus,
    User,
    utcnow,
)


def get_ticket_or_404(db: Session, ticket_id: UUID) -> Ticket:
    ticket = db.get(Ticket, ticket_id)
    if ticket is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="工单不存在")
    return ticket


def _open_ticket_exists(db: Session, conversation_id: UUID) -> bool:
    existing = db.scalar(
        select(Ticket).where(
            Ticket.conversation_id == conversation_id,
            Ticket.status.in_([TicketStatus.open, TicketStatus.in_progress]),
        )
    )
    return existing is not None


def create_ticket_if_needed(
    db: Session, conv: Conversation, category: str, summary: str
) -> Ticket | None:
    """转人工时自动建单;已有未处理工单则不重复创建。"""
    if _open_ticket_exists(db, conv.id):
        return None
    ticket = Ticket(
        conversation_id=conv.id,
        user_id=conv.user_id,
        category=category or None,
        summary=(summary[:500] if summary else None),
        status=TicketStatus.open,
    )
    db.add(ticket)
    conv.status = ConversationStatus.escalated
    db.commit()
    db.refresh(ticket)
    return ticket


def flag_stale_tickets(db: Session, hours: int | None = None) -> int:
    """把超时未处理的 open 工单升级为高优先级,返回处理数量。"""
    settings = get_settings()
    hours = hours or settings.stale_ticket_hours
    cutoff = utcnow() - timedelta(hours=hours)
    tickets = db.scalars(
        select(Ticket).where(
            Ticket.status == TicketStatus.open,
            Ticket.created_at < cutoff,
            Ticket.priority != TicketPriority.high,
        )
    ).all()
    for ticket in tickets:
        ticket.priority = TicketPriority.high
    db.commit()
    return len(tickets)


def claim_ticket(db: Session, ticket: Ticket, agent: User) -> Ticket:
    if ticket.status is not TicketStatus.open:
        raise ValueError(f"工单状态 {ticket.status.value} 不能接单,仅 open 可接单")
    ticket.status = TicketStatus.in_progress
    ticket.assignee_id = agent.id
    ticket.claimed_at = utcnow()
    db.commit()
    db.refresh(ticket)
    return ticket


def unclaim_ticket(db: Session, ticket: Ticket) -> Ticket:
    if ticket.status is not TicketStatus.in_progress:
        raise ValueError("仅 in_progress 工单可退回队列")
    ticket.status = TicketStatus.open
    ticket.assignee_id = None
    ticket.claimed_at = None
    db.commit()
    db.refresh(ticket)
    return ticket


def resolve_ticket(db: Session, ticket: Ticket, note: str | None) -> Ticket:
    if ticket.status is not TicketStatus.in_progress:
        raise ValueError("仅 in_progress 工单可标记解决")
    ticket.status = TicketStatus.resolved
    ticket.resolution_note = note
    ticket.resolved_at = utcnow()
    db.commit()
    db.refresh(ticket)
    return ticket


def close_ticket(db: Session, ticket: Ticket, conv: Conversation) -> Ticket:
    if ticket.status is not TicketStatus.resolved:
        raise ValueError("仅 resolved 工单可关闭")
    ticket.status = TicketStatus.closed
    ticket.closed_at = utcnow()
    conv.status = ConversationStatus.closed
    conv.closed_at = utcnow()
    db.commit()
    db.refresh(ticket)
    return ticket


def reopen_ticket(db: Session, ticket: Ticket) -> Ticket:
    if ticket.status is not TicketStatus.resolved:
        raise ValueError("仅 resolved 工单可重开")
    ticket.status = TicketStatus.in_progress
    ticket.resolved_at = None
    ticket.resolution_note = None
    db.commit()
    db.refresh(ticket)
    return ticket