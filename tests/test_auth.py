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
