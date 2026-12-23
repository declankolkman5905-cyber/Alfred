"""Optional in-process llama.cpp backend for CPU-only local inference."""
import asyncio
from pathlib import Path
import threading
from typing import Any

from alfred_brain.providers.base import ProviderResult


class LlamaCppProvider:
    """Run a GGUF model locally through llama-cpp-python without a cloud API."""

    def __init__(
        self,
        *,
        model_path: str,
        n_ctx: int = 4096,
        n_threads: int = 4,
        model: Any | None = None,
    ) -> None:
        resolved_path = str(Path(model_path).expanduser())
        self.model_path = resolved_path
        self.model = Path(resolved_path).name
        self._lock = threading.Lock()
        self._closed = False

        if model is not None:
            self._model = model
        else:
            if not Path(resolved_path).is_file():
                raise FileNotFoundError(
                    f"The configured GGUF model file was not found: {resolved_path}"
                )
            try:
                from llama_cpp import Llama
            except ImportError:
                raise RuntimeError(
                    "The llama-cpp-python extra is required for LOCAL_PROVIDER_BACKEND=llama_cpp."
                ) from None

            self._model = Llama(
                model_path=model_path,
                n_ctx=n_ctx,
                n_threads=n_threads,
                n_gpu_layers=0,
                verbose=False,
            )

    def _generate_sync(
        self,
        *,
        messages: list[dict[str, str]],
        max_output_tokens: int,
    ) -> str:
        """Serialize access to the native model; one model instance handles one request."""
        with self._lock:
            if self._closed:
                raise RuntimeError("The local llama.cpp model has been closed.")
            response = self._model.create_chat_completion(
                messages=messages,
                max_tokens=max_output_tokens,
                temperature=0.2,
            )

        choices = response.get("choices", []) if isinstance(response, dict) else []
        first = choices[0] if choices else {}
        message = first.get("message", {}) if isinstance(first, dict) else {}
        reply = message.get("content", "").strip() if isinstance(message, dict) else ""
        if not reply:
            raise RuntimeError("llama.cpp returned an empty or invalid response.")
        return reply

    async def generate_reply(
        self,
        *,
        system_instruction: str,
        history: list[dict[str, Any]],
        user_message: str,
        max_output_tokens: int,
    ) -> ProviderResult:
        """Run blocking native inference away from the ASGI event loop."""
        messages: list[dict[str, str]] = [
            {"role": "system", "content": system_instruction}
        ]
        for item in history:
            role = item.get("role")
            content = item.get("content")
            if role in {"user", "assistant"} and isinstance(content, str):
                messages.append({"role": role, "content": content})
        messages.append({"role": "user", "content": user_message})

        reply = await asyncio.to_thread(
            self._generate_sync,
            messages=messages,
            max_output_tokens=max_output_tokens,
        )
        return ProviderResult(text=reply)

    async def is_ready(self) -> bool:
        """The model is loaded when construction succeeds and it has not been closed."""
        return not self._closed

    async def aclose(self) -> None:
        """Release the native model when its binding exposes a close method."""
        with self._lock:
            if self._closed:
                return
            close = getattr(self._model, "close", None)
            if callable(close):
                close()
            self._closed = True
