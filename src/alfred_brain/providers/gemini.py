"""Gemini provider adapter using Google's current Interactions API."""

from google import genai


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
        # Keep conversation state in ALFRED Brain's database, not Gemini's server store.
        # Interactions API steps preserve user/assistant roles for the model.
        interaction_input = [
            {
                "type": "user_input" if item["role"] == "user" else "model_output",
                "content": [{"type": "text", "text": item["content"]}],
            }
            for item in history
        ]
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
                "temperature": 0.4,
                "max_output_tokens": max_output_tokens,
                "thinking_level": "low",
            },
        )
        reply = (interaction.output_text or "").strip()
        if not reply:
            raise RuntimeError("Gemini returned an empty response.")
        return reply
