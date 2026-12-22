"""Gemini provider adapter using Google's supported Gen AI Python SDK."""

from google import genai
from google.genai import types


class GeminiProvider:
    def __init__(self, *, api_key: str, model: str) -> None:
        self.model = model
        self._client = genai.Client(api_key=api_key)

    async def generate_reply(
        self,
        *,
        system_instruction: str,
        history: list[dict[str, str]],
        user_message: str,
        max_output_tokens: int,
    ) -> str:
        contents: list[types.Content] = []
        for item in history:
            role = "model" if item["role"] == "assistant" else "user"
            contents.append(
                types.Content(
                    role=role,
                    parts=[types.Part.from_text(text=item["content"])],
                )
            )

        contents.append(
            types.Content(
                role="user",
                parts=[types.Part.from_text(text=user_message)],
            )
        )

        response = await self._client.aio.models.generate_content(
            model=self.model,
            contents=contents,
            config=types.GenerateContentConfig(
                system_instruction=system_instruction,
                temperature=0.4,
                max_output_tokens=max_output_tokens,
            ),
        )
        reply = (response.text or "").strip()
        if not reply:
            raise RuntimeError("Gemini returned an empty response.")
        return reply
