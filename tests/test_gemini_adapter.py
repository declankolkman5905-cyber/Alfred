from types import SimpleNamespace

import pytest

from alfred_brain.providers.base import ProviderResult
from alfred_brain.providers.gemini import GeminiProvider


class FakeInteractions:
    def __init__(self) -> None:
        self.arguments = None
        self.steps = [
            {"type": "thought", "signature": "opaque-signature"},
            {"type": "model_output", "content": [{"type": "text", "text": "Gemini test response"}]},
        ]

    async def create(self, **kwargs):
        self.arguments = kwargs
        return SimpleNamespace(
            output_text="Gemini test response",
            steps=self.steps,
        )


@pytest.mark.asyncio
async def test_gemini_uses_interactions_api_and_preserves_turn_roles() -> None:
    interactions = FakeInteractions()
    provider = GeminiProvider.__new__(GeminiProvider)
    provider.model = "gemini-helium"
    provider._client = SimpleNamespace(
        aio=SimpleNamespace(interactions=interactions, aclose=lambda: None),
        close=lambda: None,
    )

    result = await provider.generate_reply(
        system_instruction="Be helpful.",
        history=[
            {"role": "user", "content": "Hello"},
            {"role": "assistant", "content": "Good morning"},
        ],
        user_message="What did you say?",
        max_output_tokens=500,
    )

    assert isinstance(result, ProviderResult)
    assert result.text == "Gemini test response"
    assert interactions.arguments["model"] == "gemini-helium"
    assert interactions.arguments["store"] is False
    assert interactions.arguments["system_instruction"] == "Be helpful."
    assert interactions.arguments["generation_config"] == {
        "max_output_tokens": 500,
        "thinking_level": "low",
    }
    assert [step["type"] for step in interactions.arguments["input"]] == [
        "user_input",
        "model_output",
        "user_input",
    ]
    assert result.provider_data == {
        "gemini_interaction_steps": interactions.steps,
    }


@pytest.mark.asyncio
async def test_gemini_replays_full_prior_steps_without_rewriting_signatures() -> None:
    interactions = FakeInteractions()
    provider = GeminiProvider.__new__(GeminiProvider)
    provider.model = "gemini-helium"
    provider._client = SimpleNamespace(
        aio=SimpleNamespace(interactions=interactions, aclose=lambda: None),
        close=lambda: None,
    )
    prior_steps = [
        {"type": "thought", "signature": "keep-exact-signature"},
        {"type": "model_output", "content": [{"type": "text", "text": "Earlier answer"}]},
    ]

    await provider.generate_reply(
        system_instruction="Be helpful.",
        history=[
            {"role": "user", "content": "Earlier question"},
            {
                "role": "assistant",
                "content": "Earlier answer",
                "provider_data": {"gemini_interaction_steps": prior_steps},
            },
        ],
        user_message="Continue",
        max_output_tokens=500,
    )

    assert interactions.arguments["input"] == [
        {"type": "user_input", "content": [{"type": "text", "text": "Earlier question"}]},
        *prior_steps,
        {"type": "user_input", "content": [{"type": "text", "text": "Continue"}]},
    ]


@pytest.mark.asyncio
async def test_gemini_falls_back_to_text_for_non_gemini_history() -> None:
    interactions = FakeInteractions()
    provider = GeminiProvider.__new__(GeminiProvider)
    provider.model = "gemini-helium"
    provider._client = SimpleNamespace(
        aio=SimpleNamespace(interactions=interactions, aclose=lambda: None),
        close=lambda: None,
    )

    await provider.generate_reply(
        system_instruction="Be helpful.",
        history=[
            {"role": "user", "content": "Question"},
            {"role": "assistant", "content": "Answer from Claude"},
        ],
        user_message="Next question",
        max_output_tokens=500,
    )

    assert interactions.arguments["input"][1] == {
        "type": "model_output",
        "content": [{"type": "text", "text": "Answer from Claude"}],
    }
