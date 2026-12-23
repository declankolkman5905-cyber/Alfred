from alfred_brain.routing import (
    RouteDecision,
    TaskTier,
    classify_task,
    resolve_available_tier,
)


def test_short_greeting_uses_local_tier():
    assert classify_task("Hello Alfred").tier is TaskTier.LOCAL


def test_coding_request_uses_gemini():
    assert classify_task("Please debug this Python function").tier is TaskTier.GEMINI


def test_security_audit_uses_collaboration():
    assert classify_task("Please perform a security audit").tier is TaskTier.COLLABORATIVE


def test_long_request_escalates_to_gemini():
    assert classify_task("x" * 1801).tier is TaskTier.GEMINI


def test_collaboration_does_not_claim_two_models_when_claude_missing():
    decision = RouteDecision(TaskTier.COLLABORATIVE, "complex")
    resolved = resolve_available_tier(
        decision,
        local_available=True,
        gemini_available=True,
        claude_available=False,
    )
    assert resolved.tier is TaskTier.GEMINI
    assert "without claiming a review" in resolved.reason


def test_no_paid_silent_fallback_when_gemini_missing():
    decision = RouteDecision(TaskTier.GEMINI, "coding")
    resolved = resolve_available_tier(
        decision,
        local_available=True,
        gemini_available=False,
        claude_available=True,
    )
    assert resolved.tier is TaskTier.LOCAL
    assert "without a paid fallback" in resolved.reason


def test_short_factual_question_stays_local():
    assert classify_task("What is the capital of France?").tier is TaskTier.LOCAL


def test_explanation_request_escalates_to_gemini():
    assert classify_task("Explain how DNS resolution works").tier is TaskTier.GEMINI


def test_substring_fragment_does_not_trigger_collaboration():
    assert classify_task("This is a quick question about history").tier is TaskTier.LOCAL


def test_creative_writing_request_uses_openai_tier():
    assert classify_task("Write a poem about the rain").tier is TaskTier.OPENAI
    assert classify_task("Draft an email to my manager").tier is TaskTier.OPENAI


def test_coding_request_still_prefers_gemini_over_openai():
    assert classify_task("Write a Python function to sort a list").tier is TaskTier.GEMINI


def test_missing_creative_provider_falls_back_honestly():
    decision = RouteDecision(TaskTier.OPENAI, "writing")
    with_gemini = resolve_available_tier(
        decision,
        local_available=True,
        gemini_available=True,
        claude_available=False,
        openai_available=False,
    )
    assert with_gemini.tier is TaskTier.GEMINI
    assert "ChatGPT (OpenAI) is unavailable" in with_gemini.reason

    local_only = resolve_available_tier(
        decision,
        local_available=True,
        gemini_available=False,
        claude_available=False,
        openai_available=False,
    )
    assert local_only.tier is TaskTier.LOCAL
    assert "without a paid fallback" in local_only.reason


def test_openai_can_take_gemini_and_collaboration_fallbacks_when_enabled():
    gemini_missing = resolve_available_tier(
        RouteDecision(TaskTier.GEMINI, "coding"),
        local_available=True,
        gemini_available=False,
        claude_available=False,
        openai_available=True,
    )
    assert gemini_missing.tier is TaskTier.OPENAI
    assert "ChatGPT (OpenAI)" in gemini_missing.reason
    assert "local" not in gemini_missing.reason.lower()

    collaboration_missing = resolve_available_tier(
        RouteDecision(TaskTier.COLLABORATIVE, "security"),
        local_available=True,
        gemini_available=False,
        claude_available=False,
        openai_available=True,
    )
    assert collaboration_missing.tier is TaskTier.OPENAI
    assert "ChatGPT (OpenAI)" in collaboration_missing.reason
    assert "without claiming a review" in collaboration_missing.reason
    assert "local" not in collaboration_missing.reason.lower()
