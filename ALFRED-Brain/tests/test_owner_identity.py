import json

import pytest
from fastapi.testclient import TestClient

from alfred_brain import main
from alfred_brain.config import Settings


class FakeProvider:
    def __init__(self, name: str) -> None:
        self.model = f"test-{name}-model"
        self.name = name
        self.calls = 0

    async def generate_reply(
        self,
        *,
        system_instruction: str,
        history: list[dict[str, str]],
        user_message: str,
        max_output_tokens: int,
    ) -> str:
        self.calls += 1
        return f"{self.name} reply"


def _settings(tmp_path, **overrides) -> tuple[Settings, dict[str, dict[str, str]]]:
    alfred_key = "a" * 64
    jarvis_key = "j" * 64
    ultron_key = "u" * 64
    values = {
        "api_keys_json": json.dumps(
            {"alfred": alfred_key, "jarvis": jarvis_key, "ultron": ultron_key}
        ),
        "client_user_ids_json": json.dumps(
            {"alfred": "owner-one", "jarvis": "owner-one", "ultron": "owner-two"}
        ),
        "gemini_api_key": "g" * 64,
        "gemini_enabled": True,
        "gemini_monthly_request_limit": 1,
        "database_path": str(tmp_path / "owner-identity.db"),
    }
    values.update(overrides)
    return Settings(**values), {
        "alfred": {"Authorization": f"Bearer {alfred_key}"},
        "jarvis": {"Authorization": f"Bearer {jarvis_key}"},
        "ultron": {"Authorization": f"Bearer {ultron_key}"},
    }


def test_startup_rejects_unbound_client_key() -> None:
    settings = Settings(
        api_keys_json=json.dumps({"jarvis": "j" * 64, "ultron": "u" * 64}),
        client_user_ids_json=json.dumps({"jarvis": "owner-one"}),
    )
    with pytest.raises(ValueError, match="ultron"):
        settings.validate_runtime()


def test_startup_rejects_binding_without_client_key() -> None:
    settings = Settings(
        api_keys_json=json.dumps({"jarvis": "j" * 64}),
        client_user_ids_json=json.dumps({"jarvis": "owner-one", "ultron": "owner-two"}),
    )
    with pytest.raises(ValueError, match="without a configured API key"):
        settings.validate_runtime()


def test_startup_accepts_fully_bound_client_keys() -> None:
    settings = Settings(
        api_keys_json=json.dumps({"jarvis": "j" * 64}),
        client_user_ids_json=json.dumps({"jarvis": "owner-one"}),
    )
    settings.validate_runtime()


def test_user_scoped_routes_reject_a_user_id_that_is_not_bound(tmp_path, monkeypatch) -> None:
    settings, headers = _settings(tmp_path)
    monkeypatch.setattr(main, "get_settings", lambda: settings)
    jarvis = headers["jarvis"]
    ultron = headers["ultron"]

    with TestClient(main.app) as client:
        gemini = FakeProvider("gemini")
        local = FakeProvider("local")
        main.app.state.providers["gemini"] = gemini
        main.app.state.providers["local"] = local

        # Chat as another owner fails before any provider budget is reserved.
        denied_chat = client.post(
            "/v1/chat",
            json={
                "user_id": "owner-two",
                "conversation_id": "intrusion",
                "message": "Act as the other owner.",
                "provider": "gemini",
            },
            headers=jarvis,
        )
        assert denied_chat.status_code == 403
        assert gemini.calls == 0
        usage = client.get("/v1/usage", headers=jarvis).json()
        assert usage["requests"]["gemini"] == {"used": 0, "limit": 1}

        # The bound owner can still chat.
        allowed_chat = client.post(
            "/v1/chat",
            json={
                "user_id": "owner-one",
                "conversation_id": "owner-conversation",
                "message": "Hello.",
                "provider": "local",
            },
            headers=jarvis,
        )
        assert allowed_chat.status_code == 200
        assert local.calls == 1

        # Saved-memory writes for another owner are rejected and store nothing.
        denied_memory = client.post(
            "/v1/memories",
            json={
                "user_id": "owner-two",
                "content": "Planted record.",
                "memory_scope": "shared",
            },
            headers=jarvis,
        )
        assert denied_memory.status_code == 403

        created = client.post(
            "/v1/memories",
            json={
                "user_id": "owner-one",
                "content": "Owner-one note.",
                "memory_scope": "shared",
            },
            headers=jarvis,
        )
        assert created.status_code == 201
        memory_id = created.json()["id"]

        for url in (
            "/v1/memories?user_id=owner-two",
            "/v1/memories?user_id=owner-two&memory_scope=shared",
            "/v1/conversations?user_id=owner-two",
            "/v1/conversations/owner-conversation/messages?user_id=owner-two",
        ):
            assert client.get(url, headers=jarvis).status_code == 403

        assert (
            client.delete(f"/v1/memories/{memory_id}?user_id=owner-two", headers=jarvis).status_code
            == 403
        )
        assert (
            client.delete(
                "/v1/conversations/owner-conversation?user_id=owner-two", headers=jarvis
            ).status_code
            == 403
        )

        # Ultron is bound to owner-two and cannot reach owner-one's shared record either.
        assert (
            client.get(
                "/v1/memories?user_id=owner-two&memory_scope=shared", headers=ultron
            ).json()
            == []
        )

        # Rejected calls changed nothing for owner-one.
        owner_memories = client.get("/v1/memories?user_id=owner-one", headers=jarvis).json()
        assert [item["id"] for item in owner_memories] == [memory_id]
        owner_conversations = client.get(
            "/v1/conversations?user_id=owner-one", headers=jarvis
        ).json()
        assert [item["conversation_id"] for item in owner_conversations] == [
            "owner-conversation"
        ]
        owner_messages = client.get(
            "/v1/conversations/owner-conversation/messages?user_id=owner-one", headers=jarvis
        ).json()
        assert len(owner_messages) == 2


def test_clients_bound_to_the_same_owner_share_only_shared_memory(tmp_path, monkeypatch) -> None:
    settings, headers = _settings(tmp_path)
    monkeypatch.setattr(main, "get_settings", lambda: settings)
    alfred = headers["alfred"]
    jarvis = headers["jarvis"]
    ultron = headers["ultron"]

    with TestClient(main.app) as client:
        shared = client.post(
            "/v1/memories",
            json={
                "user_id": "owner-one",
                "content": "Shared owner fact.",
                "memory_scope": "shared",
            },
            headers=jarvis,
        )
        private = client.post(
            "/v1/memories",
            json={
                "user_id": "owner-one",
                "content": "Jarvis-only fact.",
                "memory_scope": "app",
            },
            headers=jarvis,
        )
        assert shared.status_code == 201
        assert private.status_code == 201

        # ALFRED is bound to owner-one like Jarvis, so it reads only the shared record.
        alfred_shared = client.get(
            "/v1/memories?user_id=owner-one&memory_scope=shared", headers=alfred
        )
        assert alfred_shared.status_code == 200
        assert [item["id"] for item in alfred_shared.json()] == [shared.json()["id"]]
        assert (
            client.get("/v1/memories?user_id=owner-one&memory_scope=app", headers=alfred).json()
            == []
        )

        # A shared binding is still not a claim on the other owner's identity.
        assert client.get("/v1/memories?user_id=owner-two", headers=alfred).status_code == 403

        # Ultron is bound to owner-two, so it sees none of owner-one's records.
        assert (
            client.get(
                "/v1/memories?user_id=owner-two&memory_scope=shared", headers=ultron
            ).json()
            == []
        )
        assert (
            client.delete(
                f"/v1/memories/{shared.json()['id']}?user_id=owner-one", headers=ultron
            ).status_code
            in (403, 404)
        )
