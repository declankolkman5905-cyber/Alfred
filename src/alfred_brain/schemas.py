"""Validated request and response contracts."""

from typing import Literal

from pydantic import BaseModel, ConfigDict, Field


USER_ID_PATTERN = r"^[A-Za-z0-9._:@/-]+$"


class ChatRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    user_id: str = Field(min_length=1, max_length=128, pattern=USER_ID_PATTERN)
    conversation_id: str = Field(
        min_length=1,
        max_length=128,
        pattern=USER_ID_PATTERN,
    )
    message: str = Field(min_length=1, max_length=20_000)
    memory_scope: Literal["app", "shared"] = "app"
    provider: Literal["gemini", "claude"] | None = None


class ChatResponse(BaseModel):
    conversation_id: str
    client_app: str
    provider: str
    model: str
    reply: str


class MemoryCreateRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    user_id: str = Field(min_length=1, max_length=128, pattern=USER_ID_PATTERN)
    content: str = Field(min_length=1, max_length=2_000)
    memory_scope: Literal["app", "shared"] = "app"


class MemoryResponse(BaseModel):
    id: str
    content: str
    memory_scope: Literal["app", "shared"]
    created_at: str
