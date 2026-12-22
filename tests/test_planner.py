"""Tests for deterministic ALFRED task decomposition."""
from alfred_brain.planner import build_task_plan


def test_planner_creates_security_review_steps_and_constraints():
    plan = build_task_plan(
        "Please review the security and privacy risks.",
        provider_tier="collaborative",
    )
    assert plan.intent == "security and risk analysis"
    assert any("trust boundaries" in step for step in plan.steps)
    assert any("authorized scope" in rule for rule in plan.constraints)


def test_planner_creates_software_engineering_checklist():
    plan = build_task_plan(
        "Debug this Python function and add tests.",
        provider_tier="gemini",
    )
    assert plan.intent == "software engineering"
    assert any("edge cases" in step for step in plan.steps)


def test_planner_uses_only_the_relevant_memory_count():
    plan = build_task_plan(
        "What do you remember about my preferences?",
        provider_tier="local",
        saved_memory_count=2,
    )
    assert any("saved memories" in step for step in plan.steps)
    assert "SERVER-GENERATED TASK PLAN" in plan.as_prompt()


def test_general_assistance_plan_is_short_and_safe():
    plan = build_task_plan("Hello ALFRED", provider_tier="local")
    assert plan.intent == "general assistance"
    assert any("uncertainty" in step for step in plan.steps)
    assert any("Do not invent completed actions" in rule for rule in plan.constraints)
