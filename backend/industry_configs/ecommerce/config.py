from app.services.industry.base import IndustryConfig, IntentSpec

config = IndustryConfig(
    key="ecommerce",
    display_name="电商客服",
    greeting="您好,我是电商智能客服,可以帮您查询订单物流、解答售后退换问题。",
    fallback="抱歉,这个问题我暂时无法准确回答。我已经为您记录,稍后转人工客服跟进。",
    escalation_keywords=["转人工", "人工", "投诉", "举报", "差评", "骗子", "垃圾", "气死", "无语"],
    intents={
        "greet": IntentSpec(
            description="打招呼、寒暄、开场白",
            examples=["你好", "在吗", "hi", "您好"],
        ),
        "rag_qa": IntentSpec(
            description="咨询知识、政策、规则类问题",
            examples=["退货政策是什么", "怎么开发票", "保修多久", "可以改地址吗"],
        ),
        "tool_query": IntentSpec(
            description="查询订单、物流等实时数据",
            examples=["我的订单到哪了", "查一下快递", "订单 20260817001 什么状态", "帮我看看物流"],
        ),
        "escalate": IntentSpec(
            description="明确要求人工或情绪激动",
            examples=["转人工", "我要投诉", "客服呢", "你们太差了"],
        ),
        "fallback": IntentSpec(
            description="闲聊或其他无法归类",
            examples=["你会写诗吗", "今天天气怎么样", "讲个笑话"],
        ),
    },
)