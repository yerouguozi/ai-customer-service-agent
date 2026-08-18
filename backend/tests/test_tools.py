from app.tools.registry import get_tool_registry


def test_ecommerce_tool_registry():
    reg = get_tool_registry("ecommerce")
    assert reg.list() == ["query_order"]
    spec = reg.get("query_order")
    assert spec is not None
    assert spec.description
    assert spec.args_schema


def test_hr_tool_registry():
    reg = get_tool_registry("hr")
    assert reg.list() == ["query_leave_balance", "query_reimbursement_status"]


def test_query_order_known():
    reg = get_tool_registry("ecommerce")
    result = reg.get("query_order").handler({"order_id": "20260817001"})
    assert result["status"] == "已发货"
    assert result["tracking_no"] == "SF1234567890"


def test_query_order_unknown():
    reg = get_tool_registry("ecommerce")
    result = reg.get("query_order").handler({"order_id": "999"})
    assert "error" in result


def test_query_leave_balance():
    reg = get_tool_registry("hr")
    result = reg.get("query_leave_balance").handler({"employee_id": "E1001"})
    assert result["annual_leave_remaining"] == 5
    missing = reg.get("query_leave_balance").handler({"employee_id": "X1"})
    assert "error" in missing


def test_query_reimbursement_status():
    reg = get_tool_registry("hr")
    result = reg.get("query_reimbursement_status").handler(
        {"reimbursement_id": "R20260801002"}
    )
    assert result["status"] == "已打款"