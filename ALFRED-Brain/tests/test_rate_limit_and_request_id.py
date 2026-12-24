import json

from fastapi.testclient import TestClient

from alfred_brain import main
from alfred_brain.auth import ClientRateLimiter
from alfred_brain.config import Settings


def _settings(tmp_path, **overrides) -> tuple[Settings, dict[str, dict[str, str]]]:
    jarvis_key = "j" * 64
    ultron_key = "u" * 64
    values = {
        "api_keys_json": json.dumps({"jarvis": jarvis_key, "ultron": ultron_key}),
        "client_user_ids_json": json.dumps({"jarvis": "test-user", "ultron": "test-user"}),
        "database_path": str(tmp_path / "rate-limit.db"),
    }
    values.update(overrides)
    return Settings(**values), {
        "jarvis": {"Authorization": f"Bearer {jarvis_key}"},
        "ultron": {"Authorization": f"Bearer {ultron_key}"},
    }


def test_rate_limiter_enforces_limit_per_client_and_resets(tmp_path, monkeypatch) -> None:
    settings, headers = _settings(tmp_path, rate_limit_per_minute=2)
    monkeypatch.setattr(main, "get_settings", lambda: settings)

    with TestClient(main.app) as client:
        jarvis = headers["jarvis"]
        ultron = headers["ultron"]

        assert client.get("/v1/usage", headers=jarvis).status_code == 200
        assert client.get("/v1/usage", headers=jarvis).status_code == 200
        limited = client.get("/v1/usage", headers=jarvis)
        assert limited.status_code == 429
        assert limited.json()["detail"] == "Too many requests. Try again later."
        assert int(limited.headers["Retry-After"]) >= 1

        # A second client has its own allowance.
        assert client.get("/v1/usage", headers=ultron).status_code == 200

        # Unauthenticated callers still receive 401; the public health endpoint is not limited.
        assert client.get("/v1/usage").status_code == 401
        for _ in range(5):
            assert client.get("/health").status_code == 200


def test_rate_limiting_can_be_disabled(tmp_path, monkeypatch) -> None:
    settings, headers = _settings(tmp_path, rate_limit_per_minute=0)
    monkeypatch.setattr(main, "get_settings", lambda: settings)

    with TestClient(main.app) as client:
        for _ in range(5):
            assert client.get("/v1/usage", headers=headers["jarvis"]).status_code == 200


def test_rate_limiter_window_rolls_over() -> None:
    now = [100.0]
    limiter = ClientRateLimiter(2, window_seconds=60.0, clock=lambda: now[0])

    assert limiter.check("jarvis") == (True, 0)
    assert limiter.check("jarvis") == (True, 0)
    allowed, retry_after = limiter.check("jarvis")
    assert allowed is False
    assert retry_after == 60

    now[0] = 160.0
    assert limiter.check("jarvis") == (True, 0)
    assert limiter.check("other") == (True, 0)

    disabled = ClientRateLimiter(0)
    assert disabled.check("jarvis") == (True, 0)


def test_requests_carry_a_unique_request_id_header(tmp_path, monkeypatch) -> None:
    settings, _headers = _settings(tmp_path)
    monkeypatch.setattr(main, "get_settings", lambda: settings)

    with TestClient(main.app) as client:
        first = client.get("/health")
        second = client.get("/health")
        unauthorized = client.get("/v1/usage")

    first_id = first.headers.get("X-Request-ID")
    second_id = second.headers.get("X-Request-ID")
    assert first_id and len(first_id) == 32
    assert int(first_id, 16) >= 0
    assert first_id != second_id
    assert unauthorized.headers.get("X-Request-ID")
    assert unauthorized.status_code == 401
