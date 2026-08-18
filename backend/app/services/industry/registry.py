import importlib.util
from functools import lru_cache
from pathlib import Path

from app.services.industry.base import IndustryConfig

# backend/industry_configs 目录
# registry.py -> industry -> services -> app -> backend
_INDUSTRY_ROOT = Path(__file__).resolve().parents[3] / "industry_configs"


def _load_industry_config(dir_path: Path) -> IndustryConfig:
    module_name = f"industry_config_{dir_path.name}"
    spec = importlib.util.spec_from_file_location(module_name, dir_path / "config.py")
    if spec is None or spec.loader is None:
        raise ImportError(f"无法加载行业配置: {dir_path}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    cfg = module.config
    if not isinstance(cfg, IndustryConfig):
        raise TypeError(f"{dir_path}/config.py 必须导出 IndustryConfig 实例(config)")
    cfg.knowledge_dir = str(dir_path / "knowledge")
    return cfg


@lru_cache
def get_registry() -> dict[str, IndustryConfig]:
    """扫描 industry_configs/ 下所有含 config.py 的目录,进程级缓存。"""
    registry: dict[str, IndustryConfig] = {}
    if not _INDUSTRY_ROOT.is_dir():
        return registry
    for dir_path in sorted(_INDUSTRY_ROOT.iterdir()):
        if dir_path.is_dir() and (dir_path / "config.py").is_file():
            cfg = _load_industry_config(dir_path)
            registry[cfg.key] = cfg
    return registry


def get_industry(key: str) -> IndustryConfig:
    registry = get_registry()
    if key not in registry:
        raise KeyError(f"未知行业: {key}")
    return registry[key]


def list_industries() -> list[IndustryConfig]:
    return sorted(get_registry().values(), key=lambda c: c.key)