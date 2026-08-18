"""HR 行业工具(只读查询)+ 演示种子数据。"""

from app.tools.base import ToolSpec

LEAVE_BALANCES = {
    "E1001": {
        "annual_leave_remaining": 5,
        "sick_leave_remaining": 3,
        "overtime_hours": 8,
    },
    "E1002": {
        "annual_leave_remaining": 0,
        "sick_leave_remaining": 2,
        "overtime_hours": 0,
    },
}

REIMBURSEMENTS = {
    "R20260801001": {"amount": 1280, "type": "差旅费", "status": "审核中"},
    "R20260801002": {"amount": 360, "type": "办公用品", "status": "已打款"},
}


def query_leave_balance(args: dict) -> dict:
    employee_id = str(args.get("employee_id", "")).strip()
    balance = LEAVE_BALANCES.get(employee_id)
    if not balance:
        return {"error": f"未找到员工 {employee_id},请核对工号。"}
    return {"employee_id": employee_id, **balance}


def query_reimbursement_status(args: dict) -> dict:
    reimbursement_id = str(args.get("reimbursement_id", "")).strip()
    item = REIMBURSEMENTS.get(reimbursement_id)
    if not item:
        return {"error": f"未找到报销单 {reimbursement_id},请核对单号。"}
    return {"reimbursement_id": reimbursement_id, **item}


TOOLS = [
    ToolSpec(
        name="query_leave_balance",
        description="按工号查询年假、病假余额与加班小时数",
        args_schema={
            "employee_id": {
                "type": "string",
                "required": True,
                "description": "员工工号,如 E1001",
            }
        },
        handler=query_leave_balance,
    ),
    ToolSpec(
        name="query_reimbursement_status",
        description="按报销单号查询报销进度",
        args_schema={
            "reimbursement_id": {
                "type": "string",
                "required": True,
                "description": "报销单号,如 R20260801001",
            }
        },
        handler=query_reimbursement_status,
    ),
]