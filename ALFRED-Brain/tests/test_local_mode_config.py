from alfred_brain.config import Settings


def test_local_only_runtime_needs_no_cloud_provider_keys():
    settings = Settings(
        api_keys_json='{"alfred":"a' + ("a" * 63) + '"}',
        client_user_ids_json='{"alfred":"owner"}',
        default_provider="auto",
    )
    settings.validate_runtime()
    assert settings.gemini_api_key is None
    assert settings.anthropic_api_key is None
    assert settings.claude_collaboration_enabled is False
    assert settings.ollama_model == "qwen3:0.6b"
    assert settings.llama_cpp_model_path == "./models/Qwen3-0.6B-Q4_K_M.gguf"


def test_local_can_be_pinned_as_default_without_cloud_credentials():
    settings = Settings(
        api_keys_json='{"alfred":"a' + ("a" * 63) + '"}',
        client_user_ids_json='{"alfred":"owner"}',
        default_provider="local",
    )
    settings.validate_runtime()


def test_cloud_defaults_remain_opt_in_for_automatic_collaboration():
    settings = Settings(
        api_keys_json='{"alfred":"a' + ("a" * 63) + '"}',
        client_user_ids_json='{"alfred":"owner"}',
    )
    assert settings.default_provider == "auto"
    assert settings.claude_collaboration_enabled is False


def test_enabling_collaboration_requires_anthropic_provider_opt_in():
    settings = Settings(
        api_keys_json='{"alfred":"a' + ("a" * 63) + '"}',
        client_user_ids_json='{"alfred":"owner"}',
        claude_collaboration_enabled=True,
    )
    try:
        settings.validate_runtime()
    except ValueError as exc:
        assert "ANTHROPIC_ENABLED" in str(exc)
    else:
        raise AssertionError("Claude collaboration must require explicit Anthropic enablement.")



def test_cloud_keys_alone_do_not_enable_paid_providers():
    settings = Settings(
        api_keys_json='{"alfred":"a' + ("a" * 63) + '"}',
        client_user_ids_json='{"alfred":"owner"}',
        gemini_api_key="g" * 64,
        anthropic_api_key="c" * 64,
    )
    settings.validate_runtime()
    assert settings.gemini_enabled is False
    assert settings.anthropic_enabled is False


def test_enabled_gemini_requires_positive_monthly_limit():
    settings = Settings(
        api_keys_json='{"alfred":"a' + ("a" * 63) + '"}',
        client_user_ids_json='{"alfred":"owner"}',
        gemini_api_key="g" * 64,
        gemini_enabled=True,
        gemini_monthly_request_limit=0,
    )
    try:
        settings.validate_runtime()
    except ValueError as exc:
        assert "GEMINI_MONTHLY_REQUEST_LIMIT" in str(exc)
    else:
        raise AssertionError("A zero cloud request cap must prevent enabling Gemini.")


def test_enabled_anthropic_requires_positive_monthly_limit():
    settings = Settings(
        api_keys_json='{"alfred":"a' + ("a" * 63) + '"}',
        client_user_ids_json='{"alfred":"owner"}',
        anthropic_api_key="c" * 64,
        anthropic_enabled=True,
        anthropic_monthly_request_limit=0,
    )
    try:
        settings.validate_runtime()
    except ValueError as exc:
        assert "ANTHROPIC_MONTHLY_REQUEST_LIMIT" in str(exc)
    else:
        raise AssertionError("A zero cloud request cap must prevent enabling Anthropic.")


def test_local_llama_backend_can_be_selected_without_cloud_keys():
    settings = Settings(
        api_keys_json='{"alfred":"' + ("a" * 64) + '"}',
        client_user_ids_json='{"alfred":"owner"}',
        local_provider_backend="llama_cpp",
        llama_cpp_model_path="./models/local.gguf",
        llama_cpp_n_threads=2,
    )
    settings.validate_runtime()
    assert settings.local_provider_backend == "llama_cpp"
    assert settings.llama_cpp_model_path == "./models/local.gguf"
    assert settings.gemini_enabled is False
    assert settings.anthropic_enabled is False


def test_ollama_backend_rejects_remote_endpoint_by_default():
    settings = Settings(
        api_keys_json='{"alfred":"' + ("a" * 64) + '"}',
        client_user_ids_json='{"alfred":"owner"}',
        ollama_base_url="https://example.com:11434",
    )
    try:
        settings.validate_runtime()
    except ValueError as exc:
        assert "localhost" in str(exc)
    else:
        raise AssertionError("Remote inference endpoints must be rejected by default.")


def test_ollama_backend_accepts_local_loopback_endpoint():
    settings = Settings(
        api_keys_json='{"alfred":"' + ("a" * 64) + '"}',
        client_user_ids_json='{"alfred":"owner"}',
        ollama_base_url="http://127.0.0.1:11434",
    )
    settings.validate_runtime()



def test_agent_tool_calls_default_to_two_and_are_bounded():
    settings = Settings(
        api_keys_json='{"alfred":"' + ("a" * 64) + '"}',
        client_user_ids_json='{"alfred":"owner"}',
    )
    assert settings.agent_max_tool_calls == 2


def test_agent_tool_call_limit_is_capped():
    import pytest
    from pydantic import ValidationError

    with pytest.raises(ValidationError):
        Settings(
            api_keys_json='{"alfred":"' + ("a" * 64) + '"}',
            client_user_ids_json='{"alfred":"owner"}',
            agent_max_tool_calls=4,
        )
