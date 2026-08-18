from pydantic import BaseModel, Field


class RatingRequest(BaseModel):
    rating: int = Field(ge=-1, le=1)
    resolved: bool | None = None


class RunEvalRequest(BaseModel):
    industry: str = Field(min_length=1, max_length=32)