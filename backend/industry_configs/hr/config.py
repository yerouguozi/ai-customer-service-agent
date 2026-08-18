from app.services.industry.base import IndustryConfig, IntentSpec

config = IndustryConfig(
    key="hr",
    display_name="HR 员工助手",
    greeting="您好,我是 HR 智能助手,可以解答考勤、假期、报销、社保等员工问题。",
    fallback="抱歉,我暂时没太明白你的问题。你可以换个说法,或者回复'转人工'联系 HR 同事。",
    self_introduction="我是 HR 智能助手,可以解答考勤、假期、报销、社保、个税等问题。需要人工时,回复'转人工'即可。",
    escalation_keywords=["转人工", "找HR", "HR在吗", "人工客服", "投诉", "申诉", "紧急", "气死"],
    intents={
        "greet": IntentSpec(
            description="打招呼、寒暄、询问身份",
            examples=["你好", "在吗", "您好", "你是谁"],
        ),
        "rag_qa": IntentSpec(
            description="咨询制度、政策类问题",
            examples=["年假怎么算", "报销流程是什么", "个税专项附加扣除怎么填", "社保公积金比例"],
        ),
        "tool_query": IntentSpec(
            description="查询个人数据",
            examples=["我还有几天年假", "报销到哪一步了", "查一下我的假期余额"],
        ),
        "escalate": IntentSpec(
            description="明确要求人工或情绪激动",
            examples=["转人工", "我要找 HR", "投诉", "太慢了"],
        ),
        "fallback": IntentSpec(
            description="闲聊或其他无法归类",
            examples=["你会写诗吗", "今天天气"],
        ),
    },
)