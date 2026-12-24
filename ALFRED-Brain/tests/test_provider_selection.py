import pytest
from pydantic import ValidationError

from alfred_brain.config import Settings
from alfred_brain.schemas import ChatRequest


def test_auto_is_the_default_provider() -> None:
    settings = Settings()
    assert settings.default_provider == "auto"


def test_openai_model_default_matches_the_apple_client() -> None:
    settings = Settings()
    assert settings.openai_model == "gpt-5.4-mini"
    assert settings.openai_enabled is False
    assert settings.openai_monthly_request_limit == 0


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


def test_openai_and_chatgpt_alias_are_accepted() -> None:
    openai = ChatRequest(
        user_id="user-1",
        conversation_id="conversation-1",
        message="Hello",
        provider="openai",
    )
    chatgpt = ChatRequest(
        user_id="user-1",
        conversation_id="conversation-1",
        message="Hello",
        provider="chatgpt",
    )
    assert openai.provider == "openai"
    assert chatgpt.provider == "openai"


def test_unknown_provider_is_rejected() -> None:
    with pytest.raises(ValidationError):
        ChatRequest(
            user_id="user-1",
            conversation_id="conversation-1",
            message="Hello",
            provider="mistral",
        )


def test_empty_provider_keys_are_treated_as_unconfigured() -> None:
    settings = Settings(gemini_api_key="", anthropic_api_key="", openai_api_key="")
    assert settings.gemini_api_key is None
    assert settings.anthropic_api_key is None
    assert settings.openai_api_key is None


def test_runtime_configuration_requires_at_least_one_client_key() -> None:
    settings = Settings(gemini_api_key="g" * 64, api_keys_json="{}")
    with pytest.raises(ValueError, match="at least one client key"):
        settings.validate_runtime()


def test_runtime_configuration_requires_the_default_provider_key() -> None:
    settings = Settings(
        api_keys_json='{"jarvis":"' + ("j" * 64) + '"}',
        client_user_ids_json='{"jarvis":"test-user"}',
        default_provider="gemini",
        gemini_enabled=True,
        gemini_monthly_request_limit=10,
    )
    with pytest.raises(ValueError, match="GEMINI_API_KEY"):
        settings.validate_runtime()


def test_runtime_configuration_accepts_configured_claude_default() -> None:
    settings = Settings(
        api_keys_json='{"jarvis":"' + ("j" * 64) + '"}',
        client_user_ids_json='{"jarvis":"test-user"}',
        anthropic_api_key="a" * 64,
        anthropic_enabled=True,
        anthropic_monthly_request_limit=10,
        default_provider="claude",
    )
    settings.validate_runtime()


def test_openai_enablement_requires_key_limit_and_enabled_flag() -> None:
    client_keys = '{"jarvis":"' + ("j" * 64) + '"}'
    client_users = '{"jarvis":"test-user"}'
    with pytest.raises(ValueError, match="OPENAI_API_KEY"):
        Settings(
            api_keys_json=client_keys,
            client_user_ids_json=client_users,
            openai_enabled=True,
            openai_monthly_request_limit=10,
        ).validate_runtime()
    with pytest.raises(ValueError, match="OPENAI_MONTHLY_REQUEST_LIMIT"):
        Settings(
            api_keys_json=client_keys,
            client_user_ids_json=client_users,
            openai_api_key="o" * 64,
            openai_enabled=True,
        ).validate_runtime()
    with pytest.raises(ValueError, match="OPENAI_ENABLED"):
        Settings(
            api_keys_json=client_keys,
            client_user_ids_json=client_users,
            openai_api_key="o" * 64,
            default_provider="openai",
        ).validate_runtime()


def test_openai_base_url_must_be_https_or_loopback() -> None:
    client_keys = '{"jarvis":"' + ("j" * 64) + '"}'
    client_users = '{"jarvis":"test-user"}'
    with pytest.raises(ValueError, match="OPENAI_BASE_URL"):
        Settings(
            api_keys_json=client_keys,
            client_user_ids_json=client_users,
            openai_base_url="http://example.com/v1",
        ).validate_runtime()
    with pytest.raises(ValueError, match="OPENAI_BASE_URL"):
        Settings(
            api_keys_json=client_keys,
            client_user_ids_json=client_users,
            openai_base_url="https://user:pass@example.com/v1",
        ).validate_runtime()
    Settings(
        api_keys_json=client_keys,
        client_user_ids_json=client_users,
        openai_base_url="http://127.0.0.1:8080/v1",
    ).validate_runtime()
    Settings(
        api_keys_json=client_keys,
        client_user_ids_json=client_users,
        openai_base_url="https://api.openai.com/v1",
    ).validate_runtime()
