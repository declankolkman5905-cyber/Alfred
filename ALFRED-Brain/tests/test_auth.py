import json

import pytest
from fastapi import HTTPException

from alfred_brain.auth import resolve_client_id, resolve_owner_user_id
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


def test_client_user_ids_require_object_json() -> None:
    settings = Settings(client_user_ids_json="[]")
    with pytest.raises(ValueError, match="JSON object"):
        _ = settings.client_user_ids


def test_client_user_ids_reject_unknown_client_and_bad_values() -> None:
    bad_values = {
        '{"unknown-app":"owner"}': "alfred, jarvis, ultron",
        '{"jarvis":""}': "1 to 128",
        '{"jarvis":"has space"}': "1 to 128",
        '{"jarvis":"user+tag"}': "1 to 128",
        '{"jarvis":"' + "x" * 129 + '"}': "1 to 128",
        '{"jarvis":"user@example.com"}': "email addresses",
        '{"jarvis":123}': "string user ID",
    }
    for raw, expected in bad_values.items():
        settings = Settings(client_user_ids_json=raw)
        with pytest.raises(ValueError, match=expected):
            _ = settings.client_user_ids


def test_client_user_ids_are_masked_in_settings_repr() -> None:
    settings = Settings(client_user_ids_json='{"jarvis":"secret-owner-value"}')
    assert "secret-owner-value" not in repr(settings)


def test_resolve_owner_user_id_returns_bound_id_and_rejects_others() -> None:
    bindings = {"jarvis": "owner-one"}

    assert (
        resolve_owner_user_id(
            client_app="jarvis", supplied_user_id="owner-one", client_user_ids=bindings
        )
        == "owner-one"
    )

    with pytest.raises(HTTPException) as denied:
        resolve_owner_user_id(
            client_app="jarvis", supplied_user_id="owner-two", client_user_ids=bindings
        )
    assert denied.value.status_code == 403

    with pytest.raises(HTTPException) as unbound:
        resolve_owner_user_id(
            client_app="ultron", supplied_user_id="owner-one", client_user_ids=bindings
        )
    assert unbound.value.status_code == 503
