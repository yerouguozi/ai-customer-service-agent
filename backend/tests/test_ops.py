import time
from datetime import timedelta
from pathlib import Path

from app.core.security import hash_password
from app.models import (
    Conversation,
    Ticket,
    TicketPriority,
    TicketStatus,
    User,
    UserRole,
    utcnow,
)
from app.services.ratelimit import SlidingWindowLimiter
from app.services.tickets import flag_stale_tickets


def _auth(token: str) -> dict:
    return {"Authorization": f"Bearer {token}"}


def _register(client, username: str) -> str:
    resp = client.post(
        "/api/auth/register", json={"username": username, "password": "secret123"}
    )
    assert resp.status_code == 201
    return resp.json()["access_token"]


def test_sliding_window_limiter():
    limiter = SlidingWindowLimiter(limit=2, window_seconds=1)
    assert limiter.allow("u1")
    assert limiter.allow("u1")
    assert not limiter.allow("u1")
    # 不同 key 互不影响
    assert limiter.allow("u2")
    # 窗口过后恢复
    time.sleep(1.1)
    assert limiter.allow("u1")


def test_api_rate_limit(client):
    token = _register(client, "ratelimituser")
    sid = client.post("/api/sessions", json={}, headers=_auth(token)).json()["id"]
    last = None
    for i in range(11):
        last = client.post(
            f"/api/sessions/{sid}/messages",
            json={"content": f"msg {i}"},
            headers=_auth(token),
        )
    assert last.status_code == 429


def test_flag_stale_tickets(db_session):
    user = User(
        username="staleticket",
        hashed_password=hash_password("x"),
        role=UserRole.customer,
    )
    db_session.add(user)
    db_session.flush()

    old_conv = Conversation(user_id=user.id, industry="ecommerce")
    new_conv = Conversation(user_id=user.id, industry="ecommerce")
    db_session.add_all([old_conv, new_conv])
    db_session.flush()

    old_ticket = Ticket(
        conversation_id=old_conv.id,
        user_id=user.id,
        status=TicketStatus.open,
        priority=TicketPriority.medium,
        created_at=utcnow() - timedelta(hours=25),
    )
    new_ticket = Ticket(
        conversation_id=new_conv.id,
        user_id=user.id,
        status=TicketStatus.open,
        priority=TicketPriority.medium,
        created_at=utcnow() - timedelta(hours=1),
    )
    db_session.add_all([old_ticket, new_ticket])
    db_session.commit()

    count = flag_stale_tickets(db_session, hours=24)
    assert count == 1
    db_session.refresh(old_ticket)
    db_session.refresh(new_ticket)
    assert old_ticket.priority == TicketPriority.high
    assert new_ticket.priority == TicketPriority.medium


def test_flag_stale_cli_exists():
    cli = Path(__file__).resolve().parents[1] / "scripts" / "flag_stale_tickets.py"
    assert cli.is_file()
    content = cli.read_text(encoding="utf-8")
    assert "flag_stale_tickets" in content