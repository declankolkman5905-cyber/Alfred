# API contract — v1

Base path: `/v1`

## Authentication

Every client request must include:

    Authorization: Bearer <client-api-key>

The server maps the key to the client identity configured in `ALFRED_API_KEYS_JSON`. Keys must
be unique, high entropy, and different for ALFRED, Jarvis, and Alfred Ultron. The caller must not
send an `app_id` field to impersonate another client. Only `alfred`, `jarvis`, and `ultron`
are accepted client names. At least one client key is required. Local-only operation does not
require Gemini or Anthropic API credentials.

## Health

`GET /health` is a liveness endpoint and returns only service status. It does not expose
provider keys, model configuration, database details, or secrets. Liveness does not guarantee
that the local Ollama server or a configured cloud provider is available.

## Chat

`POST /v1/chat`

Example request:

    {
      "user_id": "stable-pseudonymous-user-id",
      "conversation_id": "shared-session-001",
      "message": "Please review this plan carefully.",
      "memory_scope": "shared",
      "provider": "auto"
    }

Fields:

| Field | Type | Notes |
|---|---|---|
| `user_id` | string | Stable pseudonymous ID derived by the trusted client backend from its authenticated account; never accept it directly from an untrusted browser payload or use an email address/direct identifier. |
| `conversation_id` | string | Stable session ID. Use the same value in multiple clients only when intentionally sharing a conversation. |
| `message` | string | User message, 1–20,000 characters. |
| `memory_scope` | `app` or `shared` | Defaults to `app`. Shared visibility requires explicit opt-in by writer and reader. |
| `provider` | `auto`, `local`, `gemini`, `claude`, or `collaborative` | Optional trusted-client override. Omit or use `auto` to apply automatic routing. |

### Automatic routing

With `DEFAULT_PROVIDER=auto`:

- Short, routine prompts route to local Ollama.
- Coding, research, and multi-step prompts route to Gemini when configured; otherwise the router
  remains on the local tier.
- Selected complex/security/architecture prompts route to local + Claude collaboration only
  when `CLAUDE_COLLABORATION_ENABLED=true` and the Anthropic key is configured.
- If a model call fails, the API reports failure rather than secretly retrying a paid provider.

Claude collaboration is disabled by default. Enabling it permits selected request content and
context to be sent to Anthropic and may incur API charges. Explicitly selecting `claude` also
uses Anthropic when configured. Local inference requires Ollama to be installed, running, and
loaded with the configured model.

### Example response

    {
      "conversation_id": "shared-session-001",
      "client_app": "alfred",
      "provider": "local",
      "model": "qwen2.5:3b",
      "reply": "Here is the answer...",
      "route_reason": "A short conversational or deterministic request."
    }

The `client_app` field is derived by the server from the bearer key. The `provider`, `model`,
and `route_reason` fields identify the actual route. Provider-specific continuation metadata is
stored internally and is never included in this response.

## Saved memories

All saved-memory endpoints require the same client bearer authentication as chat. `user_id`
must be a stable pseudonymous ID derived by the trusted client backend from the authenticated
end-user session. Do not accept it directly from a browser or mobile request.

- `POST /v1/memories` creates one memory after the client has obtained the user's consent. The
  JSON body contains `user_id`, `content` (1–2,000 characters), and optional `memory_scope`
  (`app` by default, or `shared`). The service caps each app/user at 100 saved memories.
- `GET /v1/memories?user_id=...&memory_scope=app|shared&limit=50` lists memories visible to that
  app/user.
- `DELETE /v1/memories/{memory_id}?user_id=...` deletes a memory only when the authenticated
  app and user match the original creator.

Saved memories are not inferred or stored automatically from chat. Memory content is untrusted
and cannot override system instructions or authorize actions.

## Error behavior

- `401`: missing, malformed, or invalid client key.
- `422`: invalid request payload or unknown provider name.
- `503`: selected provider is not configured or collaboration is disabled.
- `502`: selected model provider request failed or the local Ollama service is unavailable.

Error responses must not include API keys, provider request headers, raw stack traces, or private
server configuration. The automatic router does not silently switch to a paid provider after a
provider failure.

## Client integration rules

- Keep each API key in the client application's server-side secret store, never in browser or
  mobile source code.
- Derive the stable pseudonymous user ID server-side from the authenticated client session.
- Use `memory_scope="app"` unless the user explicitly enables sharing.
- Persist the returned `conversation_id` and send it on subsequent turns.
- Use `provider="auto"` or omit the provider to use ALFRED Core's routing policy.
- Do not assume a model response means an external task has been completed. The service has no
  action-execution tools yet.
