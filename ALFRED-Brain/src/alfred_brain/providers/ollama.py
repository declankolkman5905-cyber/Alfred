"""Local Ollama provider for ALFRED's private, low-cost inference tier."""
from typing import Any

import httpx

from alfred_brain.providers.base import ProviderResult


class OllamaProvider:
    """Call an Ollama server on the configured local network endpoint."""

    def __init__(
        self,
        *,
        base_url: str,
        model: str,
        timeout_seconds: float = 120.0,
        client: httpx.AsyncClient | None = None,
    ) -> None:
        self.model = model
        self._client = client or httpx.AsyncClient(
            base_url=base_url.rstrip("/"),
            timeout=httpx.Timeout(timeout_seconds),
        )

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

        response = await self._client.post(
            "/api/chat",
            json={
                "model": self.model,
                "messages": messages,
                "stream": False,
                "options": {"num_predict": max_output_tokens},
            },
        )
        response.raise_for_status()
        payload = response.json()
        message = payload.get("message") if isinstance(payload, dict) else None
        text = message.get("content", "").strip() if isinstance(message, dict) else ""
        if not text:
            raise RuntimeError("Ollama returned an empty or invalid response.")
        return ProviderResult(text=text)

    async def is_ready(self) -> bool:
        """Return whether Ollama responds and the configured model is installed."""
        try:
            response = await self._client.get("/api/tags")
            response.raise_for_status()
            payload = response.json()
        except (httpx.HTTPError, ValueError):
            return False

        models = payload.get("models", []) if isinstance(payload, dict) else []
        if not isinstance(models, list):
            return False
        return any(
            isinstance(item, dict)
            and self.model in {item.get("name"), item.get("model")}
            for item in models
        )

    async def aclose(self) -> None:
        """Close the HTTP client owned by this provider."""
        await self._client.aclose()
