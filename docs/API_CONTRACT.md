# API contract — v1

Base path: `/v1`

## Authentication

Every client request must include:

    Authorization: Bearer <client-api-key>

The server maps the key to the client identity configured in `ALFRED_API_KEYS_JSON`. Keys must be unique, high entropy, and different for ALFRED, Jarvis, and Alfred Ultron. The caller must not send an `app_id` field to impersonate another client.

## Health

`GET /health` is a liveness endpoint and returns only service status. It does not expose provider keys, model configuration, database details, or secrets.

## Chat

`POST /v1/chat`

Example request:

    {
      "user_id": "stable-pseudonymous-user-id",
      "conversation_id": "shared-session-001",
      "message": "Please review this plan carefully.",
      "memory_scope": "shared",
      "provider": "claude"
    }

Fields:

| Field | Type | Notes |
|---|---|---|
| `user_id` | string | Stable pseudonymous ID derived by the trusted client backend from its authenticated account; never accept it directly from an untrusted browser payload or use an email address/direct identifier. The same opaque subject mapping must be used across clients only when shared memory is intended. |
| `conversation_id` | string | Stable session ID. Use the same value in both clients only when intentionally sharing a conversation. |
| `message` | string | User message, 1–20,000 characters. |
| `memory_scope` | `app` or `shared` | Defaults to `app`. A turn becomes cross-client-visible only when its writer explicitly stores it as `shared`; a reader must also request `shared` and use the same user and conversation IDs. Existing private turns stay private. |
| `provider` | `gemini` or `claude` | Optional. Defaults to the server's `DEFAULT_PROVIDER`, which is Gemini unless changed. |

Example response:

    {
      "conversation_id": "shared-session-001",
      "client_app": "jarvis",
      "provider": "claude",
      "model": "claude-sonnet-5-6",
      "reply": "I reviewed the plan..."
    }

The `client_app` field is derived by the server from the bearer key. The `provider` and `model` fields identify the provider actually used. Provider-specific continuation metadata is stored internally and is never included in this response.

## Error behavior

- `401`: missing, malformed, or invalid client key.
- `422`: invalid request payload or unknown provider name.
- `503`: selected provider is not configured with a server-side API key.
- `502`: selected model provider request failed.

Error responses must not include API keys, provider request headers, raw stack traces, or private server configuration. The API never silently switches to another provider when the requested one is unavailable.

## Client integration rules

- Keep each API key in the client application's server-side secret store, never in browser or mobile source code.
- Derive the stable pseudonymous user ID server-side from the client application’s authenticated session. Do not trust an end-user-supplied `user_id` from a browser or mobile request. The same user must map to the same opaque ID across clients only when shared memory is intended.
- Use `memory_scope="app"` unless the user explicitly enables sharing. Sharing requires the writer and the reader to opt in; a shared read never exposes another client's app-private turns.
- Persist the returned `conversation_id` and send it on subsequent turns.
- Set `provider="claude"` only for requests intended to use Claude; omit it for the default provider.
- Do not assume a model response means an external task has been completed. The service has no action-execution tools yet.
