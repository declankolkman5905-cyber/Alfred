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
