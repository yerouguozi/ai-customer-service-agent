from app.core.security import create_access_token, hash_password, verify_password
from app.models import User, UserRole


def test_password_hash_and_verify():
    hashed = hash_password("secret123")
    assert hashed != "secret123"
    assert hashed.startswith("pbkdf2_sha256$")
    assert verify_password("secret123", hashed)
    assert not verify_password("wrong-password", hashed)


def test_register_and_me(client):
    resp = client.post(
        "/api/auth/register", json={"username": "alice", "password": "secret123"}
    )
    assert resp.status_code == 201
    body = resp.json()
    assert body["user"]["username"] == "alice"
    assert body["user"]["role"] == "customer"
    assert body["access_token"]

    me = client.get(
        "/api/auth/me", headers={"Authorization": f"Bearer {body['access_token']}"}
    )
    assert me.status_code == 200
    assert me.json()["username"] == "alice"


def test_register_duplicate(client):
    first = client.post(
        "/api/auth/register", json={"username": "bob", "password": "secret123"}
    )
    assert first.status_code == 201
    dup = client.post(
        "/api/auth/register", json={"username": "bob", "password": "secret123"}
    )
    assert dup.status_code == 409


def test_login_success_and_failure(client):
    client.post(
        "/api/auth/register", json={"username": "carol", "password": "secret123"}
    )
    ok = client.post(
        "/api/auth/login", json={"username": "carol", "password": "secret123"}
    )
    assert ok.status_code == 200
    assert ok.json()["access_token"]

    bad = client.post(
        "/api/auth/login", json={"username": "carol", "password": "wrong"}
    )
    assert bad.status_code == 401


def test_me_requires_token(client):
    resp = client.get("/api/auth/me")
    assert resp.status_code == 401


def test_expired_token_rejected(client, db_session):
    user = User(
        username="eve", hashed_password=hash_password("secret123"), role=UserRole.customer
    )
    db_session.add(user)
    db_session.commit()

    token = create_access_token(user.id, user.role.value, expires_minutes=-1)
    resp = client.get("/api/auth/me", headers={"Authorization": f"Bearer {token}"})
    assert resp.status_code == 401


def test_role_guard(client, db_session):
    admin = User(
        username="admin1", hashed_password=hash_password("secret123"), role=UserRole.admin
    )
    customer = User(
        username="cust1", hashed_password=hash_password("secret123"), role=UserRole.customer
    )
    db_session.add_all([admin, customer])
    db_session.commit()

    admin_token = client.post(
        "/api/auth/login", json={"username": "admin1", "password": "secret123"}
    ).json()["access_token"]
    cust_token = client.post(
        "/api/auth/login", json={"username": "cust1", "password": "secret123"}
    ).json()["access_token"]

    ok = client.get("/api/users", headers={"Authorization": f"Bearer {admin_token}"})
    assert ok.status_code == 200
    assert len(ok.json()) == 2

    forbidden = client.get("/api/users", headers={"Authorization": f"Bearer {cust_token}"})
    assert forbidden.status_code == 403