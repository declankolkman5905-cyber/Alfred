from types import SimpleNamespace

import pytest

from alfred_brain.providers.gemini import GeminiProvider


class FakeInteractions:
    def __init__(self) -> None:
        self.arguments = None

    async def create(self, **kwargs):
        self.arguments = kwargs
        return SimpleNamespace(output_text="Gemini test response")


@pytest.mark.asyncio
async def test_gemini_uses_interactions_api_and_preserves_turn_roles() -> None:
    interactions = FakeInteractions()
    provider = GeminiProvider.__new__(GeminiProvider)
    provider.model = "gemini-helium"
    provider._client = SimpleNamespace(
        aio=SimpleNamespace(interactions=interactions),
    )

    reply = await provider.generate_reply(
        system_instruction="Be helpful.",
        history=[
            {"role": "user", "content": "Hello"},
            {"role": "assistant", "content": "Good morning"},
        ],
        user_message="What did you say?",
        max_output_tokens=500,
    )

    assert reply == "Gemini test response"
    assert interactions.arguments["model"] == "gemini-helium"
    assert interactions.arguments["store"] is False
    assert interactions.arguments["system_instruction"] == "Be helpful."
    assert [step["type"] for step in interactions.arguments["input"]] == [
        "user_input",
        "model_output",
        "user_input",
    ]
