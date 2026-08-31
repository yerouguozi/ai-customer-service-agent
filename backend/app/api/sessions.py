import json
import threading
from datetime import timedelta
from queue import Queue
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, status
from fastapi.responses import StreamingResponse
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.api.deps import get_current_user
from app.core.db import get_db
from app.models import Conversation, Message, MessageRole, User, utcnow
from app.schemas.evaluation import RatingRequest
from app.schemas.session import MessageCreate, MessageOut, SessionCreate, SessionOut
from app.services.agent.graph import run_agent
from app.services.agent.llm import DeepSeekLLM, StreamingLLM, get_llm
from app.services.ratelimit import get_rate_limiter
from app.services.sessions import (
    add_message_with_agent,
    get_owned_conversation_or_404,
    get_pending,
    get_recent_history,
    invalidate_history_cache,
)
from app.services.tickets import create_ticket_if_needed

router = APIRouter(prefix="/api/sessions", tags=["sessions"])


def rate_limit_messages(user: User = Depends(get_current_user)) -> User:
    limiter = get_rate_limiter()
    if not limiter.allow(f"msg:{user.id}"):
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="消息发送太频繁,请稍后再试",
        )
    return user


@router.post("", response_model=SessionOut, status_code=201)
def create_session(
    payload: SessionCreate,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> SessionOut:
    conv = Conversation(
        user_id=user.id,
        title=payload.title or "新会话",
        industry=payload.industry,
    )
    db.add(conv)
    db.commit()
    db.refresh(conv)
    return SessionOut.model_validate(conv)


@router.get("", response_model=list[SessionOut])
def list_sessions(
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> list[SessionOut]:
    convs = db.scalars(
        select(Conversation)
        .where(Conversation.user_id == user.id)
        .order_by(Conversation.updated_at.desc())
    ).all()
    return [SessionOut.model_validate(c) for c in convs]


@router.get("/{session_id}", response_model=SessionOut)
def get_session(
    session_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> SessionOut:
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    return SessionOut.model_validate(conv)


@router.delete("/{session_id}", status_code=204)
def delete_session(
    session_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> None:
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    db.delete(conv)
    db.commit()
    invalidate_history_cache(conv.id)


@router.get("/{session_id}/messages", response_model=list[MessageOut])
def list_messages(
    session_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> list[MessageOut]:
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    msgs = db.scalars(
        select(Message)
        .where(Message.conversation_id == conv.id)
        .order_by(Message.created_at, Message.id)
    ).all()
    return [MessageOut.model_validate(m) for m in msgs]


@router.post(
    "/{session_id}/messages", response_model=list[MessageOut], status_code=201
)
def send_message(
    session_id: UUID,
    payload: MessageCreate,
    db: Session = Depends(get_db),
    _: User = Depends(rate_limit_messages),
    user: User = Depends(get_current_user),
) -> list[MessageOut]:
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    user_msg, assistant_msg = add_message_with_agent(db, conv, payload.content)
    return [
        MessageOut.model_validate(user_msg),
        MessageOut.model_validate(assistant_msg),
    ]


@router.post("/{session_id}/messages/stream")
def stream_message(
    session_id: UUID,
    payload: MessageCreate,
    db: Session = Depends(get_db),
    _: User = Depends(rate_limit_messages),
    user: User = Depends(get_current_user),
) -> StreamingResponse:
    """SSE 真流式:LLM 逐 token 推送;携带上一轮 pending。"""
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    now = utcnow()
    content = payload.content

    user_msg = Message(
        conversation_id=conv.id,
        role=MessageRole.user,
        content=content,
        created_at=now,
    )
    db.add(user_msg)
    if conv.title == "新会话":
        conv.title = content[:30]
    history = get_recent_history(db, conv.id)
    pending = get_pending(db, conv.id)
    db.commit()
    db.refresh(user_msg)

    q: Queue = Queue()
    box: dict = {}

    def worker():
        try:
            llm = get_llm()
            if isinstance(llm, DeepSeekLLM):
                llm = StreamingLLM(llm, q)
            box["state"] = run_agent(
                conv.industry,
                content,
                history=history,
                llm=llm,
                pending=pending,
            )
        except Exception as exc:  # noqa: BLE001
            box["error"] = str(exc)
        finally:
            q.put(None)

    threading.Thread(target=worker, daemon=True).start()

    def event_stream():
        yield "event: start\ndata: {}\n\n"
        parts: list[str] = []
        while True:
            item = q.get()
            if item is None:
                break
            parts.append(item)
            yield f"event: delta\ndata: {json.dumps({'text': item}, ensure_ascii=False)}\n\n"

        state = box.get("state") or {}
        reply = "".join(parts) or state.get("reply") or ""
        if not reply:
            reply = "抱歉,回复失败,请稍后再试。"
        if not parts:
            yield f"event: delta\ndata: {json.dumps({'text': reply}, ensure_ascii=False)}\n\n"

        assistant = Message(
            conversation_id=conv.id,
            role=MessageRole.assistant,
            content=reply,
            intent=state.get("intent"),
            sources=state.get("sources"),
            tool_calls=state.get("tool_calls"),
            created_at=now + timedelta(microseconds=1),
        )
        db.add(assistant)
        conv.updated_at = now
        if state.get("needs_escalation"):
            create_ticket_if_needed(
                db, conv, category=state.get("intent"), summary=content
            )
        db.commit()
        invalidate_history_cache(conv.id)
        db.refresh(assistant)
        done_payload = {
            "id": str(assistant.id),
            "role": assistant.role.value,
            "content": reply,
            "intent": assistant.intent,
            "sources": assistant.sources,
            "tool_calls": assistant.tool_calls,
            "rating": None,
            "resolved": None,
            "created_at": assistant.created_at.isoformat(),
        }
        yield f"event: done\ndata: {json.dumps(done_payload, ensure_ascii=False)}\n\n"

    return StreamingResponse(event_stream(), media_type="text/event-stream")


@router.post("/{session_id}/escalate")
def escalate_session(
    session_id: UUID,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> dict:
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    ticket = create_ticket_if_needed(
        db, conv, category="manual", summary="用户手动转人工"
    )
    if ticket is None:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT, detail="已有未处理的转人工工单"
        )
    return {"ticket_id": str(ticket.id), "status": conv.status.value}


@router.post(
    "/{session_id}/messages/{message_id}/rating", response_model=MessageOut
)
def rate_message(
    session_id: UUID,
    message_id: UUID,
    payload: RatingRequest,
    db: Session = Depends(get_db),
    user: User = Depends(get_current_user),
) -> MessageOut:
    conv = get_owned_conversation_or_404(db, session_id, user.id)
    msg = db.get(Message, message_id)
    if msg is None or msg.conversation_id != conv.id:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND, detail="消息不存在"
        )
    if msg.role != MessageRole.assistant:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST, detail="只能给客服回复评分"
        )
    msg.rating = payload.rating
    if payload.resolved is not None:
        msg.resolved = payload.resolved
    msg.rated_at = utcnow()
    db.commit()
    db.refresh(msg)
    return MessageOut.model_validate(msg)