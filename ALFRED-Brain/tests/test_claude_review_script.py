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


def test_redacts_short_passwords_bearer_tokens_and_newer_github_tokens() -> None:
    github_token = "github_pat_" + ("a" * 32)
    aws_key = "AKIA" + ("A" * 16)
    slack_token = "xoxb-" + ("b" * 32)
    bearer_token = "synthetic-bearer-" + ("c" * 28)
    source = "\n".join(
        [
            "APP_PASSWORD=" + "pw123",
            "Authorization: Bearer " + bearer_token,
            "GITHUB_TOKEN=" + github_token,
            "AWS_ACCESS_KEY_ID=" + aws_key,
            "SLACK_TOKEN=" + slack_token,
        ]
    )

    redacted = redact_secrets(source)

    for secret in [ "pw123", bearer_token, github_token, aws_key, slack_token ]:
        assert secret not in redacted


def test_redacts_private_key_bodies_and_email_addresses() -> None:
    private_key_start = "-----BEGIN " + "RSA PRIVATE KEY-----"
    private_key_end = "-----END " + "RSA PRIVATE KEY-----"
    email = "tester" + "@example.test"
    source = "\n".join(
        [
            private_key_start,
            "synthetic-private-key-material-not-real",
            private_key_end,
            "Contact: " + email,
        ]
    )

    redacted = redact_secrets(source)

    assert "synthetic-private-key-material-not-real" not in redacted
    assert email not in redacted
    assert private_key_start in redacted
    assert private_key_end in redacted
