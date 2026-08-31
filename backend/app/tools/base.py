from dataclasses import dataclass
from typing import Callable


@dataclass
class ToolSpec:
    """一个工具的声明:名称 / 描述 / 参数说明 / 执行函数。"""

    name: str
    description: str
    args_schema: dict
    handler: Callable[[dict], dict]
    requires_confirmation: bool = False


class ToolRegistry:
    """按名称注册与获取工具。"""

    def __init__(self) -> None:
        self._tools: dict[str, ToolSpec] = {}

    def register(self, spec: ToolSpec) -> None:
        self._tools[spec.name] = spec

    def get(self, name: str) -> ToolSpec | None:
        return self._tools.get(name)

    def list(self) -> list[str]:
        return sorted(self._tools)