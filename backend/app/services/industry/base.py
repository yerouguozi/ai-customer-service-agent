from dataclasses import dataclass, field


@dataclass
class IntentSpec:
    """意图定义:描述 + few-shot 示例(Task 6 路由用)。"""

    description: str
    examples: list[str]


@dataclass
class IndustryConfig:
    """一个行业的全部可插拔配置。"""

    key: str
    display_name: str
    greeting: str
    fallback: str
    self_introduction: str = ""
    escalation_keywords: list[str] = field(default_factory=list)
    intents: dict[str, IntentSpec] = field(default_factory=dict)
    knowledge_dir: str | None = None  # 注册表自动填入