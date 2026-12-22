# API contract — v1

Base path: /v1

## Authentication

Every client request must include:

    Authorization: Bearer <client-api-key>

The server maps the key to the client identity configured in ALFRED_API_KEYS_JSON. Keys must be unique, high entropy, and different for ALFRED, Jarvis, and Alfred Ultron. The caller must not send an app_id field to impersonate another client.

## Health

GET /health is a liveness endpoint and returns only service status. It does not expose provider keys, model configuration, database details, or secrets.

## Chat

POST /v1/chat

Example request:

    {
      "user_id": "stable-pseudonymous-user-id",
      "conversation_id": "shared-session-001",
      "message": "Good morning, what should I focus on today?",
      "memory_scope": "shared"
    }

Fields:

| Field | Type | Notes |
|---|---|---|
| user_id | string | Stable pseudonymous ID supplied by the client; never use an email address or other direct identifier. |
| conversation_id | string | Stable session ID. Use the same value in both clients only when intentionally sharing a conversation. |
| message | string | User message, 1–20,000 characters. |
| memory_scope | app or shared | Defaults to app. Shared history requires the same user and conversation IDs across clients. |

Example response:

    {
      "conversation_id": "shared-session-001",
      "client_app": "jarvis",
      "provider": "gemini",
      "model": "gemini-3.8-flash",
      "reply": "Good morning. Here are the priorities..."
    }

The client_app field is derived by the server from the bearer key.

## Error behavior

- 401: missing, malformed, or invalid client key.
- 422: invalid request payload.
- 503: Gemini is not configured.
- 502: model provider request failed.

Error responses must not include API keys, provider request headers, raw stack traces, or private server configuration.

## Client integration rules

- Keep each API key in the client application's server-side secret store, never in browser or mobile source code.
- Send a stable pseudonymous user ID. The same user must map to the same opaque ID across clients only when shared memory is intended.
- Use memory_scope=app unless the user explicitly enables sharing.
- Persist the returned conversation_id and send it on subsequent turns.
- Do not assume a model response means an external task has been completed. In v1 the service is conversational and has no action-execution tools.
