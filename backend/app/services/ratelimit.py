"""滑动窗口限流:进程内实现,接口化便于未来换 Redis。"""
from __future__ import annotations

import time
from collections import defaultdict, deque
from functools import lru_cache

from app.core.config import get_settings


class SlidingWindowLimiter:
    """滑动窗口限流:key → 时间戳队列,窗口内达到上限即拒绝。"""

    def __init__(self, limit: int = 10, window_seconds: int = 60):
        self.limit = limit
        self.window = window_seconds
        self._hits: dict[str, deque] = defaultdict(deque)

    def allow(self, key: str) -> bool:
        now = time.time()
        q = self._hits[key]
        while q and now - q[0] > self.window:
            q.popleft()
        if len(q) >= self.limit:
            return False
        q.append(now)
        return True

    def clear(self) -> None:
        self._hits.clear()


@lru_cache
def get_rate_limiter() -> SlidingWindowLimiter:
    settings = get_settings()
    return SlidingWindowLimiter(
        limit=settings.rate_limit_max,
        window_seconds=settings.rate_limit_window_seconds,
    )