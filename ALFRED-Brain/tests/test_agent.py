"""Tests for ALFRED's bounded agent loop."""
import pytest

from alfred_brain.agent import AgentBudgetExceeded, AgentEngine
from alfred_brain.providers.base import ProviderResult


class SequencedProvider:
    model = "test-agent-model"

    def __init__(self, responses):
        self.responses = list(responses)
        self.calls = []

    async def generate_reply(
        self,
        *,
        system_instruction,
        history,
        user_message,
        max_output_tokens,
    ):
        self.calls.append({
            "system_instruction": system_instruction,
            "history": list(history),
            "user_message": user_message,
            "max_output_tokens": max_output_tokens,
        })
        response = self.responses.pop(0)
        return response

    async def aclose(self):
        return None


@pytest.mark.asyncio
async def test_agent_executes_calculator_then_returns_final_answer():
    provider = SequencedProvider([
        ProviderResult(
            text='<alfred_tool_call>{"name":"calculator","arguments":{"expression":"6 * 7"}}</alfred_tool_call>'
        ),
        ProviderResult(text="The calculation is 42."),
    ])
    engine = AgentEngine(max_tool_calls=2)

    result = await engine.generate_reply(
        provider,
        system_instruction="You are ALFRED.",
        history=[],
        user_message="What is 6 times 7?",
        max_output_tokens=300,
    )

    assert result.text == "The calculation is 42."
    assert len(provider.calls) == 2
    assert "calculator" in provider.calls[0]["system_instruction"]
    assert '"result":"42"' in provider.calls[1]["user_message"]
    assert result.provider_data == {
        "agent": {"tool_calls": [{"tool": "calculator", "status": "completed"}]}
    }


@pytest.mark.asyncio
async def test_agent_can_search_only_passed_saved_memories():
    provider = SequencedProvider([
        ProviderResult(
            text='<alfred_tool_call>{"name":"search_memory","arguments":{"query":"technical summaries"}}</alfred_tool_call>'
        ),
        ProviderResult(text="You prefer concise technical summaries."),
    ])
    result = await AgentEngine().generate_reply(
        provider,
        system_instruction="You are ALFRED.",
        history=[],
        user_message="How should you format technical answers?",
        max_output_tokens=300,
        memory_items=[
            {"content": "The user prefers concise technical summaries."},
            {"content": "The user likes hiking."},
        ],
    )
    assert result.text == "You prefer concise technical summaries."
    assert "concise technical summaries" in provider.calls[1]["user_message"]
    assert "hiking" not in provider.calls[1]["user_message"]


@pytest.mark.asyncio
async def test_agent_stops_after_configured_tool_call_limit():
    call = '<alfred_tool_call>{"name":"calculator","arguments":{"expression":"2 + 2"}}</alfred_tool_call>'
    provider = SequencedProvider([
        ProviderResult(text=call),
        ProviderResult(text=call),
        ProviderResult(text=call),
    ])
    result = await AgentEngine(max_tool_calls=2).generate_reply(
        provider,
        system_instruction="Policy",
        history=[],
        user_message="Calculate this",
        max_output_tokens=100,
    )
    assert len(provider.calls) == 3
    assert "tool-call limit" in result.text
    assert result.provider_data["agent"]["limit_reached"] is True


@pytest.mark.asyncio
async def test_agent_reserves_each_additional_cloud_call_before_calling_provider():
    provider = SequencedProvider([
        ProviderResult(
            text='<alfred_tool_call>{"name":"calculator","arguments":{"expression":"10 / 2"}}</alfred_tool_call>'
        ),
        ProviderResult(text="5"),
    ])
    reservations = []

    async def reserve():
        reservations.append("reserved")

    await AgentEngine().generate_reply(
        provider,
        system_instruction="Policy",
        history=[],
        user_message="Calculate 10 / 2",
        max_output_tokens=100,
        reserve_extra_call=reserve,
    )
    assert reservations == ["reserved"]
    assert len(provider.calls) == 2


@pytest.mark.asyncio
async def test_agent_does_not_make_additional_call_after_budget_is_exhausted():
    provider = SequencedProvider([
        ProviderResult(
            text='<alfred_tool_call>{"name":"calculator","arguments":{"expression":"10 / 2"}}</alfred_tool_call>'
        ),
    ])

    async def reserve():
        raise AgentBudgetExceeded("Gemini monthly request limit reached")

    with pytest.raises(AgentBudgetExceeded):
        await AgentEngine().generate_reply(
            provider,
            system_instruction="Policy",
            history=[],
            user_message="Calculate 10 / 2",
            max_output_tokens=100,
            reserve_extra_call=reserve,
        )
    assert len(provider.calls) == 1


@pytest.mark.asyncio
async def test_agent_normalizes_legacy_string_provider_responses():
    provider = SequencedProvider(["A normal answer."])
    result = await AgentEngine().generate_reply(
        provider,
        system_instruction="Policy",
        history=[],
        user_message="Hello",
        max_output_tokens=100,
    )
    assert result.text == "A normal answer."
