import pytest
from pydantic import ValidationError

from alfred_brain.config import Settings
from alfred_brain.schemas import ChatRequest


def test_gemini_is_default_provider() -> None:
    settings = Settings()
    assert settings.default_provider == "gemini"


def test_claude_defaults_to_current_reasoning_specialist() -> None:
    settings = Settings()
    assert settings.anthropic_model == "claude-sonnet-5-6"


def test_anthropic_model_can_be_overridden() -> None:
    settings = Settings(anthropic_model="claude-opus-5-6")
    assert settings.anthropic_model == "claude-opus-5-6"


def test_provider_can_be_selected_per_request() -> None:
    payload = ChatRequest(
        user_id="user-1",
        conversation_id="conversation-1",
        message="Please review this design carefully.",
        provider="claude",
    )
    assert payload.provider == "claude"


def test_unknown_provider_is_rejected() -> None:
    with pytest.raises(ValidationError):
        ChatRequest(
            user_id="user-1",
            conversation_id="conversation-1",
            message="Hello",
            provider="openai",
        )


def test_empty_provider_keys_are_treated_as_unconfigured() -> None:
    settings = Settings(gemini_api_key="", anthropic_api_key="")
    assert settings.gemini_api_key is None
    assert settings.anthropic_api_key is None
