"""Validated request and response contracts."""

from typing import Literal

from pydantic import BaseModel, ConfigDict, Field


class ChatRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    user_id: str = Field(min_length=1, max_length=128, pattern=r"^[A-Za-z0-9._:@/-]+$")
    conversation_id: str = Field(
        min_length=1,
        max_length=128,
        pattern=r"^[A-Za-z0-9._:@/-]+$",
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
