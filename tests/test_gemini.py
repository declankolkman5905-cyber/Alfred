from alfred_brain.providers import gemini


def test_gemini_client_disables_sdk_retries(monkeypatch):
    captured = {}

    class FakeClient:
        def __init__(self, *, api_key, http_options):
            captured["api_key"] = api_key
            captured["http_options"] = http_options
            self.aio = type("FakeAsyncNamespace", (), {"aclose": lambda self: None})()

        def close(self):
            return None

    monkeypatch.setattr(gemini.genai, "Client", FakeClient)
    provider = gemini.GeminiProvider(api_key="do-not-log", model="test-model")

    options = captured["http_options"]
    assert options.timeout == 60_000
    assert options.retry_options.attempts == 1
    assert captured["api_key"] == "do-not-log"
    assert provider.model == "test-model"
