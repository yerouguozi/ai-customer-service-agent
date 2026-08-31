from app.tools.registry import get_tool_registry


def test_ecommerce_tool_registry():
    reg = get_tool_registry("ecommerce")
    assert reg.list() == ["apply_refund", "query_order"]
    spec = reg.get("query_order")
    assert spec is not None
    assert spec.description
    assert spec.args_schema


def test_apply_refund_spec_requires_confirmation():
    spec = get_tool_registry("ecommerce").get("apply_refund")
    assert spec is not None
    assert spec.requires_confirmation is True


def test_unknown_industry_has_no_tools():
    # HR 已移除,注册表为空
    assert get_tool_registry("hr").list() == []


def test_query_order_known():
    reg = get_tool_registry("ecommerce")
    result = reg.get("query_order").handler({"order_id": "20260817001"})
    assert result["status"] == "已发货"
    assert result["tracking_no"] == "SF1234567890"


def test_query_order_unknown():
    reg = get_tool_registry("ecommerce")
    result = reg.get("query_order").handler({"order_id": "999"})
    assert "error" in result


def test_apply_refund_sets_status():
    reg = get_tool_registry("ecommerce")
    result = reg.get("apply_refund").handler(
        {"order_id": "20260817001", "reason": "不想要了"}
    )
    assert result["refund_status"] == "已申请"