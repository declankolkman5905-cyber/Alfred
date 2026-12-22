from alfred_brain.config import Settings


def test_local_only_runtime_needs_no_cloud_provider_keys():
    settings = Settings(
        api_keys_json='{"alfred":"a' + ("a" * 63) + '"}',
        default_provider="auto",
    )
    settings.validate_runtime()
    assert settings.gemini_api_key is None
    assert settings.anthropic_api_key is None
    assert settings.claude_collaboration_enabled is False


def test_local_can_be_pinned_as_default_without_cloud_credentials():
    settings = Settings(
        api_keys_json='{"alfred":"a' + ("a" * 63) + '"}',
        default_provider="local",
    )
    settings.validate_runtime()


def test_cloud_defaults_remain_opt_in_for_automatic_collaboration():
    settings = Settings(
        api_keys_json='{"alfred":"a' + ("a" * 63) + '"}',
    )
    assert settings.default_provider == "auto"
    assert settings.claude_collaboration_enabled is False


def test_enabling_collaboration_requires_anthropic_key():
    settings = Settings(
        api_keys_json='{"alfred":"a' + ("a" * 63) + '"}',
        claude_collaboration_enabled=True,
    )
    try:
        settings.validate_runtime()
    except ValueError as exc:
        assert "ANTHROPIC_API_KEY" in str(exc)
    else:
        raise AssertionError("Claude collaboration must require an Anthropic API key.")
