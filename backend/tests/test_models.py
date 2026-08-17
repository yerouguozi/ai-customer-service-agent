import pytest
from sqlalchemy.exc import IntegrityError

from app.models import (
    Conversation,
    ConversationStatus,
    Message,
    MessageRole,
    Ticket,
    TicketPriority,
    TicketStatus,
    User,
    UserRole,
)


def test_user_defaults(db_session):
    user = User(username="alice", hashed_password="x")
    db_session.add(user)
    db_session.commit()
    db_session.refresh(user)

    assert user.id is not None
    assert user.role == UserRole.customer
    assert user.created_at is not None


def test_username_unique(db_session):
    db_session.add(User(username="bob", hashed_password="x"))
    db_session.commit()

    db_session.add(User(username="bob", hashed_password="y"))
    with pytest.raises(IntegrityError):
        db_session.commit()


def test_conversation_and_message_cascade(db_session):
    user = User(username="carol", hashed_password="x")
    db_session.add(user)
    db_session.flush()

    conv = Conversation(user_id=user.id, industry="hr")
    db_session.add(conv)
    db_session.flush()

    msg = Message(conversation_id=conv.id, role=MessageRole.user, content="你好")
    db_session.add(msg)
    db_session.commit()
    db_session.refresh(conv)

    assert conv.status == ConversationStatus.active
    assert len(conv.messages) == 1

    db_session.delete(conv)
    db_session.commit()

    assert db_session.get(Message, msg.id) is None


def test_ticket_defaults_and_unique_conversation(db_session):
    user = User(username="dave", hashed_password="x")
    db_session.add(user)
    db_session.flush()

    conv = Conversation(user_id=user.id)
    db_session.add(conv)
    db_session.flush()

    ticket = Ticket(conversation_id=conv.id, user_id=user.id)
    db_session.add(ticket)
    db_session.commit()
    db_session.refresh(ticket)

    assert ticket.status == TicketStatus.open
    assert ticket.priority == TicketPriority.medium
    assert ticket.created_at is not None

    db_session.add(Ticket(conversation_id=conv.id, user_id=user.id))
    with pytest.raises(IntegrityError):
        db_session.commit()