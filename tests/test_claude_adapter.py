from types import SimpleNamespace

import pytest

from alfred_brain.providers.base import ProviderResult
from alfred_brain.providers.claude import ClaudeProvider


class FakeMessages:
    def __init__(self) -> None:
        self.arguments = None

    async def create(self, **kwargs):
        self.arguments = kwargs
        return SimpleNamespace(
            content=[
                SimpleNamespace(type="text", text="Claude response"),
                SimpleNamespace(type="tool_use", name="unused"),
            ]
        )


@pytest.mark.asyncio
async def test_claude_uses_async_messages_api_and_preserves_history() -> None:
    messages = FakeMessages()
    provider = ClaudeProvider.__new__(ClaudeProvider)
    provider.model = "claude-test-model"
    provider._client = SimpleNamespace(messages=messages)

    reply = await provider.generate_reply(
        system_instruction="Be helpful.",
        history=[
            {"role": "user", "content": "Hello"},
            {"role": "assistant", "content": "Good morning"},
        ],
        user_message="What did you say?",
        max_output_tokens=500,
    )

    assert isinstance(reply, ProviderResult)
    assert reply.text == "Claude response"
    assert reply.provider_data is None
    assert messages.arguments["model"] == "claude-test-model"
    assert messages.arguments["max_tokens"] == 500
    assert messages.arguments["system"] == "Be helpful."
    assert [message["role"] for message in messages.arguments["messages"]] == [
        "user",
        "assistant",
        "user",
    ]
    assert messages.arguments["messages"][-1]["content"] == "What did you say?"


@pytest.mark.asyncio
async def test_claude_rejects_empty_text_response() -> None:
    provider = ClaudeProvider.__new__(ClaudeProvider)
    provider.model = "claude-test-model"

    async def empty_response(**kwargs):
        return SimpleNamespace(content=[SimpleNamespace(type="tool_use")])

    provider._client = SimpleNamespace(
        messages=SimpleNamespace(create=empty_response)
    )

    with pytest.raises(RuntimeError, match="empty response"):
        await provider.generate_reply(
            system_instruction="Be helpful.",
            history=[],
            user_message="Hello",
            max_output_tokens=100,
        )
