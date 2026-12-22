# API contract — v1

Base path: `/v1`

## Authentication

Every client request must include:

    Authorization: Bearer <client-api-key>

The server maps the key to the client identity configured in `ALFRED_API_KEYS_JSON`. Keys must be unique, high entropy, and different for ALFRED, Jarvis, and Alfred Ultron. The caller must not send an `app_id` field to impersonate another client. Only `alfred`, `jarvis`, and `ultron` are accepted client names. The service refuses to start until at least one client key and the configured default provider's API key are present.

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

## Saved memories

All saved-memory endpoints require the same client bearer authentication as chat. `user_id` must be a stable pseudonymous ID derived by the trusted client backend from the authenticated end-user session. Do not accept it directly from a browser or mobile request.

- `POST /v1/memories` creates one memory after the client has obtained the user's consent. The JSON body contains `user_id`, `content` (1–2,000 characters), and optional `memory_scope` (`app` by default, or `shared`). The service caps each app/user at 100 saved memories.
- `GET /v1/memories?user_id=...&memory_scope=app|shared&limit=50` lists memories visible to that app/user. An `app` read returns memories created by the calling app. A `shared` read returns those app-owned memories plus shared memories created by other apps for the same pseudonymous user.
- `DELETE /v1/memories/{memory_id}?user_id=...` deletes a memory only when the authenticated app and user match the original creator. Other apps cannot delete it, even when it is visible as shared.

Saved memories are not inferred or stored automatically from chat. When handling `POST /v1/chat`, ALFRED retrieves a bounded set using the request's `memory_scope` and includes it as contextual data. Memory content is untrusted and cannot override system instructions or authorize actions. A memory becomes cross-app-visible only when its writer explicitly stores it as `shared` and the reader also opts in.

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
