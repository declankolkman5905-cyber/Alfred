"""Validated request and response contracts."""
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator


USER_ID_PATTERN = r"^[A-Za-z0-9._:@/-]+$"
ProviderChoice = Literal[
    "auto",
    "local",
    "gemini",
    "claude",
    "openai",
    "chatgpt",
    "collaborative",
]


class PersonaPreferences(BaseModel):
    """User-selected style controls; they never change permissions or safety policy."""

    model_config = ConfigDict(extra="forbid")

    sarcasm: int = Field(default=3, ge=0, le=5)
    chaos: int = Field(default=2, ge=0, le=5)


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
    provider: ProviderChoice | None = None
    persona: PersonaPreferences = Field(default_factory=PersonaPreferences)

    @field_validator("provider", mode="before")
    @classmethod
    def normalize_provider_alias(cls, value: object) -> object:
        """Accept chatgpt as a friendly alias for the OpenAI provider."""
        if isinstance(value, str) and value.strip().lower() == "chatgpt":
            return "openai"
        return value


class ChatResponse(BaseModel):
    conversation_id: str
    client_app: str
    provider: str
    model: str
    reply: str
    route_reason: str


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


class ConversationSummary(BaseModel):
    conversation_id: str
    turn_count: int
    last_message_at: str


class ConversationMessage(BaseModel):
    id: int
    role: Literal["user", "assistant"]
    content: str
    created_at: str
