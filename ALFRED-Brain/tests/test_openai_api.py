import json

from fastapi.testclient import TestClient

from alfred_brain import main
from alfred_brain.config import Settings
from alfred_brain.memory import MemoryStore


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
        return f"{self.name} reply: {user_message}"


def make_settings(tmp_path, **overrides) -> tuple[Settings, str]:
    api_key = "j" * 64
    values = {
        "api_keys_json": json.dumps({"jarvis": api_key}),
        "client_user_ids_json": json.dumps({"jarvis": "test-user"}),
        "openai_api_key": "o" * 64,
        "openai_enabled": True,
        "openai_monthly_request_limit": 10,
        "database_path": str(tmp_path / "openai-api.db"),
    }
    values.update(overrides)
    return Settings(**values), api_key


def chat_payload(**overrides):
    payload = {
        "user_id": "test-user",
        "conversation_id": "test-conversation",
        "message": "Hello ALFRED",
    }
    payload.update(overrides)
    return payload


def test_openai_provider_is_constructed_only_when_enabled(tmp_path, monkeypatch) -> None:
    settings, api_key = make_settings(tmp_path)
    monkeypatch.setattr(main, "get_settings", lambda: settings)

    with TestClient(main.app) as client:
        assert "openai" in main.app.state.providers
        original = main.app.state.providers["openai"]
        assert original.model == "gpt-5.4-mini"
        try:
            fake = FakeProvider("openai")
            main.app.state.providers["openai"] = fake
            headers = {"Authorization": f"Bearer {api_key}"}

            explicit = client.post(
                "/v1/chat",
                json=chat_payload(provider="chatgpt", message="Explain this."),
                headers=headers,
            )
            assert explicit.status_code == 200
            assert explicit.json()["provider"] == "openai"
            assert explicit.json()["model"] == fake.model

            creative = client.post(
                "/v1/chat",
                json=chat_payload(
                    message="Write a poem about the rain.",
                    conversation_id="creative-conversation",
                ),
                headers=headers,
            )
            assert creative.status_code == 200
            assert creative.json()["provider"] == "openai"

            usage = client.get("/v1/usage", headers=headers).json()
            assert usage["cloud_providers_enabled"]["openai"] is True
            assert usage["requests"]["openai"] == {"used": 2, "limit": 10}

            status = client.get("/v1/status", headers=headers).json()
            assert status["cloud"]["openai_enabled"] is True
            assert status["cloud"]["openai_requests_used"] == 2
            assert "o" * 64 not in json.dumps(status)
        finally:
            main.app.state.providers["openai"] = original


def test_explicit_openai_request_returns_429_when_budget_is_exhausted(
    tmp_path, monkeypatch
) -> None:
    import asyncio

    settings, api_key = make_settings(tmp_path, openai_monthly_request_limit=1)
    monkeypatch.setattr(main, "get_settings", lambda: settings)

    store = MemoryStore(settings.database_path)
    asyncio.run(store.initialize())
    asyncio.run(store.reserve_provider_call(provider="openai", monthly_limit=1))
    asyncio.run(store.close())

    with TestClient(main.app) as client:
        main.app.state.providers["openai"] = FakeProvider("openai")
        response = client.post(
            "/v1/chat",
            json=chat_payload(provider="openai"),
            headers={"Authorization": f"Bearer {api_key}"},
        )
        assert response.status_code == 429
        assert "OpenAI monthly request limit" in response.json()["detail"]


def test_automatic_openai_budget_exhaustion_falls_back_to_local(tmp_path, monkeypatch) -> None:
    settings, api_key = make_settings(tmp_path, openai_monthly_request_limit=1)
    monkeypatch.setattr(main, "get_settings", lambda: settings)

    with TestClient(main.app) as client:
        main.app.state.providers["local"] = FakeProvider("local")
        main.app.state.providers["openai"] = FakeProvider("openai")
        headers = {"Authorization": f"Bearer {api_key}"}

        first = client.post(
            "/v1/chat",
            json=chat_payload(message="Draft an email to the team."),
            headers=headers,
        )
        second = client.post(
            "/v1/chat",
            json=chat_payload(
                message="Draft another email to the team.",
                conversation_id="second-conversation",
            ),
            headers=headers,
        )

        assert first.status_code == 200
        assert first.json()["provider"] == "openai"
        assert second.status_code == 200
        assert second.json()["provider"] == "local"
        assert "budget is exhausted" in second.json()["route_reason"]


def test_openai_agent_round_trip_charges_the_monthly_budget(tmp_path, monkeypatch) -> None:
    settings, api_key = make_settings(tmp_path)
    monkeypatch.setattr(main, "get_settings", lambda: settings)

    class ToolSequenceProvider(FakeProvider):
        def __init__(self) -> None:
            super().__init__("openai")
            self.responses = [
                '<alfred_tool_call>{"name":"calculator","arguments":{"expression":"15 * 3"}}</alfred_tool_call>',
                "The result is 45.",
            ]

        async def generate_reply(
            self,
            *,
            system_instruction: str,
            history: list[dict[str, str]],
            user_message: str,
            max_output_tokens: int,
        ) -> str:
            return self.responses.pop(0)

    with TestClient(main.app) as client:
        main.app.state.providers["openai"] = ToolSequenceProvider()
        headers = {"Authorization": f"Bearer {api_key}"}
        response = client.post(
            "/v1/chat",
            json=chat_payload(provider="openai", message="Calculate 15 times 3."),
            headers=headers,
        )
        usage = client.get("/v1/usage", headers=headers)

        assert response.status_code == 200
        assert response.json()["reply"] == "The result is 45."
        assert usage.json()["requests"]["openai"]["used"] == 2


def test_explicit_openai_request_without_enabled_provider_returns_503(
    tmp_path, monkeypatch
) -> None:
    settings, api_key = make_settings(
        tmp_path,
        openai_enabled=False,
        openai_monthly_request_limit=0,
    )
    monkeypatch.setattr(main, "get_settings", lambda: settings)

    with TestClient(main.app) as client:
        assert "openai" not in main.app.state.providers
        response = client.post(
            "/v1/chat",
            json=chat_payload(provider="openai"),
            headers={"Authorization": f"Bearer {api_key}"},
        )
        assert response.status_code == 503
        assert "openai" in response.json()["detail"].lower()
