from datetime import timedelta
from uuid import UUID

from fastapi import HTTPException, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.models import Conversation, Message, MessageRole, utcnow

STUB_ASSISTANT_REPLY = (
    "【占位回复】AI 客服链路将在 Task 6 接入。当前已收到你的消息,"
    "稍后会有真正的智能回复。"
)


def get_owned_conversation_or_404(
    db: Session, conversation_id: UUID, user_id: UUID
) -> Conversation:
    """按属主查询会话;不存在或不属于该用户一律 404(不泄露资源存在性)。"""
    conv = db.scalar(
        select(Conversation).where(
            Conversation.id == conversation_id,
            Conversation.user_id == user_id,
        )
    )
    if conv is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND, detail="会话不存在"
        )
    return conv


def add_message_with_stub_reply(
    db: Session, conv: Conversation, content: str
) -> tuple[Message, Message]:
    """写入用户消息 + 占位回复。Task 6 将把占位回复替换为真实 Agent 管线。"""
    now = utcnow()
    user_msg = Message(
        conversation_id=conv.id,
        role=MessageRole.user,
        content=content,
        created_at=now,
    )
    db.add(user_msg)

    if conv.title == "新会话":
        conv.title = content[:30]

    assistant_msg = Message(
        conversation_id=conv.id,
        role=MessageRole.assistant,
        content=STUB_ASSISTANT_REPLY,
        # 回复比用户消息晚 1 微秒,保证按时间排序时顺序确定
        created_at=now + timedelta(microseconds=1),
    )
    db.add(assistant_msg)

    conv.updated_at = now
    db.commit()
    db.refresh(user_msg)
    db.refresh(assistant_msg)
    return user_msg, assistant_msg