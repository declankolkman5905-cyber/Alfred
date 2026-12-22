"""Common provider protocol and result used by the ALFRED Brain router."""

from dataclasses import dataclass
from typing import Any, Protocol


@dataclass(frozen=True)
class ProviderResult:
    """Generated assistant text plus private provider-specific continuation state."""

    text: str
    provider_data: dict[str, Any] | None = None


class ChatProvider(Protocol):
    model: str

    async def generate_reply(
        self,
        *,
        system_instruction: str,
        history: list[dict[str, Any]],
        user_message: str,
        max_output_tokens: int,
    ) -> ProviderResult: ...

    async def aclose(self) -> None: ...
