import json

from fastapi.testclient import TestClient

from alfred_brain import main
from alfred_brain.config import Settings


class EchoProvider:
    model = "test-echo-model"

    async def generate_reply(
        self,
        *,
        system_instruction: str,
        history: list[dict[str, str]],
        user_message: str,
        max_output_tokens: int,
    ) -> str:
        return f"echo: {user_message.rsplit('Current user request:\n', 1)[-1]}"


def _settings(tmp_path) -> tuple[Settings, dict[str, dict[str, str]]]:
    jarvis_key = "j" * 64
    ultron_key = "u" * 64
    settings = Settings(
        api_keys_json=json.dumps({"jarvis": jarvis_key, "ultron": ultron_key}),
        client_user_ids_json=json.dumps({"jarvis": "test-user", "ultron": "test-user"}),
        database_path=str(tmp_path / "conversations.db"),
    )
    return settings, {
        "jarvis": {"Authorization": f"Bearer {jarvis_key}"},
        "ultron": {"Authorization": f"Bearer {ultron_key}"},
    }


def _chat(client, headers, conversation_id: str, message: str, **overrides):
    payload = {
        "user_id": "test-user",
        "conversation_id": conversation_id,
        "message": message,
        "provider": "local",
    }
    payload.update(overrides)
    return client.post("/v1/chat", json=payload, headers=headers)


def test_conversation_list_messages_and_delete_are_owner_scoped(tmp_path, monkeypatch) -> None:
    settings, headers = _settings(tmp_path)
    monkeypatch.setattr(main, "get_settings", lambda: settings)

    with TestClient(main.app) as client:
        main.app.state.providers["local"] = EchoProvider()
        jarvis = headers["jarvis"]
        ultron = headers["ultron"]

        assert client.get("/v1/conversations?user_id=test-user").status_code == 401

        first = _chat(client, jarvis, "conversation-one", "First message")
        second = _chat(client, jarvis, "conversation-one", "Second message")
        other = _chat(client, jarvis, "conversation-two", "Another chat")
        ultron_chat = _chat(client, ultron, "conversation-one", "Ultron message")
        assert first.status_code == second.status_code == other.status_code == 200
        assert ultron_chat.status_code == 200

        listing = client.get("/v1/conversations?user_id=test-user", headers=jarvis)
        assert listing.status_code == 200
        conversations = listing.json()
        assert [item["conversation_id"] for item in conversations] == [
            "conversation-two",
            "conversation-one",
        ]
        one = next(item for item in conversations if item["conversation_id"] == "conversation-one")
        assert one["turn_count"] == 2

        messages = client.get(
            "/v1/conversations/conversation-one/messages?user_id=test-user",
            headers=jarvis,
        )
        assert messages.status_code == 200
        contents = [item["content"] for item in messages.json()]
        assert contents == [
            "First message",
            "echo: First message",
            "Second message",
            "echo: Second message",
        ]
        assert "Ultron message" not in contents
        assert all(item["role"] in {"user", "assistant"} for item in messages.json())

        # The other app cannot see app-private conversation messages or delete them.
        other_app_messages = client.get(
            "/v1/conversations/conversation-one/messages?user_id=test-user",
            headers=ultron,
        )
        assert other_app_messages.status_code == 200
        assert [item["content"] for item in other_app_messages.json()] == [
            "Ultron message",
            "echo: Ultron message",
        ]

        deleted_by_other = client.delete(
            "/v1/conversations/conversation-one?user_id=test-user",
            headers=ultron,
        )
        assert deleted_by_other.status_code == 204
        still_there = client.get(
            "/v1/conversations/conversation-one/messages?user_id=test-user",
            headers=jarvis,
        )
        assert len(still_there.json()) == 4

        deleted = client.delete(
            "/v1/conversations/conversation-one?user_id=test-user",
            headers=jarvis,
        )
        assert deleted.status_code == 204
        after = client.get(
            "/v1/conversations/conversation-one/messages?user_id=test-user",
            headers=jarvis,
        )
        assert after.status_code == 200
        assert after.json() == []
        remaining = client.get("/v1/conversations?user_id=test-user", headers=jarvis).json()
        assert [item["conversation_id"] for item in remaining] == ["conversation-two"]

        # A client cannot act as a different user, so another user's data stays unreachable.
        other_user = _chat(
            client,
            jarvis,
            "conversation-one",
            "Other user message",
            user_id="different-user",
        )
        assert other_user.status_code == 403
        assert client.get(
            "/v1/conversations?user_id=different-user",
            headers=jarvis,
        ).status_code == 403
        remaining_for_owner = client.get(
            "/v1/conversations?user_id=test-user",
            headers=jarvis,
        ).json()
        assert [item["conversation_id"] for item in remaining_for_owner] == [
            "conversation-two"
        ]


def test_shared_conversation_visibility_requires_explicit_opt_in(tmp_path, monkeypatch) -> None:
    settings, headers = _settings(tmp_path)
    monkeypatch.setattr(main, "get_settings", lambda: settings)

    with TestClient(main.app) as client:
        main.app.state.providers["local"] = EchoProvider()
        shared = _chat(
            client,
            headers["jarvis"],
            "shared-conversation",
            "Shared message",
            memory_scope="shared",
        )
        private = _chat(
            client,
            headers["jarvis"],
            "private-conversation",
            "Private message",
            memory_scope="app",
        )
        assert shared.status_code == private.status_code == 200

        ultron_shared = client.get(
            "/v1/conversations/shared-conversation/messages?user_id=test-user&memory_scope=shared",
            headers=headers["ultron"],
        )
        ultron_private = client.get(
            "/v1/conversations/private-conversation/messages?user_id=test-user&memory_scope=shared",
            headers=headers["ultron"],
        )
        assert [item["content"] for item in ultron_shared.json()] == [
            "Shared message",
            "echo: Shared message",
        ]
        assert ultron_private.json() == []

        listed = client.get(
            "/v1/conversations?user_id=test-user&memory_scope=shared",
            headers=headers["ultron"],
        ).json()
        assert [item["conversation_id"] for item in listed] == ["shared-conversation"]


def test_conversation_endpoints_validate_parameters(tmp_path, monkeypatch) -> None:
    settings, headers = _settings(tmp_path)
    monkeypatch.setattr(main, "get_settings", lambda: settings)

    with TestClient(main.app) as client:
        jarvis = headers["jarvis"]
        assert client.get("/v1/conversations", headers=jarvis).status_code == 422
        assert client.get(
            "/v1/conversations/conversation-one/messages?user_id=test-user&limit=0",
            headers=jarvis,
        ).status_code == 422
        assert client.get(
            "/v1/conversations/conversation-one/messages?user_id=test-user&memory_scope=global",
            headers=jarvis,
        ).status_code == 422
        assert client.get(
            "/v1/conversations?user_id=test-user&limit=101",
            headers=jarvis,
        ).status_code == 422
