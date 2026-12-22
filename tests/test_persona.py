"""Tests for user-controlled ALFRED persona settings."""
import pytest
from pydantic import ValidationError

from alfred_brain.main import build_system_instruction
from alfred_brain.schemas import ChatRequest, PersonaPreferences


def test_persona_defaults_are_moderately_sarcastic_and_quirky() -> None:
    settings = PersonaPreferences()
    assert settings.sarcasm == 3
    assert settings.chaos == 2


@pytest.mark.parametrize("field", ["sarcasm", "chaos"])
@pytest.mark.parametrize("value", [-1, 6])
def test_persona_levels_are_bounded(field: str, value: int) -> None:
    with pytest.raises(ValidationError):
        PersonaPreferences(**{field: value})


def test_chat_request_accepts_explicit_persona_levels() -> None:
    request = ChatRequest(
        user_id="test-user",
        conversation_id="test-session",
        message="Hello ALFRED",
        persona={"sarcasm": 5, "chaos": 4},
    )
    assert request.persona.sarcasm == 5
    assert request.persona.chaos == 4


def test_persona_changes_style_but_preserves_serious_topic_guardrails() -> None:
    prompt = build_system_instruction(PersonaPreferences(sarcasm=5, chaos=5))
    assert "Maximum comedic menace" in prompt
    assert "Full theatrical chaos" in prompt
    assert "Always drop sarcasm and chaos" in prompt
    assert "health, safety, grief" in prompt
    assert "style only; never permissions" in prompt
