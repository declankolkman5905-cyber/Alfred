import asyncio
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
        return f"{self.name} reply"


def _settings(tmp_path, **overrides) -> tuple[Settings, str]:
    api_key = "j" * 64
    values = {
        "api_keys_json": json.dumps({"jarvis": api_key}),
        "client_user_ids_json": json.dumps({"jarvis": "test-user"}),
        "gemini_api_key": "g" * 64,
        "anthropic_api_key": "a" * 64,
        "openai_api_key": "o" * 64,
        "database_path": str(tmp_path / "fallback-reasons.db"),
    }
    values.update(overrides)
    return Settings(**values), api_key


def _exhaust(tmp_path, provider: str) -> None:
    store = MemoryStore(str(tmp_path / "fallback-reasons.db"))
    asyncio.run(store.initialize())
    assert asyncio.run(store.reserve_provider_call(provider=provider, monthly_limit=1))
    asyncio.run(store.close())


def _chat_with_fakes(api_key: str, message: str):
    names = ("local", "gemini", "claude", "openai", "collaborative")
    with TestClient(main.app) as client:
        original = dict(main.app.state.providers)
        try:
            fakes = {name: FakeProvider(name) for name in names}
            main.app.state.providers.update(fakes)
            response = client.post(
                "/v1/chat",
                json={
                    "user_id": "test-user",
                    "conversation_id": "fallback-conversation",
                    "message": message,
                },
                headers={"Authorization": f"Bearer {api_key}"},
            )
            return response, fakes
        finally:
            main.app.state.providers.clear()
            main.app.state.providers.update(original)


def test_gemini_budget_exhaustion_falls_back_to_chatgpt_with_accurate_reason(
    tmp_path, monkeypatch
) -> None:
    settings, api_key = _settings(
        tmp_path,
        gemini_enabled=True,
        gemini_monthly_request_limit=1,
        openai_enabled=True,
        openai_monthly_request_limit=5,
    )
    monkeypatch.setattr(main, "get_settings", lambda: settings)
    _exhaust(tmp_path, "gemini")

    response, fakes = _chat_with_fakes(api_key, "Please debug this Python function")

    assert response.status_code == 200
    data = response.json()
    assert data["provider"] == "openai"
    assert data["route_reason"] == (
        "Gemini monthly request budget is exhausted; using ChatGPT (OpenAI)."
    )
    assert fakes["openai"].calls == 1
    assert fakes["local"].calls == 0


def test_claude_budget_exhaustion_falls_back_to_chatgpt_without_claiming_review(
    tmp_path, monkeypatch
) -> None:
    settings, api_key = _settings(
        tmp_path,
        anthropic_enabled=True,
        claude_collaboration_enabled=True,
        anthropic_monthly_request_limit=1,
        openai_enabled=True,
        openai_monthly_request_limit=5,
    )
    monkeypatch.setattr(main, "get_settings", lambda: settings)
    _exhaust(tmp_path, "anthropic")

    response, fakes = _chat_with_fakes(api_key, "Please perform a security audit")

    assert response.status_code == 200
    data = response.json()
    assert data["provider"] == "openai"
    assert data["route_reason"] == (
        "Anthropic monthly request budget is exhausted; using ChatGPT (OpenAI) "
        "without claiming a Claude review."
    )
    assert fakes["openai"].calls == 1
    assert fakes["collaborative"].calls == 0
    assert fakes["local"].calls == 0


def test_gemini_budget_exhaustion_without_chatgpt_names_the_local_model(
    tmp_path, monkeypatch
) -> None:
    settings, api_key = _settings(
        tmp_path,
        gemini_enabled=True,
        gemini_monthly_request_limit=1,
    )
    monkeypatch.setattr(main, "get_settings", lambda: settings)
    _exhaust(tmp_path, "gemini")

    response, fakes = _chat_with_fakes(api_key, "Please debug this Python function")

    assert response.status_code == 200
    data = response.json()
    assert data["provider"] == "local"
    assert data["route_reason"] == (
        "Gemini monthly request budget is exhausted; using the local model."
    )
    assert fakes["local"].calls == 1


def test_claude_budget_exhaustion_with_gemini_names_gemini(tmp_path, monkeypatch) -> None:
    settings, api_key = _settings(
        tmp_path,
        anthropic_enabled=True,
        claude_collaboration_enabled=True,
        anthropic_monthly_request_limit=1,
        gemini_enabled=True,
        gemini_monthly_request_limit=5,
    )
    monkeypatch.setattr(main, "get_settings", lambda: settings)
    _exhaust(tmp_path, "anthropic")

    response, fakes = _chat_with_fakes(api_key, "Please perform a security audit")

    assert response.status_code == 200
    data = response.json()
    assert data["provider"] == "gemini"
    assert data["route_reason"] == (
        "Anthropic monthly request budget is exhausted; using Gemini without "
        "claiming a Claude review."
    )
    assert fakes["gemini"].calls == 1


def test_openai_budget_exhaustion_falls_back_to_gemini_with_accurate_reason(
    tmp_path, monkeypatch
) -> None:
    settings, api_key = _settings(
        tmp_path,
        openai_enabled=True,
        openai_monthly_request_limit=1,
        gemini_enabled=True,
        gemini_monthly_request_limit=5,
    )
    monkeypatch.setattr(main, "get_settings", lambda: settings)
    _exhaust(tmp_path, "openai")

    response, fakes = _chat_with_fakes(api_key, "Write a poem about the rain.")

    assert response.status_code == 200
    data = response.json()
    assert data["provider"] == "gemini"
    assert data["route_reason"] == (
        "OpenAI monthly request budget is exhausted; using Gemini instead."
    )
    assert fakes["gemini"].calls == 1


def test_disabled_gemini_falls_back_to_enabled_chatgpt_for_coding(tmp_path, monkeypatch) -> None:
    settings, api_key = _settings(
        tmp_path,
        openai_enabled=True,
        openai_monthly_request_limit=5,
    )
    monkeypatch.setattr(main, "get_settings", lambda: settings)

    response, fakes = _chat_with_fakes(api_key, "Please debug this Python function")

    assert response.status_code == 200
    data = response.json()
    assert data["provider"] == "openai"
    assert data["route_reason"] == (
        "Gemini is unavailable; using the enabled ChatGPT (OpenAI) provider."
    )
    assert fakes["openai"].calls == 1
