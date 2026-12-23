"""Gemini provider adapter using Google's stateless Interactions API."""

from typing import Any

from google import genai
from google.genai import types

from alfred_brain.providers.base import ProviderResult


def _serialize_step(step: Any) -> dict[str, Any]:
    """Serialize an SDK step without dropping thought signatures or annotations."""
    if isinstance(step, dict):
        return step
    model_dump = getattr(step, "model_dump", None)
    if callable(model_dump):
        return model_dump(mode="json", by_alias=True)
    raise TypeError("Gemini returned a step that cannot be serialized safely.")


class GeminiProvider:
    def __init__(self, *, api_key: str, model: str) -> None:
        self.model = model
        self._client = genai.Client(
            api_key=api_key,
            http_options=types.HttpOptions(
                timeout=60_000,
                retry_options=types.HttpRetryOptions(attempts=1),
            ),
        )

    async def generate_reply(
        self,
        *,
        system_instruction: str,
        history: list[dict[str, Any]],
        user_message: str,
        max_output_tokens: int,
    ) -> ProviderResult:
        interaction_input: list[dict[str, Any]] = []
        for item in history:
            if item["role"] == "user":
                interaction_input.append(
                    {
                        "type": "user_input",
                        "content": [{"type": "text", "text": item["content"]}],
                    }
                )
                continue

            provider_data = item.get("provider_data") or {}
            prior_steps = provider_data.get("gemini_interaction_steps")
            if prior_steps:
                # Replay original steps, including thought signatures and metadata.
                interaction_input.extend(prior_steps)
            else:
                # Legacy and cross-provider turns have only visible assistant text.
                interaction_input.append(
                    {
                        "type": "model_output",
                        "content": [{"type": "text", "text": item["content"]}],
                    }
                )

        interaction_input.append(
            {
                "type": "user_input",
                "content": [{"type": "text", "text": user_message}],
            }
        )
        interaction = await self._client.aio.interactions.create(
            model=self.model,
            input=interaction_input,
            system_instruction=system_instruction,
            store=False,
            generation_config={
                "max_output_tokens": max_output_tokens,
                "thinking_level": "low",
            },
            automatic_continuation=False,
        )
        reply = (interaction.output_text or "").strip()
        if not reply:
            raise RuntimeError("Gemini returned an empty response.")

        steps = getattr(interaction, "steps", None) or []
        provider_data = (
            {"gemini_interaction_steps": [_serialize_step(step) for step in steps]}
            if steps
            else None
        )
        return ProviderResult(text=reply, provider_data=provider_data)

    async def aclose(self) -> None:
        """Release both async and sync HTTP resources owned by the SDK client."""
        await self._client.aio.aclose()
        self._client.close()
