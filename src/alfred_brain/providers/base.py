"""Common provider protocol used by the ALFRED Brain router."""

from typing import Protocol


class ChatProvider(Protocol):
    model: str

    async def generate_reply(
        self,
        *,
        system_instruction: str,
        history: list[dict[str, str]],
        user_message: str,
        max_output_tokens: int,
    ) -> str: ...
