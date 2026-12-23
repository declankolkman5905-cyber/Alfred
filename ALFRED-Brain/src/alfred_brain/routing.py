"""Transparent, cost-aware request routing policy for ALFRED Core."""
import re
from dataclasses import dataclass
from enum import StrEnum


class TaskTier(StrEnum):
    LOCAL = "local"
    GEMINI = "gemini"
    OPENAI = "openai"
    COLLABORATIVE = "collaborative"


@dataclass(frozen=True)
class RouteDecision:
    tier: TaskTier
    reason: str


_COLLABORATIVE_MARKERS = (
    "security audit",
    "threat model",
    "architecture review",
    "production incident",
    "data migration",
    "privacy review",
    "critical bug",
    "race condition",
    "cryptography",
    "authentication design",
    "authorization design",
    "review this entire repository",
    "design the system",
    "penetration test",
)
_GEMINI_MARKERS = (
    "debug",
    "debugging",
    "write code",
    "write a program",
    "refactor",
    "compare",
    "analyze",
    "analyse",
    "research",
    "summarize",
    "summarise",
    "plan a project",
    "explain",
    "step by step",
    "multiple steps",
    "trade-offs",
    "tradeoffs",
    "implement",
    "build me",
    "create a",
    "fix this",
    "review this",
    "design a",
    "programming",
    "code review",
    "code",
    "python",
    "javascript",
    "typescript",
    "function",
    "program",
)
_OPENAI_MARKERS = (
    "poem",
    "story",
    "essay",
    "speech",
    "cover letter",
    "resume",
    "blog post",
    "social post",
    "tagline",
    "caption",
    "headline",
    "rewrite",
    "reword",
    "polish",
    "brainstorm",
    "write a poem",
    "write a story",
    "write an email",
    "write a letter",
    "write a speech",
    "write a blog",
    "draft an email",
    "draft a letter",
    "draft a message",
    "draft a post",
    "draft",
    "write",
)


def _contains_marker(text: str, markers: tuple[str, ...]) -> bool:
    """Match whole words/phrases so short fragments do not trigger false positives."""
    return any(re.search(rf"\b{re.escape(marker)}\b", text) for marker in markers)


def classify_task(message: str) -> RouteDecision:
    """Route simple prompts locally and escalate only when complexity signals appear."""
    normalized = " ".join(message.casefold().split())
    if not normalized:
        return RouteDecision(TaskTier.LOCAL, "Empty input; no model work is needed.")

    if _contains_marker(normalized, _COLLABORATIVE_MARKERS):
        return RouteDecision(
            TaskTier.COLLABORATIVE,
            "The request indicates high-impact engineering, security, or system-level work.",
        )

    word_count = len(normalized.split())
    if len(normalized) > 1_000 or word_count > 100 or normalized.count("?") >= 3:
        return RouteDecision(
            TaskTier.GEMINI,
            "The request is long or contains several questions and benefits from deeper analysis.",
        )

    if _contains_marker(normalized, _GEMINI_MARKERS):
        return RouteDecision(
            TaskTier.GEMINI,
            "The request involves coding, research, comparison, or multi-step reasoning.",
        )

    if _contains_marker(normalized, _OPENAI_MARKERS):
        return RouteDecision(
            TaskTier.OPENAI,
            "The request involves writing, drafting, or creative communication.",
        )

    return RouteDecision(
        TaskTier.LOCAL,
        "A routine request with no strong signal for more expensive model routing.",
    )


def resolve_available_tier(
    decision: RouteDecision,
    *,
    local_available: bool,
    gemini_available: bool,
    claude_available: bool,
    openai_available: bool = False,
) -> RouteDecision:
    """Choose an available route and disclose every downgrade or fallback."""
    if decision.tier is TaskTier.COLLABORATIVE:
        if local_available and claude_available:
            return decision
        if gemini_available:
            return RouteDecision(
                TaskTier.GEMINI,
                "Collaboration is unavailable or disabled; using Gemini without claiming a review from Claude.",
            )
        if openai_available:
            return RouteDecision(
                TaskTier.OPENAI,
                "Collaboration is unavailable or disabled; using ChatGPT (OpenAI) without claiming a review from Claude.",
            )
        if local_available:
            return RouteDecision(
                TaskTier.LOCAL,
                "Cloud providers are unavailable; using the local model only.",
            )
        raise RuntimeError("No AI provider is configured.")

    if decision.tier is TaskTier.GEMINI:
        if gemini_available:
            return decision
        if openai_available:
            return RouteDecision(
                TaskTier.OPENAI,
                "Gemini is unavailable; using the enabled ChatGPT (OpenAI) provider.",
            )
        if local_available:
            return RouteDecision(
                TaskTier.LOCAL,
                "Gemini is unavailable; using the local model without a paid fallback.",
            )
        raise RuntimeError("No AI provider is configured.")

    if decision.tier is TaskTier.OPENAI:
        if openai_available:
            return decision
        if gemini_available:
            return RouteDecision(
                TaskTier.GEMINI,
                "ChatGPT (OpenAI) is unavailable; using Gemini without a paid fallback.",
            )
        if local_available:
            return RouteDecision(
                TaskTier.LOCAL,
                "ChatGPT (OpenAI) is unavailable; using the local model without a paid fallback.",
            )
        raise RuntimeError("No AI provider is configured.")

    if local_available:
        return decision
    if gemini_available:
        return RouteDecision(
            TaskTier.GEMINI,
            "The local model is unavailable; using Gemini as the configured fallback.",
        )
    if openai_available:
        return RouteDecision(
            TaskTier.OPENAI,
            "The local model is unavailable; using ChatGPT (OpenAI) as the configured fallback.",
        )
    raise RuntimeError("No AI provider is configured.")
