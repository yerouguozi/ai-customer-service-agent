import importlib.util
from functools import lru_cache
from pathlib import Path

from app.tools.base import ToolRegistry

# backend/industry_configs 目录
# registry.py -> tools -> app -> backend
_INDUSTRY_ROOT = Path(__file__).resolve().parents[2] / "industry_configs"


@lru_cache
def get_tool_registry(industry_key: str) -> ToolRegistry:
    """加载指定行业目录下的 tools.py 并注册全部工具(进程级缓存)。"""
    registry = ToolRegistry()
    tools_file = _INDUSTRY_ROOT / industry_key / "tools.py"
    if not tools_file.is_file():
        return registry
    spec = importlib.util.spec_from_file_location(
        f"industry_tools_{industry_key}", tools_file
    )
    if spec is None or spec.loader is None:
        raise ImportError(f"无法加载工具模块: {tools_file}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    for tool in module.TOOLS:
        registry.register(tool)
    return registry