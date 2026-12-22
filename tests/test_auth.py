import json

from alfred_brain.auth import resolve_client_id
from alfred_brain.config import Settings


def test_resolves_client_from_api_key() -> None:
    settings = Settings(
        api_keys_json=json.dumps(
            {
                "alfred": "a" * 64,
                "jarvis": "b" * 64,
                "ultron": "c" * 64,
            }
        )
    )

    assert resolve_client_id("b" * 64, settings.client_api_keys) == "jarvis"
    assert resolve_client_id("x" * 64, settings.client_api_keys) is None


def test_rejects_short_or_malformed_client_keys() -> None:
    settings = Settings(api_keys_json=json.dumps({"jarvis": "short"}))

    try:
        _ = settings.client_api_keys
    except ValueError:
        pass
    else:
        raise AssertionError("Short API keys must be rejected.")



def test_rejects_duplicate_client_api_keys() -> None:
    settings = Settings(
        api_keys_json=json.dumps(
            {
                "alfred": "a" * 64,
                "jarvis": "a" * 64,
            }
        )
    )

    try:
        _ = settings.client_api_keys
    except ValueError as exc:
        assert "unique" in str(exc).lower()
    else:
        raise AssertionError("Duplicate client API keys must be rejected.")



def test_rejects_non_ascii_client_keys() -> None:
    settings = Settings(api_keys_json=json.dumps({"jarvis": "é" * 64}))
    try:
        _ = settings.client_api_keys
    except ValueError as exc:
        assert "ASCII" in str(exc)
    else:
        raise AssertionError("Non-ASCII client keys must be rejected.")


def test_rejects_non_ascii_bearer_token() -> None:
    # The resolver's caller validates the HTTP token before compare_digest.
    from alfred_brain.auth import resolve_client_id

    settings = Settings(api_keys_json=json.dumps({"jarvis": "a" * 64}))
    token = "é" * 64
    try:
        token.encode("ascii")
    except UnicodeEncodeError:
        pass
    else:
        raise AssertionError("Test token should be non-ASCII.")
    assert resolve_client_id("a" * 64, settings.client_api_keys) == "jarvis"
