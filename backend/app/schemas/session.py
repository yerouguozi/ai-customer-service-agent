import uuid
from datetime import datetime

from pydantic import BaseModel, ConfigDict, Field

from app.models import ConversationStatus, MessageRole


class SessionCreate(BaseModel):
    title: str | None = Field(default=None, max_length=255)
    industry: str = Field(default="ecommerce", max_length=32)


class SessionOut(BaseModel):
    id: uuid.UUID
    title: str
    industry: str
    status: ConversationStatus
    created_at: datetime
    updated_at: datetime

    model_config = ConfigDict(from_attributes=True)


class MessageCreate(BaseModel):
    content: str = Field(min_length=1, max_length=4000)


class MessageOut(BaseModel):
    id: uuid.UUID
    role: MessageRole
    content: str
    intent: str | None
    sources: list | None
    tool_calls: list | None
    rating: int | None
    resolved: bool | None
    created_at: datetime

    model_config = ConfigDict(from_attributes=True)