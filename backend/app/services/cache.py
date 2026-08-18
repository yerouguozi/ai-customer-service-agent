"""会话记忆缓存:MemoryCache(默认) / RedisCache(可选),Redis 不可用自动降级。"""
from __future__ import annotations

import json
import time
from functools import lru_cache

from app.core.config import get_settings


class MemoryCache:
    """进程内缓存:dict + TTL + JSON 序列化。"""

    def __init__(self):
        self._store: dict[str, tuple[float, str]] = {}

    def get(self, key: str):
        item = self._store.get(key)
        if item is None:
            return None
        expires, raw = item
        if time.time() > expires:
            self._store.pop(key, None)
            return None
        return json.loads(raw)

    def set(self, key: str, value, ttl: int = 300) -> None:
        self._store[key] = (
            time.time() + ttl,
            json.dumps(value, ensure_ascii=False),
        )

    def delete(self, key: str) -> None:
        self._store.pop(key, None)

    def clear(self) -> None:
        self._store.clear()


class RedisCache:
    """Redis 缓存;连接失败/超时静默降级(不缓存、不抛错)。"""

    def __init__(self, url: str, ttl: int = 300, client=None):
        if client is not None:
            self._client = client
        else:
            import redis

            self._client = redis.Redis.from_url(
                url,
                decode_responses=True,
                socket_connect_timeout=2,
                socket_timeout=2,
            )
        self.ttl = ttl

    def get(self, key: str):
        try:
            raw = self._client.get(key)
            return json.loads(raw) if raw else None
        except Exception:  # noqa: BLE001
            return None

    def set(self, key: str, value, ttl: int | None = None) -> None:
        try:
            self._client.setex(
                key, ttl or self.ttl, json.dumps(value, ensure_ascii=False)
            )
        except Exception:  # noqa: BLE001
            pass

    def delete(self, key: str) -> None:
        try:
            self._client.delete(key)
        except Exception:  # noqa: BLE001
            pass


@lru_cache
def get_cache():
    """有 REDIS_URL 用 Redis,否则用内存;Redis 初始化失败也退回内存。"""
    settings = get_settings()
    if settings.redis_url:
        try:
            return RedisCache(settings.redis_url, ttl=settings.history_cache_ttl)
        except Exception:  # noqa: BLE001
            return MemoryCache()
    return MemoryCache()


history_cache = get_cache()


def history_key(conversation_id) -> str:
    return f"history:{conversation_id}"