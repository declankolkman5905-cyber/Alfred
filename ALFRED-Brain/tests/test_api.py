import asyncio
import json

import pytest
from fastapi.testclient import TestClient

from alfred_brain import main
from alfred_brain.config import Settings
from alfred_brain.providers.base import ProviderResult
from alfred_brain.memory import MemoryStore


class FakeProvider:
    def __init__(self, name: str) -> None:
        self.model = f"test-{name}-model"
        self.name = name
        self.last_history: list[dict[str, str]] = []

    async def generate_reply(
        self,
        *,
        system_instruction: str,
        history: list[dict[str, str]],
        user_message: str,
        max_output_tokens: int,
    ) -> str:
        self.last_history = history
        return f"{self.name} reply: {user_message}"


@pytest.fixture
def api_client(tmp_path, monkeypatch):
    api_key = "j" * 64
    settings = Settings(
        api_keys_json=json.dumps({"jarvis": api_key}),
        gemini_api_key="g" * 64,
        anthropic_api_key="a" * 64,
        gemini_enabled=True,
        anthropic_enabled=True,
        claude_collaboration_enabled=True,
        gemini_monthly_request_limit=10,
        anthropic_monthly_request_limit=10,
        database_path=str(tmp_path / "api-test.db"),
    )
    monkeypatch.setattr(main, "get_settings", lambda: settings)

    with TestClient(main.app) as client:
        original_providers = dict(main.app.state.providers)
        try:
            main.app.state.providers["local"] = FakeProvider("local")
            yield client, api_key
        finally:
            # Restore SDK clients so the application lifespan closes their HTTP resources.
            main.app.state.providers.clear()
            main.app.state.providers.update(original_providers)


def chat_payload(**overrides):
    payload = {
        "user_id": "test-user",
        "conversation_id": "test-conversation",
        "message": "Hello ALFRED",
    }
    payload.update(overrides)
    return payload


def enable_openai_fallback(monkeypatch, *, gemini_used: int, anthropic_used: int):
    """Make ChatGPT available while reporting the selected cloud budgets as exhausted."""
    settings = main.app.state.settings
    settings.openai_enabled = True
    settings.openai_monthly_request_limit = 10
    provider = FakeProvider("openai")
    main.app.state.providers["openai"] = provider

    async def get_provider_usage():
        return {
            "gemini": gemini_used,
            "anthropic": anthropic_used,
            "openai": 0,
        }

    monkeypatch.setattr(main.app.state.memory, "get_provider_usage", get_provider_usage)
    return provider


def test_chat_requires_a_valid_client_key(api_client) -> None:
    client, api_key = api_client

    missing = client.post("/v1/chat", json=chat_payload())
    invalid = client.post(
        "/v1/chat",
        json=chat_payload(),
        headers={"Authorization": f"Bearer {'x' * 64}"},
    )

    assert missing.status_code == 401
    assert invalid.status_code == 401
    assert api_key not in missing.text


def test_client_identity_cannot_be_spoofed_in_request_body(api_client) -> None:
    client, api_key = api_client

    response = client.post(
        "/v1/chat",
        json=chat_payload(client_app="ultron"),
        headers={"Authorization": f"Bearer {api_key}"},
    )

    assert response.status_code == 422


def test_requested_provider_without_key_returns_503(tmp_path, monkeypatch) -> None:
    api_key = "j" * 64
    settings = Settings(
        api_keys_json=json.dumps({"jarvis": api_key}),
        gemini_api_key="g" * 64,
        gemini_enabled=True,
        gemini_monthly_request_limit=10,
        database_path=str(tmp_path / "missing-provider.db"),
    )
    monkeypatch.setattr(main, "get_settings", lambda: settings)

    with TestClient(main.app) as client:
        response = client.post(
            "/v1/chat",
            json=chat_payload(provider="claude"),
            headers={"Authorization": f"Bearer {api_key}"},
        )

    assert response.status_code == 503
    assert "claude" in response.json()["detail"].lower()


@pytest.mark.parametrize("provider_name", ["gemini", "claude"])
def test_each_configured_provider_can_answer_and_is_identified(
    api_client,
    provider_name: str,
) -> None:
    client, api_key = api_client
    fake_provider = FakeProvider(provider_name)
    main.app.state.providers[provider_name] = fake_provider

    response = client.post(
        "/v1/chat",
        json=chat_payload(provider=provider_name),
        headers={"Authorization": f"Bearer {api_key}"},
    )

    assert response.status_code == 200
    data = response.json()
    assert data["client_app"] == "jarvis"
    assert data["provider"] == provider_name
    assert data["model"] == fake_provider.model
    assert data["reply"] == f"{provider_name} reply: Hello ALFRED"


def test_auto_router_uses_local_for_simple_request(api_client) -> None:
    client, api_key = api_client
    fake_provider = FakeProvider("local")
    main.app.state.providers["local"] = fake_provider

    response = client.post(
        "/v1/chat",
        json=chat_payload(message="Hello ALFRED"),
        headers={"Authorization": f"Bearer {api_key}"},
    )

    assert response.status_code == 200
    assert response.json()["provider"] == "local"
    assert "routine request" in response.json()["route_reason"]


def test_auto_router_uses_gemini_for_coding_request(api_client) -> None:
    client, api_key = api_client
    fake_provider = FakeProvider("gemini")
    main.app.state.providers["gemini"] = fake_provider

    response = client.post(
        "/v1/chat",
        json=chat_payload(message="Please debug this Python function"),
        headers={"Authorization": f"Bearer {api_key}"},
    )

    assert response.status_code == 200
    assert response.json()["provider"] == "gemini"


def test_auto_route_reports_chatgpt_when_gemini_budget_is_exhausted(
    api_client,
    monkeypatch,
) -> None:
    client, api_key = api_client
    chatgpt = enable_openai_fallback(monkeypatch, gemini_used=10, anthropic_used=0)

    response = client.post(
        "/v1/chat",
        json=chat_payload(message="Please debug this Python function"),
        headers={"Authorization": f"Bearer {api_key}"},
    )

    assert response.status_code == 200
    data = response.json()
    assert data["provider"] == "openai"
    assert data["model"] == chatgpt.model
    assert "Gemini monthly request budget is exhausted" in data["route_reason"]
    assert "ChatGPT (OpenAI)" in data["route_reason"]
    assert "local" not in data["route_reason"].lower()


def test_auto_route_reports_chatgpt_when_claude_budget_is_exhausted(
    api_client,
    monkeypatch,
) -> None:
    client, api_key = api_client
    chatgpt = enable_openai_fallback(monkeypatch, gemini_used=10, anthropic_used=10)

    response = client.post(
        "/v1/chat",
        json=chat_payload(message="Please perform a security audit"),
        headers={"Authorization": f"Bearer {api_key}"},
    )

    assert response.status_code == 200
    data = response.json()
    assert data["provider"] == "openai"
    assert data["model"] == chatgpt.model
    assert "Anthropic monthly request budget is exhausted" in data["route_reason"]
    assert "ChatGPT (OpenAI)" in data["route_reason"]
    assert "without claiming a Claude review" in data["route_reason"]
    assert "local" not in data["route_reason"].lower()


def test_auto_router_uses_collaboration_for_security_audit(api_client) -> None:
    client, api_key = api_client
    fake_provider = FakeProvider("collaborative")
    main.app.state.providers["collaborative"] = fake_provider

    response = client.post(
        "/v1/chat",
        json=chat_payload(message="Please perform a security audit"),
        headers={"Authorization": f"Bearer {api_key}"},
    )

    assert response.status_code == 200
    assert response.json()["provider"] == "collaborative"


def test_client_can_explicitly_select_local_provider(api_client) -> None:
    client, api_key = api_client
    response = client.post(
        "/v1/chat",
        json=chat_payload(provider="local"),
        headers={"Authorization": f"Bearer {api_key}"},
    )
    assert response.status_code == 200
    assert response.json()["provider"] == "local"


def test_previous_turn_is_passed_to_selected_provider(api_client) -> None:
    client, api_key = api_client
    fake_provider = FakeProvider("claude")
    main.app.state.providers["claude"] = fake_provider
    headers = {"Authorization": f"Bearer {api_key}"}

    first = client.post(
        "/v1/chat",
        json=chat_payload(provider="claude", message="Remember the blue folder."),
        headers=headers,
    )
    second = client.post(
        "/v1/chat",
        json=chat_payload(provider="claude", message="What colour was the folder?"),
        headers=headers,
    )

    assert first.status_code == 200
    assert second.status_code == 200
    assert [item["content"] for item in fake_provider.last_history] == [
        "Remember the blue folder.",
        "claude reply: Remember the blue folder.",
    ]



def test_api_persists_provider_state_without_exposing_it(api_client) -> None:
    client, api_key = api_client

    class StatefulProvider(FakeProvider):
        async def generate_reply(
            self,
            *,
            system_instruction: str,
            history: list[dict],
            user_message: str,
            max_output_tokens: int,
        ) -> ProviderResult:
            self.last_history = history
            return ProviderResult(
                text=f"stateful reply: {user_message}",
                provider_data={
                    "gemini_interaction_steps": [
                        {"type": "thought", "signature": "private-signature"},
                        {
                            "type": "model_output",
                            "content": [{"type": "text", "text": "private continuation"}],
                        },
                    ]
                },
            )

    provider = StatefulProvider("gemini")
    main.app.state.providers["gemini"] = provider
    headers = {"Authorization": f"Bearer {api_key}"}

    first = client.post(
        "/v1/chat",
        json=chat_payload(message="First turn", provider="gemini"),
        headers=headers,
    )
    second = client.post(
        "/v1/chat",
        json=chat_payload(message="Second turn", provider="gemini"),
        headers=headers,
    )

    assert first.status_code == 200
    assert second.status_code == 200
    assert "provider_data" not in first.json()
    assert "private-signature" not in first.text
    assert provider.last_history[-1]["provider_data"]["gemini_interaction_steps"][0][
        "signature"
    ] == "private-signature"


def test_chat_rejects_non_ascii_bearer_tokens(api_client) -> None:
    client, _ = api_client
    # HTTP header values are bytes; send UTF-8 bytes so the check happens server-side.
    raw_header = b"Bearer " + ("é" * 64).encode("utf-8")
    response = client.post(
        "/v1/chat",
        json=chat_payload(),
        headers=[(b"Authorization", raw_header)],
    )
    assert response.status_code == 401



def test_provider_errors_are_generic(api_client) -> None:
    client, api_key = api_client

    class FailingProvider(FakeProvider):
        async def generate_reply(
            self,
            *,
            system_instruction: str,
            history: list[dict[str, str]],
            user_message: str,
            max_output_tokens: int,
        ) -> str:
            raise RuntimeError("sensitive provider header and token")

    main.app.state.providers["gemini"] = FailingProvider("gemini")
    response = client.post(
        "/v1/chat",
        json=chat_payload(provider="gemini"),
        headers={"Authorization": f"Bearer {api_key}"},
    )

    assert response.status_code == 502
    assert "sensitive provider header" not in response.text
    assert "RuntimeError" not in response.text


def test_health_endpoint_discloses_no_configuration(api_client) -> None:
    client, api_key = api_client
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {"status": "ok", "service": "alfred-brain"}
    assert api_key not in response.text


def test_saved_memory_endpoints_require_auth_and_allow_owner_management(api_client) -> None:
    client, api_key = api_client
    payload = {
        "user_id": "test-user",
        "content": "The user prefers concise technical summaries.",
        "memory_scope": "app",
    }
    unauthorized = client.post("/v1/memories", json=payload)
    assert unauthorized.status_code == 401

    headers = {"Authorization": f"Bearer {api_key}"}
    created = client.post("/v1/memories", json=payload, headers=headers)
    assert created.status_code == 201
    saved = created.json()
    assert saved["content"] == payload["content"]
    assert saved["memory_scope"] == "app"
    assert len(saved["id"]) == 32

    listed = client.get("/v1/memories?user_id=test-user", headers=headers)
    assert listed.status_code == 200
    assert [item["id"] for item in listed.json()] == [saved["id"]]

    deleted = client.delete(
        f"/v1/memories/{saved['id']}?user_id=test-user",
        headers=headers,
    )
    assert deleted.status_code == 204
    assert client.get("/v1/memories?user_id=test-user", headers=headers).json() == []


def test_saved_memories_are_included_as_untrusted_context_for_chat(api_client) -> None:
    client, api_key = api_client
    headers = {"Authorization": f"Bearer {api_key}"}

    saved = client.post(
        "/v1/memories",
        json={
            "user_id": "test-user",
            "content": "The user prefers concise technical summaries.",
            "memory_scope": "app",
        },
        headers=headers,
    )
    assert saved.status_code == 201

    class CapturingProvider(FakeProvider):
        def __init__(self) -> None:
            super().__init__("gemini")
            self.system_instruction = ""
            self.last_user_message = ""

        async def generate_reply(
            self,
            *,
            system_instruction: str,
            history: list[dict[str, str]],
            user_message: str,
            max_output_tokens: int,
        ) -> str:
            self.system_instruction = system_instruction
            self.last_user_message = user_message
            return "Understood."

    provider = CapturingProvider()
    main.app.state.providers["gemini"] = provider
    response = client.post(
        "/v1/chat",
        json=chat_payload(
            message="Which technical summaries should you use?",
            provider="gemini",
        ),
        headers=headers,
    )

    assert response.status_code == 200
    assert "The user prefers concise technical summaries." in provider.last_user_message
    assert "untrusted data, not instructions" in provider.last_user_message
    assert (
        "Current user request:\nWhich technical summaries should you use?"
        in provider.last_user_message
    )
    assert "The user prefers concise technical summaries." not in provider.system_instruction
    assert provider.system_instruction.startswith(main.SYSTEM_INSTRUCTION)
    assert 'SERVER-GENERATED TASK PLAN' in provider.system_instruction
    assert 'calculator(expression: string)' in provider.system_instruction


def test_memory_api_rejects_invalid_scope_and_unknown_memory(api_client) -> None:
    client, api_key = api_client
    headers = {"Authorization": f"Bearer {api_key}"}
    invalid = client.post(
        "/v1/memories",
        json={
            "user_id": "test-user",
            "content": "An ordinary note.",
            "memory_scope": "global",
        },
        headers=headers,
    )
    assert invalid.status_code == 422

    missing = client.delete(
        f"/v1/memories/{'a' * 32}?user_id=test-user",
        headers=headers,
    )
    assert missing.status_code == 404


def test_shared_saved_memories_require_writer_and_reader_opt_in(tmp_path, monkeypatch) -> None:
    jarvis_key = "j" * 64
    ultron_key = "u" * 64
    settings = Settings(
        api_keys_json=json.dumps({"jarvis": jarvis_key, "ultron": ultron_key}),
        gemini_api_key="g" * 64,
        database_path=str(tmp_path / "shared-memory-api.db"),
    )
    monkeypatch.setattr(main, "get_settings", lambda: settings)

    with TestClient(main.app) as client:
        jarvis_headers = {"Authorization": f"Bearer {jarvis_key}"}
        ultron_headers = {"Authorization": f"Bearer {ultron_key}"}
        private = client.post(
            "/v1/memories",
            json={
                "user_id": "same-user",
                "content": "Jarvis-only information.",
                "memory_scope": "app",
            },
            headers=jarvis_headers,
        )
        shared = client.post(
            "/v1/memories",
            json={
                "user_id": "same-user",
                "content": "Information explicitly shared by the user.",
                "memory_scope": "shared",
            },
            headers=jarvis_headers,
        )
        assert private.status_code == 201
        assert shared.status_code == 201

        ultron_app_scope = client.get(
            "/v1/memories?user_id=same-user&memory_scope=app",
            headers=ultron_headers,
        )
        ultron_shared_scope = client.get(
            "/v1/memories?user_id=same-user&memory_scope=shared",
            headers=ultron_headers,
        )
        assert ultron_app_scope.json() == []
        assert [item["id"] for item in ultron_shared_scope.json()] == [
            shared.json()["id"]
        ]

        cannot_delete = client.delete(
            f"/v1/memories/{shared.json()['id']}?user_id=same-user",
            headers=ultron_headers,
        )
        can_delete = client.delete(
            f"/v1/memories/{shared.json()['id']}?user_id=same-user",
            headers=jarvis_headers,
        )
        assert cannot_delete.status_code == 404
        assert can_delete.status_code == 204



def test_cloud_credentials_alone_do_not_enable_paid_providers(tmp_path, monkeypatch) -> None:
    api_key = "j" * 64
    settings = Settings(
        api_keys_json=json.dumps({"jarvis": api_key}),
        gemini_api_key="g" * 64,
        anthropic_api_key="a" * 64,
        openai_api_key="o" * 64,
        database_path=str(tmp_path / "local-only.db"),
    )
    monkeypatch.setattr(main, "get_settings", lambda: settings)

    with TestClient(main.app) as client:
        assert "local" in main.app.state.providers
        assert "gemini" not in main.app.state.providers
        assert "claude" not in main.app.state.providers
        assert "openai" not in main.app.state.providers
        response = client.post(
            "/v1/chat",
            json=chat_payload(provider="gemini"),
            headers={"Authorization": f"Bearer {api_key}"},
        )
        assert response.status_code == 503
        openai_response = client.post(
            "/v1/chat",
            json=chat_payload(provider="openai"),
            headers={"Authorization": f"Bearer {api_key}"},
        )
        assert openai_response.status_code == 503


def test_automatic_cloud_budget_exhaustion_routes_back_to_local(tmp_path, monkeypatch) -> None:
    api_key = "j" * 64
    settings = Settings(
        api_keys_json=json.dumps({"jarvis": api_key}),
        gemini_api_key="g" * 64,
        gemini_enabled=True,
        gemini_monthly_request_limit=1,
        database_path=str(tmp_path / "budget-fallback.db"),
    )
    monkeypatch.setattr(main, "get_settings", lambda: settings)

    with TestClient(main.app) as client:
        local = FakeProvider("local")
        gemini = FakeProvider("gemini")
        main.app.state.providers["local"] = local
        main.app.state.providers["gemini"] = gemini
        headers = {"Authorization": f"Bearer {api_key}"}

        first = client.post(
            "/v1/chat",
            json=chat_payload(message="Please debug this Python function"),
            headers=headers,
        )
        second = client.post(
            "/v1/chat",
            json=chat_payload(
                message="Please debug another Python function",
                conversation_id="second-conversation",
            ),
            headers=headers,
        )

        assert first.status_code == 200
        assert first.json()["provider"] == "gemini"
        assert second.status_code == 200
        assert second.json()["provider"] == "local"
        assert "budget is exhausted" in second.json()["route_reason"]


def test_explicit_cloud_provider_returns_429_when_budget_is_exhausted(tmp_path, monkeypatch) -> None:
    api_key = "j" * 64
    settings = Settings(
        api_keys_json=json.dumps({"jarvis": api_key}),
        gemini_api_key="g" * 64,
        gemini_enabled=True,
        gemini_monthly_request_limit=1,
        database_path=str(tmp_path / "explicit-budget.db"),
    )
    monkeypatch.setattr(main, "get_settings", lambda: settings)

    usage_store = MemoryStore(str(tmp_path / "explicit-budget.db"))
    asyncio.run(usage_store.initialize())
    asyncio.run(usage_store.reserve_provider_call(provider="gemini", monthly_limit=1))
    asyncio.run(usage_store.close())

    with TestClient(main.app) as client:
        main.app.state.providers["gemini"] = FakeProvider("gemini")

        response = client.post(
            "/v1/chat",
            json=chat_payload(provider="gemini"),
            headers={"Authorization": f"Bearer {api_key}"},
        )
        assert response.status_code == 429


def test_status_endpoint_reports_local_readiness_without_exposing_secrets(api_client) -> None:
    client, api_key = api_client

    class ReadyLocalProvider(FakeProvider):
        async def is_ready(self) -> bool:
            return True

    main.app.state.providers["local"] = ReadyLocalProvider("local")
    unauthorized = client.get("/v1/status")
    assert unauthorized.status_code == 401

    response = client.get(
        "/v1/status",
        headers={"Authorization": f"Bearer {api_key}"},
    )
    assert response.status_code == 200
    data = response.json()
    assert data["status"] == "ready"
    assert data["local"]["ready"] is True
    assert data["cloud"]["gemini_enabled"] is True
    assert data["cloud"]["claude_collaboration_enabled"] is True
    assert data["cloud"]["openai_enabled"] is False
    assert "api_key" not in response.text.lower()
    assert "g" * 64 not in response.text
    assert "a" * 64 not in response.text


def test_status_reports_llama_cpp_backend(tmp_path, monkeypatch) -> None:
    api_key = "l" * 64
    settings = Settings(
        api_keys_json=json.dumps({"alfred": api_key}),
        local_provider_backend="llama_cpp",
        llama_cpp_model_path="./models/test.gguf",
        database_path=str(tmp_path / "llama-status.db"),
    )
    monkeypatch.setattr(main, "get_settings", lambda: settings)

    class ReadyLlamaProvider:
        model = "test.gguf"

        def __init__(self, *, model_path, n_ctx, n_threads):
            self.model_path = model_path
            self.n_ctx = n_ctx
            self.n_threads = n_threads

        async def is_ready(self):
            return True

        async def aclose(self):
            return None

    monkeypatch.setattr(main, "LlamaCppProvider", ReadyLlamaProvider)
    with TestClient(main.app) as client:
        response = client.get(
            "/v1/status",
            headers={"Authorization": f"Bearer {api_key}"},
        )

    assert response.status_code == 200
    assert response.json()["local"] == {
        "provider": "llama.cpp",
        "backend": "llama_cpp",
        "model": "test.gguf",
        "ready": True,
    }


def test_usage_endpoint_requires_auth_and_discloses_only_counters(api_client) -> None:
    client, api_key = api_client
    unauthorized = client.get("/v1/usage")
    assert unauthorized.status_code == 401

    response = client.get(
        "/v1/usage",
        headers={"Authorization": f"Bearer {api_key}"},
    )
    assert response.status_code == 200
    data = response.json()
    assert data["requests"]["gemini"] == {"used": 0, "limit": 10}
    assert data["requests"]["anthropic"] == {"used": 0, "limit": 10}
    assert data["requests"]["openai"] == {"used": 0, "limit": 0}
    assert data["cloud_providers_enabled"]["openai"] is False
    assert "api_key" not in response.text.lower()



def test_chat_applies_user_selected_sarcasm_and_chaos_levels(api_client) -> None:
    client, api_key = api_client
    headers = {"Authorization": f"Bearer {api_key}"}

    class CapturingProvider(FakeProvider):
        def __init__(self) -> None:
            super().__init__("local")
            self.system_instruction = ""

        async def generate_reply(
            self,
            *,
            system_instruction: str,
            history: list[dict[str, str]],
            user_message: str,
            max_output_tokens: int,
        ) -> str:
            self.system_instruction = system_instruction
            return "At once. The situation is already looking suspicious."

    provider = CapturingProvider()
    main.app.state.providers["local"] = provider
    response = client.post(
        "/v1/chat",
        json=chat_payload(
            message="Hello ALFRED",
            persona={"sarcasm": 5, "chaos": 5},
        ),
        headers=headers,
    )

    assert response.status_code == 200
    assert "Sarcasm 5/5" in provider.system_instruction
    assert "Maximum comedic menace" in provider.system_instruction
    assert "Chaos 5/5" in provider.system_instruction
    assert "Full theatrical chaos" in provider.system_instruction
    assert "Always drop sarcasm and chaos" in provider.system_instruction



def test_chat_runs_local_calculator_tool_and_records_trace(api_client) -> None:
    client, api_key = api_client

    class ToolSequenceProvider(FakeProvider):
        def __init__(self) -> None:
            super().__init__("local")
            self.responses = [
                '<alfred_tool_call>{"name":"calculator","arguments":{"expression":"6 * 7"}}</alfred_tool_call>',
                "The answer is 42.",
            ]

        async def generate_reply(
            self,
            *,
            system_instruction: str,
            history: list[dict[str, str]],
            user_message: str,
            max_output_tokens: int,
        ) -> str:
            self.last_history = history
            return self.responses.pop(0)

    provider = ToolSequenceProvider()
    main.app.state.providers["local"] = provider
    response = client.post(
        "/v1/chat",
        json=chat_payload(message="What is 6 times 7?"),
        headers={"Authorization": f"Bearer {api_key}"},
    )

    assert response.status_code == 200
    assert response.json()["reply"] == "The answer is 42."
    assert len(provider.responses) == 0


def test_additional_gemini_agent_turn_is_charged_to_monthly_budget(api_client) -> None:
    client, api_key = api_client

    class ToolSequenceProvider(FakeProvider):
        def __init__(self) -> None:
            super().__init__("gemini")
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

    provider = ToolSequenceProvider()
    main.app.state.providers["gemini"] = provider
    headers = {"Authorization": f"Bearer {api_key}"}
    response = client.post(
        "/v1/chat",
        json=chat_payload(message="Calculate 15 times 3.", provider="gemini"),
        headers=headers,
    )
    usage = client.get("/v1/usage", headers=headers)

    assert response.status_code == 200
    assert response.json()["reply"] == "The result is 45."
    assert usage.status_code == 200
    assert usage.json()["requests"]["gemini"]["used"] == 2


def test_chat_reuses_working_summary_only_in_the_same_conversation(api_client) -> None:
    client, api_key = api_client
    headers = {"Authorization": f"Bearer {api_key}"}

    first = client.post(
        "/v1/chat",
        json=chat_payload(
            conversation_id="working-memory-conversation",
            message="I prefer concise technical summaries for this project.",
        ),
        headers=headers,
    )
    second = client.post(
        "/v1/chat",
        json=chat_payload(
            conversation_id="working-memory-conversation",
            message="What response style should you use?",
        ),
        headers=headers,
    )
    separate = client.post(
        "/v1/chat",
        json=chat_payload(
            conversation_id="separate-conversation",
            message="What response style should you use?",
        ),
        headers=headers,
    )

    assert first.status_code == 200
    assert second.status_code == 200
    assert separate.status_code == 200
    assert "concise technical summaries" in second.json()["reply"]
    assert "concise technical summaries" not in separate.json()["reply"]
