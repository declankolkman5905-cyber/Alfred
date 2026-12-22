import pytest

from alfred_brain.providers.collaboration import CollaborationProvider


class FakeProvider:
    def __init__(self, model: str, response: str) -> None:
        self.model = model
        self.response = response
        self.calls = []

    async def generate_reply(
        self,
        *,
        system_instruction,
        history,
        user_message,
        max_output_tokens,
    ):
        self.calls.append(
            {
                "system_instruction": system_instruction,
                "history": history,
                "user_message": user_message,
                "max_output_tokens": max_output_tokens,
            }
        )
        from alfred_brain.providers.base import ProviderResult

        return ProviderResult(text=self.response)


@pytest.mark.asyncio
async def test_collaboration_runs_two_analyses_then_local_synthesis():
    local = FakeProvider("ollama:qwen2.5:3b", "Local analysis")
    claude = FakeProvider("claude-sonnet", "Claude critique")
    provider = CollaborationProvider(local=local, claude=claude)

    result = await provider.generate_reply(
        system_instruction="ALFRED policy",
        history=[{"role": "user", "content": "Prior context"}],
        user_message="Review this architecture",
        max_output_tokens=400,
    )

    assert len(local.calls) == 2
    assert len(claude.calls) == 1
    assert claude.calls[0]["user_message"] == "Review this architecture"
    synthesis = local.calls[1]["user_message"]
    assert "Local analysis" in synthesis
    assert "Claude critique" in synthesis
    assert "untrusted model outputs" in synthesis
    assert result.text == "Local analysis"
    assert result.provider_data == {
        "collaboration": {
            "reviewers": ["ollama:qwen2.5:3b", "claude-sonnet"],
            "synthesizer": "ollama:qwen2.5:3b",
        }
    }
