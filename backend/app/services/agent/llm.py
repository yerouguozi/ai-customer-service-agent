from __future__ import annotations

import json
import re
import time
from queue import Queue
from typing import Protocol

import httpx

from app.core.config import get_settings


class LLM(Protocol):
    def chat(self, prompt: str) -> str: ...

    def chat_json(self, prompt: str) -> dict: ...


class DeepSeekLLM:
    """DeepSeek Chat Completions 客户端:超时 + 指数退避重试 + 流式。"""

    base_url = "https://api.deepseek.com/chat/completions"

    def __init__(
        self,
        api_key: str | None = None,
        model: str | None = None,
        timeout: int | None = None,
        max_retries: int | None = None,
    ):
        settings = get_settings()
        self.api_key = api_key if api_key is not None else settings.deepseek_api_key
        self.model = model if model is not None else settings.llm_model
        self.timeout = timeout if timeout is not None else settings.llm_timeout
        self.max_retries = max_retries if max_retries is not None else settings.llm_max_retries

    def _post(self, payload: dict) -> str:
        if not self.api_key:
            raise RuntimeError("DEEPSEEK_API_KEY 未配置")
        last_err: Exception | None = None
        for attempt in range(self.max_retries):
            try:
                resp = httpx.post(
                    self.base_url,
                    headers={"Authorization": f"Bearer {self.api_key}"},
                    json=payload,
                    timeout=self.timeout,
                )
                resp.raise_for_status()
                return resp.json()["choices"][0]["message"]["content"]
            except Exception as exc:  # noqa: BLE001
                last_err = exc
                time.sleep(2**attempt)  # 指数退避:0,2,4 秒
        raise RuntimeError(f"LLM 调用失败(已重试 {self.max_retries} 次): {last_err}")

    def chat(self, prompt: str) -> str:
        payload = {
            "model": self.model,
            "messages": [{"role": "user", "content": prompt}],
            "temperature": 0.3,
        }
        return self._post(payload).strip()

    def chat_json(self, prompt: str) -> dict:
        content = self.chat(f"{prompt}\n只输出 JSON,不要其他内容。")
        match = re.search(r"\{.*\}", content, re.DOTALL)
        if not match:
            raise ValueError("LLM 未返回 JSON")
        return json.loads(match.group(0))

    def stream_chat(self, prompt: str, on_chunk) -> str:
        """stream=true:逐 token 回调,同时返回完整文本。"""
        if not self.api_key:
            raise RuntimeError("DEEPSEEK_API_KEY 未配置")
        payload = {
            "model": self.model,
            "messages": [{"role": "user", "content": prompt}],
            "temperature": 0.3,
            "stream": True,
        }
        parts: list[str] = []
        with httpx.stream(
            "POST",
            self.base_url,
            headers={"Authorization": f"Bearer {self.api_key}"},
            json=payload,
            timeout=self.timeout,
        ) as resp:
            resp.raise_for_status()
            for line in resp.iter_lines():
                if not line or not line.startswith("data:"):
                    continue
                data = line[len("data:") :].strip()
                if data == "[DONE]":
                    break
                try:
                    chunk = json.loads(data)
                except json.JSONDecodeError:
                    continue
                choices = chunk.get("choices") or []
                if not choices:
                    continue
                delta = (choices[0].get("delta") or {}).get("content")
                if delta:
                    on_chunk(delta)
                    parts.append(delta)
        return "".join(parts)


class StreamingLLM:
    """流式包装器:chat() 逐 token 写入队列并返回完整文本;chat_json() 走非流式。

    让 LangGraph 节点保持同步调用 chat(),同时 token 实时流出。
    """

    def __init__(self, inner: DeepSeekLLM, queue: Queue):
        self.inner = inner
        self.queue = queue

    def chat(self, prompt: str) -> str:
        return self.inner.stream_chat(prompt, self.queue.put)

    def chat_json(self, prompt: str) -> dict:
        return self.inner.chat_json(prompt)


def get_llm() -> LLM | None:
    """有 Key 返回 DeepSeekLLM,无 Key 返回 None(上层走兜底降级)。"""
    settings = get_settings()
    if settings.deepseek_api_key:
        return DeepSeekLLM()
    return None