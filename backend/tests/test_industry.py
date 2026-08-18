from pathlib import Path

import pytest

from app.services.industry.registry import get_industry, get_registry, list_industries

REQUIRED_INTENTS = {"greet", "rag_qa", "tool_query", "escalate", "fallback"}


def test_registry_loads_both_industries():
    registry = get_registry()
    assert {"ecommerce", "hr"} <= set(registry)


def test_config_completeness():
    for cfg in list_industries():
        assert cfg.display_name
        assert cfg.greeting
        assert cfg.fallback
        assert cfg.escalation_keywords
        assert REQUIRED_INTENTS <= set(cfg.intents)
        for spec in cfg.intents.values():
            assert spec.description
            assert spec.examples


def test_knowledge_dirs_exist_with_docs():
    registry = get_registry()
    for key, min_docs in [("ecommerce", 170), ("hr", 20)]:
        cfg = registry[key]
        assert cfg.knowledge_dir
        docs = list(Path(cfg.knowledge_dir).glob("*.md"))
        assert len(docs) >= min_docs, f"{key} 知识库文档数不足"


def test_docs_have_title_header():
    registry = get_registry()
    for cfg in registry.values():
        for doc in Path(cfg.knowledge_dir).glob("*.md"):
            first_line = doc.read_text(encoding="utf-8").splitlines()[0]
            assert first_line.startswith("# "), f"{doc.name} 缺少标题"


def test_unknown_industry_raises():
    with pytest.raises(KeyError):
        get_industry("space_travel")


def test_industries_api(client):
    resp = client.get("/api/industries")
    assert resp.status_code == 200
    keys = {i["key"] for i in resp.json()}
    assert {"ecommerce", "hr"} <= keys