from pathlib import Path

import pytest

from app.services.industry.registry import get_industry, get_registry, list_industries

REQUIRED_INTENTS = {"greet", "rag_qa", "tool_query", "escalate", "fallback"}


def test_registry_loads_ecommerce():
    assert set(get_registry()) == {"ecommerce"}


def test_config_completeness():
    for cfg in list_industries():
        assert cfg.display_name
        assert cfg.greeting
        assert cfg.fallback
        assert cfg.self_introduction
        assert cfg.escalation_keywords
        assert REQUIRED_INTENTS <= set(cfg.intents)
        for spec in cfg.intents.values():
            assert spec.description
            assert spec.examples


def test_knowledge_dir_exist_with_docs():
    cfg = get_registry()["ecommerce"]
    assert cfg.knowledge_dir
    docs = list(Path(cfg.knowledge_dir).glob("*.md"))
    assert len(docs) >= 180


def test_customer_service_docs_count():
    cfg = get_registry()["ecommerce"]
    customer_docs = list(Path(cfg.knowledge_dir).glob("客服-*.md"))
    assert len(customer_docs) >= 26


def test_docs_have_title_header():
    cfg = get_registry()["ecommerce"]
    for doc in Path(cfg.knowledge_dir).glob("*.md"):
        first_line = doc.read_text(encoding="utf-8").splitlines()[0]
        assert first_line.startswith("# "), f"{doc.name} 缺少标题"


def test_unknown_industry_raises():
    with pytest.raises(KeyError):
        get_industry("hr")


def test_industries_api(client):
    resp = client.get("/api/industries")
    assert resp.status_code == 200
    keys = {i["key"] for i in resp.json()}
    assert keys == {"ecommerce"}