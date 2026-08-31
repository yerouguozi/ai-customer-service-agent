from datetime import timedelta
from uuid import UUID

from fastapi import HTTPException, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.core.config import get_settings
from app.models import Conversation, Message, MessageRole, utcnow
from app.services.agent.graph import run_agent
from app.services.cache import history_cache, history_key
from app.services.tickets import create_ticket_if_needed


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


def _recent_history(db: Session, conversation_id: UUID, limit: int = 6) -> list[dict]:
    rows = db.scalars(
        select(Message)
        .where(Message.conversation_id == conversation_id)
        .order_by(Message.created_at.desc(), Message.id.desc())
        .limit(limit)
    ).all()
    return [{"role": m.role.value, "content": m.content} for m in reversed(rows)]


def get_recent_history(db: Session, conversation_id: UUID, limit: int = 6) -> list[dict]:
    """最近 N 条历史:缓存命中即返,未命中回源并回填;写后需调用 invalidate。"""
    key = history_key(conversation_id)
    cached = history_cache.get(key)
    if cached is not None:
        return cached
    history = _recent_history(db, conversation_id, limit)
    history_cache.set(key, history, ttl=get_settings().history_cache_ttl)
    return history


def invalidate_history_cache(conversation_id: UUID) -> None:
    history_cache.delete(history_key(conversation_id))


def get_pending(db: Session, conversation_id: UUID) -> dict | None:
    """从最后一条 assistant 消息读取待处理交互(澄清/确认),没有则 None。"""
    msg = db.scalars(
        select(Message)
        .where(
            Message.conversation_id == conversation_id,
            Message.role == MessageRole.assistant,
        )
        .order_by(Message.created_at.desc(), Message.id.desc())
        .limit(1)
    ).first()
    if not msg or not msg.tool_calls:
        return None
    last = msg.tool_calls[-1]
    if isinstance(last, dict) and last.get("status") == "awaiting":
        return last.get("pending")
    return None


def add_message_with_agent(
    db: Session, conv: Conversation, content: str, llm=None
) -> tuple[Message, Message]:
    """写入用户消息,跑 Agent 链路生成回复;携带上一轮 pending。"""
    now = utcnow()
    history = _recent_history(db, conv.id)
    pending = get_pending(db, conv.id)

    user_msg = Message(
        conversation_id=conv.id,
        role=MessageRole.user,
        content=content,
        created_at=now,
    )
    db.add(user_msg)

    if conv.title == "新会话":
        conv.title = content[:30]

    result = run_agent(
        conv.industry, content, history=history, llm=llm, pending=pending
    )
    if result.get("needs_escalation"):
        create_ticket_if_needed(
            db, conv, category=result.get("intent"), summary=content
        )
    assistant_msg = Message(
        conversation_id=conv.id,
        role=MessageRole.assistant,
        content=result.get("reply") or "抱歉,暂时无法回复,请稍后再试。",
        intent=result.get("intent"),
        sources=result.get("sources"),
        tool_calls=result.get("tool_calls"),
        created_at=now + timedelta(microseconds=1),
    )
    db.add(assistant_msg)

    conv.updated_at = now
    db.commit()
    invalidate_history_cache(conv.id)
    db.refresh(user_msg)
    db.refresh(assistant_msg)
    return user_msg, assistant_msg