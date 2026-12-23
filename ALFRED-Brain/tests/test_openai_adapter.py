import json

import httpx
import pytest

from alfred_brain.providers.openai import OpenAIProvider


def _provider(handler, model: str = "gpt-5.4-mini") -> OpenAIProvider:
    client = httpx.AsyncClient(transport=httpx.MockTransport(handler))
    return OpenAIProvider(
        api_key="test-openai-key",
        model=model,
        base_url="https://api.openai.test/v1",
        client=client,
    )


@pytest.mark.asyncio
async def test_openai_sends_system_history_and_current_message() -> None:
    captured = {}

    def handler(request: httpx.Request) -> httpx.Response:
        captured["url"] = str(request.url)
        captured["authorization"] = request.headers.get("authorization")
        captured["payload"] = json.loads(request.content)
        return httpx.Response(
            200,
            json={"choices": [{"message": {"role": "assistant", "content": " Hello from ChatGPT "}}]},
        )

    provider = _provider(handler)
    result = await provider.generate_reply(
        system_instruction="You are ALFRED.",
        history=[
            {"role": "user", "content": "Earlier question"},
            {"role": "assistant", "content": "Earlier answer"},
            {"role": "system", "content": "ignored history role"},
        ],
        user_message="Current question",
        max_output_tokens=300,
    )

    assert result.text == "Hello from ChatGPT"
    assert captured["url"] == "https://api.openai.test/v1/chat/completions"
    assert captured["authorization"] == "Bearer test-openai-key"
    assert captured["payload"]["model"] == "gpt-5.4-mini"
    assert captured["payload"]["max_completion_tokens"] == 300
    assert captured["payload"]["reasoning_effort"] == "low"
    assert captured["payload"]["messages"] == [
        {"role": "system", "content": "You are ALFRED."},
        {"role": "user", "content": "Earlier question"},
        {"role": "assistant", "content": "Earlier answer"},
        {"role": "user", "content": "Current question"},
    ]
    await provider.aclose()


@pytest.mark.asyncio
async def test_openai_non_reasoning_model_omits_reasoning_effort() -> None:
    captured = {}

    def handler(request: httpx.Request) -> httpx.Response:
        captured["payload"] = json.loads(request.content)
        return httpx.Response(
            200,
            json={"choices": [{"message": {"content": "Done"}}]},
        )

    provider = _provider(handler, model="gpt-4o-mini")
    result = await provider.generate_reply(
        system_instruction="System",
        history=[],
        user_message="Question",
        max_output_tokens=120,
    )

    assert result.text == "Done"
    assert "reasoning_effort" not in captured["payload"]
    await provider.aclose()


@pytest.mark.asyncio
async def test_openai_accepts_content_part_lists() -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(
            200,
            json={
                "choices": [
                    {"message": {"content": [{"type": "text", "text": "Part one. "}, {"text": "Part two."}]}}
                ]
            },
        )

    provider = _provider(handler)
    result = await provider.generate_reply(
        system_instruction="System",
        history=[],
        user_message="Question",
        max_output_tokens=120,
    )

    assert result.text == "Part one. Part two."
    await provider.aclose()


@pytest.mark.asyncio
async def test_openai_rejects_empty_response() -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(200, json={"choices": [{"message": {"content": "   "}}]})

    provider = _provider(handler)
    with pytest.raises(RuntimeError, match="empty or invalid"):
        await provider.generate_reply(
            system_instruction="System",
            history=[],
            user_message="Question",
            max_output_tokens=120,
        )
    await provider.aclose()


@pytest.mark.asyncio
async def test_openai_raises_on_http_error() -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(401, json={"error": {"message": "bad key"}})

    provider = _provider(handler)
    with pytest.raises(httpx.HTTPStatusError):
        await provider.generate_reply(
            system_instruction="System",
            history=[],
            user_message="Question",
            max_output_tokens=120,
        )
    await provider.aclose()
