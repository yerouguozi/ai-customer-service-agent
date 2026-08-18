import uuid
from datetime import datetime

from pydantic import BaseModel, ConfigDict, Field

from app.models import TicketPriority, TicketStatus


class TicketOut(BaseModel):
    id: uuid.UUID
    conversation_id: uuid.UUID
    user_id: uuid.UUID
    assignee_id: uuid.UUID | None
    status: TicketStatus
    priority: TicketPriority
    category: str | None
    summary: str | None
    resolution_note: str | None
    created_at: datetime
    claimed_at: datetime | None
    resolved_at: datetime | None
    closed_at: datetime | None

    model_config = ConfigDict(from_attributes=True)


class ResolveRequest(BaseModel):
    note: str | None = Field(default=None, max_length=2000)