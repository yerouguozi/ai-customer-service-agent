from functools import lru_cache

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    app_name: str = "ai-customer-service"
    database_url: str = "postgresql+psycopg://agent:agent@localhost:5432/agent_db"
    jwt_secret: str = "dev-secret-change-me"
    jwt_algorithm: str = "HS256"
    jwt_expire_minutes: int = 60 * 24
    retriever: str = "memory"
    siliconflow_api_key: str = ""
    siliconflow_base_url: str = "https://api.siliconflow.cn/v1"
    siliconflow_embedding_model: str = "BAAI/bge-m3"
    siliconflow_rerank_model: str = "BAAI/bge-reranker-v2-m3"
    deepseek_api_key: str = ""
    llm_model: str = "deepseek-chat"
    llm_timeout: int = 60
    llm_max_retries: int = 3
    # 客服文档(客服- 前缀)检索加权,设 1.0 关闭
    rag_customer_doc_boost: float = 1.15
    # 会话记忆缓存(空 → 内存缓存)
    redis_url: str = ""
    history_cache_ttl: int = 300
    # 消息限流(滑动窗口)
    rate_limit_max: int = 10
    rate_limit_window_seconds: int = 60
    # 工单超时升级
    stale_ticket_hours: int = 24
    # 是否启动后台定时任务(APScheduler)
    scheduler_enabled: bool = False

    model_config = SettingsConfigDict(env_file=".env", extra="ignore")


@lru_cache
def get_settings() -> Settings:
    return Settings()