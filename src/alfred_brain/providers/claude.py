"""Claude provider adapter using Anthropic's official async Python SDK."""

from typing import Any

from anthropic import AsyncAnthropic

from alfred_brain.providers.base import ProviderResult


class ClaudeProvider:
    def __init__(self, *, api_key: str, model: str) -> None:
        self.model = model
        self._client = AsyncAnthropic(
            api_key=api_key,
            timeout=60.0,
            max_retries=1,
            default_headers={"anthropic-version": "2026-10-21"},
        )

    async def generate_reply(
        self,
        *,
        system_instruction: str,
        history: list[dict[str, Any]],
        user_message: str,
        max_output_tokens: int,
    ) -> ProviderResult:
        messages = [
            {"role": item["role"], "content": item["content"]}
            for item in history
        ]
        messages.append({"role": "user", "content": user_message})

        response = await self._client.messages.create(
            model=self.model,
            max_tokens=max_output_tokens,
            system=system_instruction,
            messages=messages,
        )
        text_parts = [
            block.text
            for block in response.content
            if getattr(block, "type", None) == "text"
        ]
        reply = "\n".join(text_parts).strip()
        if not reply:
            raise RuntimeError("Claude returned an empty response.")
        return ProviderResult(text=reply)

    async def aclose(self) -> None:
        """Release the asynchronous HTTP client during application shutdown."""
        await self._client.close()
