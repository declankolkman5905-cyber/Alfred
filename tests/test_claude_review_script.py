from scripts.claude_pr_review import redact_secrets


def test_redacts_provider_tokens_and_github_tokens() -> None:
    source = "\n".join(
        [
            "ANTHROPIC_API_KEY=sk-ant-abcdefghijklmnopqrstuv",
            "GEMINI_API_KEY=AIzaSyExampleKeyThatLooksLongEnough12345",
            "GITHUB_TOKEN=ghp_123456789012345678901234567890123456",
        ]
    )

    redacted = redact_secrets(source)

    assert "sk-ant-abcdefghijklmnopqrstuv" not in redacted
    assert "AIzaSyExampleKeyThatLooksLongEnough12345" not in redacted
    assert "ghp_123456789012345678901234567890123456" not in redacted
    assert redacted.count("[REDACTED]") >= 3


def test_redactor_preserves_empty_env_example_values() -> None:
    source = "ANTHROPIC_API_KEY=\nGEMINI_API_KEY=\n"

    assert redact_secrets(source) == source
