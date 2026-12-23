import pytest

from alfred_brain.providers.llama_cpp import LlamaCppProvider


class FakeLlama:
    def __init__(self, response: str = "Local llama.cpp reply") -> None:
        self.response = response
        self.last_messages = None
        self.last_max_tokens = None
        self.closed = False

    def create_chat_completion(self, *, messages, max_tokens, temperature):
        self.last_messages = messages
        self.last_max_tokens = max_tokens
        return {"choices": [{"message": {"content": self.response}}]}

    def close(self):
        self.closed = True


@pytest.mark.asyncio
async def test_llama_cpp_provider_passes_prompt_history_and_limits_to_native_model():
    model = FakeLlama()
    provider = LlamaCppProvider(
        model_path="./models/test.gguf",
        n_ctx=2048,
        n_threads=2,
        model=model,
    )

    result = await provider.generate_reply(
        system_instruction="You are ALFRED.",
        history=[{"role": "user", "content": "Earlier question"}],
        user_message="Current question",
        max_output_tokens=128,
    )

    assert result.text == "Local llama.cpp reply"
    assert model.last_messages == [
        {"role": "system", "content": "You are ALFRED."},
        {"role": "user", "content": "Earlier question"},
        {"role": "user", "content": "Current question"},
    ]
    assert model.last_max_tokens == 128
    assert await provider.is_ready() is True
    await provider.aclose()
    assert model.closed is True
    assert await provider.is_ready() is False


@pytest.mark.asyncio
async def test_llama_cpp_provider_rejects_empty_native_response():
    provider = LlamaCppProvider(
        model_path="./models/test.gguf",
        model=FakeLlama(response=" "),
    )

    with pytest.raises(RuntimeError, match="empty or invalid"):
        await provider.generate_reply(
            system_instruction="System",
            history=[],
            user_message="Question",
            max_output_tokens=64,
        )
    await provider.aclose()


def test_llama_cpp_provider_fails_clearly_when_model_file_is_missing(tmp_path):
    missing = tmp_path / "missing.gguf"
    with pytest.raises(FileNotFoundError, match="configured GGUF model file"):
        LlamaCppProvider(model_path=str(missing))
