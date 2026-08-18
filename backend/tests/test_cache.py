import fakeredis

from app.core.security import hash_password
from app.models import Conversation, Message, MessageRole, User, UserRole
from app.services.cache import MemoryCache, RedisCache, history_cache, history_key
from app.services.sessions import get_recent_history, invalidate_history_cache


def test_memory_cache_roundtrip_and_expire():
    cache = MemoryCache()
    cache.set("k", [{"role": "user", "content": "hi"}], ttl=60)
    assert cache.get("k") == [{"role": "user", "content": "hi"}]

    cache.set("exp", {"x": 1}, ttl=-1)
    assert cache.get("exp") is None

    cache.delete("k")
    assert cache.get("k") is None


def test_redis_cache_with_fakeredis():
    client = fakeredis.FakeRedis(decode_responses=True)
    cache = RedisCache("redis://localhost:6379/0", ttl=60, client=client)
    cache.set("k", {"a": 1})
    assert cache.get("k") == {"a": 1}
    cache.delete("k")
    assert cache.get("k") is None


def test_redis_cache_degrades_on_error():
    class BrokenClient:
        def get(self, key):
            raise RuntimeError("redis down")

        def setex(self, *args, **kwargs):
            raise RuntimeError("redis down")

        def delete(self, key):
            raise RuntimeError("redis down")

    cache = RedisCache("redis://localhost:6379/0", ttl=60, client=BrokenClient())
    assert cache.get("k") is None
    cache.set("k", {"a": 1})  # 不应抛错
    cache.delete("k")  # 不应抛错


def test_recent_history_cache_and_invalidate(db_session):
    user = User(
        username="cacheuser",
        hashed_password=hash_password("x"),
        role=UserRole.customer,
    )
    db_session.add(user)
    db_session.flush()
    conv = Conversation(user_id=user.id, industry="ecommerce")
    db_session.add(conv)
    db_session.flush()
    db_session.add(
        Message(conversation_id=conv.id, role=MessageRole.user, content="你好")
    )
    db_session.commit()

    history = get_recent_history(db_session, conv.id)
    assert history == [{"role": "user", "content": "你好"}]
    assert history_cache.get(history_key(conv.id)) is not None

    invalidate_history_cache(conv.id)
    assert history_cache.get(history_key(conv.id)) is None