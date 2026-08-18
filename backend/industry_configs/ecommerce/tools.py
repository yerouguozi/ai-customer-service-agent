"""电商行业工具(只读查询)+ 演示种子数据。"""

from app.tools.base import ToolSpec

ORDERS = {
    "20260817001": {
        "status": "已发货",
        "carrier": "顺丰速运",
        "tracking_no": "SF1234567890",
        "estimated_delivery": "预计明天送达",
    },
    "20260817002": {
        "status": "已签收",
        "carrier": "中通快递",
        "tracking_no": "ZT9876543210",
        "estimated_delivery": "已签收",
    },
    "20260817003": {
        "status": "待发货",
        "carrier": "",
        "tracking_no": "",
        "estimated_delivery": "预计 48 小时内发货",
    },
}


def query_order(args: dict) -> dict:
    order_id = str(args.get("order_id", "")).strip()
    order = ORDERS.get(order_id)
    if not order:
        return {"error": f"未找到订单 {order_id},请核对订单号。"}
    return {"order_id": order_id, **order}


TOOLS = [
    ToolSpec(
        name="query_order",
        description="按订单号查询订单状态与物流信息",
        args_schema={
            "order_id": {
                "type": "string",
                "required": True,
                "description": "订单号,如 20260817001",
            }
        },
        handler=query_order,
    ),
]