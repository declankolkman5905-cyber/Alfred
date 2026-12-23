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



def test_rejects_unknown_client_names() -> None:
    settings = Settings(api_keys_json=json.dumps({"unknown-app": "x" * 64}))
    try:
        _ = settings.client_api_keys
    except ValueError as exc:
        assert "alfred, jarvis, ultron" in str(exc)
    else:
        raise AssertionError("Unknown client names must be rejected.")


def test_resolve_client_id_rejects_non_ascii_tokens() -> None:
    settings = Settings(api_keys_json=json.dumps({"jarvis": "a" * 64}))
    assert resolve_client_id("é" * 64, settings.client_api_keys) is None



def test_client_api_keys_are_masked_in_settings_repr() -> None:
    secret = "z" * 64
    settings = Settings(api_keys_json=json.dumps({"jarvis": secret}))
    assert secret not in repr(settings)
    assert "**********" in repr(settings)
