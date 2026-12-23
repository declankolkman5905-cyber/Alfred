"""Optional ChatGPT (OpenAI) provider adapter for ALFRED Brain.

The provider calls the OpenAI Chat Completions API over httpx. It is constructed only
when an operator explicitly enables OpenAI and sets a positive monthly request cap.
"""
from typing import Any

import httpx

from alfred_brain.providers.base import ProviderResult


class OpenAIProvider:
    """Call an OpenAI or OpenAI-compatible chat completions endpoint."""

    def __init__(
        self,
        *,
        api_key: str,
        model: str,
        base_url: str = "https://api.openai.com/v1",
        timeout_seconds: float = 60.0,
        client: httpx.AsyncClient | None = None,
    ) -> None:
        self.model = model
        self._api_key = api_key
        self._endpoint = f"{base_url.rstrip('/')}/chat/completions"
        self._client = client or httpx.AsyncClient(timeout=httpx.Timeout(timeout_seconds))

    async def generate_reply(
        self,
        *,
        system_instruction: str,
        history: list[dict[str, Any]],
        user_message: str,
        max_output_tokens: int,
    ) -> ProviderResult:
        messages: list[dict[str, str]] = [
            {"role": "system", "content": system_instruction}
        ]
        for item in history:
            role = item.get("role")
            content = item.get("content")
            if role in {"user", "assistant"} and isinstance(content, str):
                messages.append({"role": role, "content": content})
        messages.append({"role": "user", "content": user_message})

        body: dict[str, Any] = {
            "model": self.model,
            "messages": messages,
            "max_completion_tokens": max_output_tokens,
        }
        # Reasoning models accept a low effort hint; GPT-5 class models do too.
        if self.model.startswith("gpt-5") or self.model.startswith("o"):
            body["reasoning_effort"] = "low"

        response = await self._client.post(
            self._endpoint,
            json=body,
            headers={"Authorization": f"Bearer {self._api_key}"},
        )
        response.raise_for_status()
        payload = response.json()
        choices = payload.get("choices") if isinstance(payload, dict) else None
        first = choices[0] if isinstance(choices, list) and choices else None
        message = first.get("message") if isinstance(first, dict) else None
        content = message.get("content") if isinstance(message, dict) else None

        if isinstance(content, list):
            # Some compatible servers return typed text parts instead of one string.
            text = "".join(
                part.get("text", "")
                for part in content
                if isinstance(part, dict) and isinstance(part.get("text"), str)
            ).strip()
        elif isinstance(content, str):
            text = content.strip()
        else:
            text = ""

        if not text:
            raise RuntimeError("OpenAI returned an empty or invalid response.")
        return ProviderResult(text=text)

    async def aclose(self) -> None:
        """Close the HTTP client owned by this provider."""
        await self._client.aclose()
