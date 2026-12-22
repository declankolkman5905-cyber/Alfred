"""Deterministic task routing policy for ALFRED Core.

This module chooses a cost-aware route; it does not pretend to be a language model.
Provider execution is handled by the service layer.
"""
from dataclasses import dataclass
from enum import StrEnum


class TaskTier(StrEnum):
    LOCAL = "local"
    GEMINI = "gemini"
    COLLABORATIVE = "collaborative"


@dataclass(frozen=True)
class RouteDecision:
    tier: TaskTier
    reason: str


# Explicitly complex/high-stakes work should receive independent model review.
_COLLABORATIVE_MARKERS = (
    "security audit", "threat model", "architecture review", "production incident",
    "data migration", "privacy review", "critical bug", "race condition",
    "cryptography", "authentication design", "authorization design",
    "review this entire repository", "design the system",
)
_GEMINI_MARKERS = (
    "debug", "debugging", "write code", "refactor", "compare", "analyze",
    "analyse", "research", "summarize this", "summarise this", "plan a project",
    "explain in detail", "multiple steps", "trade-offs", "tradeoffs",
)
_LOCAL_MARKERS = (
    "hello", "hi", "hey", "thanks", "thank you", "good morning",
    "good afternoon", "good evening", "what time", "convert ",
)


def classify_task(message: str) -> RouteDecision:
    """Classify a request conservatively, using transparent rules rather than keywords alone."""
    normalized = " ".join(message.casefold().split())
    if not normalized:
        return RouteDecision(TaskTier.LOCAL, "Empty input; no model work is needed.")

    if any(marker in normalized for marker in _COLLABORATIVE_MARKERS):
        return RouteDecision(
            TaskTier.COLLABORATIVE,
            "The request indicates high-impact engineering, security, or system-level work.",
        )

    if len(normalized) > 1800 or normalized.count("?") >= 4:
        return RouteDecision(
            TaskTier.GEMINI,
            "The request is long or contains several questions and benefits from a capable model.",
        )

    if any(marker in normalized for marker in _GEMINI_MARKERS):
        return RouteDecision(
            TaskTier.GEMINI,
            "The request involves analysis, coding, research, or multi-step planning.",
        )

    if any(marker in normalized for marker in _LOCAL_MARKERS) and len(normalized) < 240:
        return RouteDecision(TaskTier.LOCAL, "A short conversational or deterministic request.")

    # Default to the local tier to avoid spending API credits on routine prompts.
    return RouteDecision(
        TaskTier.LOCAL,
        "No complexity signal was detected; use the local tier and escalate if needed.",
    )


def resolve_available_tier(
    decision: RouteDecision,
    *,
    local_available: bool,
    gemini_available: bool,
    claude_available: bool,
) -> RouteDecision:
    """Choose a safe available route without silently invoking a paid fallback."""
    if decision.tier is TaskTier.COLLABORATIVE:
        if local_available and claude_available:
            return decision
        if gemini_available:
            return RouteDecision(
                TaskTier.GEMINI,
                "Collaborative providers are unavailable; using Gemini without claiming a review.",
            )
        if local_available:
            return RouteDecision(
                TaskTier.LOCAL,
                "Paid providers are unavailable; using the local model only.",
            )
        raise RuntimeError("No AI provider is configured.")

    if decision.tier is TaskTier.GEMINI:
        if gemini_available:
            return decision
        if local_available:
            return RouteDecision(
                TaskTier.LOCAL,
                "Gemini is unavailable; using the local model without a paid fallback.",
            )
        raise RuntimeError("No AI provider is configured.")

    if local_available:
        return decision
    if gemini_available:
        return RouteDecision(
            TaskTier.GEMINI,
            "The local model is unavailable; using Gemini as the configured fallback.",
        )
    raise RuntimeError("No AI provider is configured.")
