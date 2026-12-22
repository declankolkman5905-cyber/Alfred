import json

import httpx
import pytest

from alfred_brain.providers.ollama import OllamaProvider


@pytest.mark.asyncio
async def test_ollama_sends_system_history_and_current_message():
    captured = {}

    def handler(request: httpx.Request) -> httpx.Response:
        captured["url"] = str(request.url)
        captured["payload"] = json.loads(request.content)
        return httpx.Response(200, json={"message": {"content": "Hello from local ALFRED"}})

    client = httpx.AsyncClient(
        transport=httpx.MockTransport(handler),
        base_url="http://ollama.test",
    )
    provider = OllamaProvider(
        base_url="http://ollama.test",
        model="qwen2.5:3b",
        client=client,
    )

    result = await provider.generate_reply(
        system_instruction="You are ALFRED.",
        history=[{"role": "user", "content": "Earlier question"}],
        user_message="Current question",
        max_output_tokens=300,
    )

    assert result.text == "Hello from local ALFRED"
    assert captured["url"].endswith("/api/chat")
    assert captured["payload"]["model"] == "qwen2.5:3b"
    assert captured["payload"]["stream"] is False
    assert captured["payload"]["options"]["num_predict"] == 300
    assert captured["payload"]["messages"] == [
        {"role": "system", "content": "You are ALFRED."},
        {"role": "user", "content": "Earlier question"},
        {"role": "user", "content": "Current question"},
    ]
    await provider.aclose()


@pytest.mark.asyncio
async def test_ollama_rejects_empty_response():
    client = httpx.AsyncClient(
        transport=httpx.MockTransport(
            lambda request: httpx.Response(200, json={"message": {"content": " "}})
        ),
        base_url="http://ollama.test",
    )
    provider = OllamaProvider(
        base_url="http://ollama.test",
        model="qwen2.5:3b",
        client=client,
    )

    with pytest.raises(RuntimeError, match="empty or invalid"):
        await provider.generate_reply(
            system_instruction="System",
            history=[],
            user_message="Question",
            max_output_tokens=50,
        )
    await provider.aclose()



@pytest.mark.asyncio
async def test_ollama_readiness_requires_configured_model_to_be_installed():
    client = httpx.AsyncClient(
        transport=httpx.MockTransport(
            lambda request: httpx.Response(
                200,
                json={"models": [{"name": "qwen2.5:3b"}, {"name": "llama3:8b"}]},
            )
        ),
        base_url="http://ollama.test",
    )
    provider = OllamaProvider(
        base_url="http://ollama.test",
        model="qwen2.5:3b",
        client=client,
    )

    assert await provider.is_ready() is True
    await provider.aclose()


@pytest.mark.asyncio
async def test_ollama_readiness_is_false_when_model_is_missing():
    client = httpx.AsyncClient(
        transport=httpx.MockTransport(
            lambda request: httpx.Response(
                200,
                json={"models": [{"name": "llama3:8b"}]},
            )
        ),
        base_url="http://ollama.test",
    )
    provider = OllamaProvider(
        base_url="http://ollama.test",
        model="qwen2.5:3b",
        client=client,
    )

    assert await provider.is_ready() is False
    await provider.aclose()


@pytest.mark.asyncio
async def test_ollama_readiness_is_false_when_service_is_unavailable():
    client = httpx.AsyncClient(
        transport=httpx.MockTransport(
            lambda request: httpx.Response(503, json={"error": "not ready"})
        ),
        base_url="http://ollama.test",
    )
    provider = OllamaProvider(
        base_url="http://ollama.test",
        model="qwen2.5:3b",
        client=client,
    )

    assert await provider.is_ready() is False
    await provider.aclose()
