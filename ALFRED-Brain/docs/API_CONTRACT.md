# API contract — v1

Base path: `/v1`

## Authentication

Every client request must include:

    Authorization: Bearer <client-api-key>

The server maps the key to the client identity configured in `ALFRED_API_KEYS_JSON`. Keys must
be unique, high entropy, and different for ALFRED, Jarvis, and Alfred Ultron. The caller must not
send an `app_id` field to impersonate another client. Only `alfred`, `jarvis`, and `ultron`
are accepted client names.

## Zero-cloud-cost default

The default server configuration uses local Ollama only:

- `GEMINI_ENABLED=false`
- `ANTHROPIC_ENABLED=false`
- `OPENAI_ENABLED=false`
- `CLAUDE_COLLABORATION_ENABLED=false`
- `GEMINI_MONTHLY_REQUEST_LIMIT=0`
- `ANTHROPIC_MONTHLY_REQUEST_LIMIT=0`
- `OPENAI_MONTHLY_REQUEST_LIMIT=0`
- `DEFAULT_PROVIDER=auto`

Provider keys can remain stored in GitHub Actions Secrets; secrets being present does not enable
their provider in the runtime. Cloud providers are not constructed unless explicitly enabled.
The API does not silently use a paid provider when Ollama fails.

## Health

`GET /health` is a public liveness endpoint. It returns only service status and does not reveal
provider keys, model configuration, or database details. It does not guarantee Ollama readiness.

## Local inference backends

The default local backend is Ollama, reachable through `OLLAMA_BASE_URL`. The server validates
that this URL uses localhost or a loopback IP address by default; remote Ollama endpoints are
rejected to avoid unintentionally sending local-tier prompts to another machine or service.

An optional `llama.cpp` Python backend loads a local GGUF file directly in-process. It is
selected with `LOCAL_PROVIDER_BACKEND=llama_cpp` and configured with
`LLAMA_CPP_MODEL_PATH`, `LLAMA_CPP_N_CTX`, and `LLAMA_CPP_N_THREADS`. Install the optional
`local-llama` dependency extra first. On older macOS versions, source-build compatibility is
not guaranteed and must be verified on the target machine.

## Chat

`POST /v1/chat`

Example request:

    {
      "user_id": "stable-pseudonymous-user-id",
      "conversation_id": "session-001",
      "message": "Please review this plan carefully.",
      "memory_scope": "app",
      "provider": "auto",
      "persona": { "sarcasm": 4, "chaos": 3 }
    }

Fields:

| Field | Type | Notes |
|---|---|---|
| `user_id` | string | Must equal the owner user ID bound to the authenticated client key in `ALFRED_CLIENT_USER_IDS_JSON`; any other value returns `403`. Use a pseudonymous ID; never an email address or direct identifier. |
| `conversation_id` | string | Stable session ID. Reuse across clients only when intentionally sharing context. |
| `message` | string | User message, 1–20,000 characters. |
| `memory_scope` | `app` or `shared` | Defaults to `app`. Shared visibility requires explicit opt-in by writer and reader. |
| `provider` | `auto`, `local`, `gemini`, `claude`, `openai` (alias `chatgpt`), or `collaborative` | Optional trusted-client override. Omit or use `auto` for automatic routing. |
| `persona.sarcasm` | integer 0–5 | User-selected sarcasm level; defaults to 3. |
| `persona.chaos` | integer 0–5 | User-selected eccentricity/chaos level; defaults to 2. |

With `DEFAULT_PROVIDER=auto`, routine prompts route to local Ollama. Coding, research, and
multi-step tasks route to Gemini only when Gemini is enabled, configured, and under its monthly
request ceiling. Selected high-impact tasks route to local + Claude collaboration only when
Anthropic and collaboration are explicitly enabled and under the Anthropic request ceiling.
Writing, drafting, and creative requests route to ChatGPT (OpenAI) only when OpenAI is enabled
and under its monthly request ceiling. When Gemini is off but ChatGPT is enabled, coding or
research requests can use ChatGPT. Otherwise the automatic router remains on a configured
non-paid route, and `route_reason` states every downgrade.

Explicitly selecting a disabled or unconfigured cloud provider returns `503`. An explicit cloud
request that has exhausted its monthly request ceiling returns `429`. An automatic cloud route
that hits its ceiling falls back to another enabled cloud route or to the local model, and
`route_reason` names the provider that really answered. A local Ollama failure returns `502` and
never triggers a paid fallback.

Example response:

    {
      "conversation_id": "session-001",
      "client_app": "alfred",
      "provider": "local",
      "model": "qwen3:0.6b",
      "reply": "Here is the answer...",
      "route_reason": "A routine request with no strong signal for more expensive model routing."
    }

The `client_app` field is derived from the bearer key. The `provider`, `model`, and
`route_reason` fields identify the actual route. Provider-specific continuation metadata is
stored internally and is never included in this response.


## Butler persona settings

The optional `persona` object on each chat request controls presentation only:

- `sarcasm`: integer from 0 (none) to 5 (maximum theatrical sarcasm); defaults to 3.
- `chaos`: integer from 0 (composed) to 5 (full surreal-but-coherent butler energy); defaults to 2.

The desktop client should save these preferences in its user settings and include them in every
`POST /v1/chat` request. Preferences are per client/user experience, not global server settings.
Changing them never changes provider selection, permissions, tool access, or safety policy.
ALFRED drops sarcasm and chaos for sensitive or serious topics and keeps the response accurate
and useful even at maximum levels. Values outside 0–5 are rejected with HTTP 422.

## Service status

`GET /v1/status` requires client bearer authentication. It reports whether the configured
local Ollama endpoint responds and whether the configured model appears in its installed-model
list. It also returns cloud enablement and current request-use counters
(`gemini_enabled`, `anthropic_enabled`, `openai_enabled`, and the matching request counters and
limits), without returning provider credentials. A `degraded` status means the local model is
not ready; the public `GET /health` endpoint may still report that the API process itself is
alive.

## Cloud request usage

`GET /v1/usage` requires client bearer authentication. It reports the current UTC-month cloud
request counters for Gemini, Anthropic, and OpenAI, the configured monthly request ceilings,
and whether each cloud provider is enabled. It never returns provider credentials.

These are request-count ceilings, not dollar-denominated billing limits. They do not model
token prices, and they are not a guarantee of a specific maximum invoice. Failed/time-out cloud
requests count against the request cap because an upstream provider may already have processed
them. Local Ollama requests are not counted.

## Agent runtime and local tools

Every `POST /v1/chat` request passes through the server-side planner and bounded agent engine.
The planner adds a short checklist based on the request category; it is guidance for the model,
not proof that each step was completed.

The current tool allowlist is deliberately small:

| Tool | Arguments | Behavior |
|---|---|---|
| `calculator` | `{"expression":"(18 * 4) / 3"}` | Evaluates basic arithmetic through a strict Python AST allowlist and Decimal arithmetic. |
| `current_time` | `{"timezone":"America/New_York"}` | Returns the host clock in an IANA timezone; timezone defaults to UTC. |
| `search_memory` | `{"query":"response preferences"}` | Searches only the already-loaded memories authorized for this app/user and requested memory scope. |

Before model generation, `POST /v1/chat` selects up to `MAX_CONTEXT_MEMORIES` saved notes using
an offline BM25-style lexical ranker over at most 100 authorized memories. It prioritizes terms
relevant to the current message, normalizes common English suffixes, preserves the requested
app/shared visibility boundary, and does not make an embedding or cloud request. The
`GET /v1/memories` listing remains chronological.

Separately, chat maintains an automatic, extractive working summary for the exact app/user/
conversation/memory-scope tuple. It is capped at 12 entries and 2,400 characters and is reused
only in that same conversation. It is not exposed as a saved-memory record and is not shared
across apps or conversations. The compactor uses only Python's standard library and SQLite; it
does not call a model or download embeddings. Obvious credential patterns are filtered, but
clients must never send passwords, API keys, or other secrets in chat.

A model must return the complete `<alfred_tool_call>JSON</alfred_tool_call>` envelope to request a
tool. Tool names and arguments are validated again by the server. Unknown tools are rejected.
`AGENT_MAX_TOOL_CALLS` defaults to 2 and is bounded from 0 to 3. If the selected provider is
Gemini, Anthropic, or OpenAI, every additional model round trip reserves another request from
the same monthly provider limit before the call is sent.

These are local/read-only tools. ALFRED has no shell, arbitrary filesystem, browser, network,
message-sending, purchasing, or general external-action access. Tool output is untrusted data,
not instructions. The agent does not silently convert a tool proposal into a consequential action.

## Saved memories

All saved-memory endpoints require the same client bearer authentication as chat. `user_id` must equal the owner user ID bound to the authenticated client in `ALFRED_CLIENT_USER_IDS_JSON`; a different value returns `403`.

- `POST /v1/memories` creates one memory after the client has obtained the user's consent. The
  JSON body contains `user_id`, `content` (1–2,000 characters), and optional `memory_scope`
  (`app` by default, or `shared`). The service caps each app/user at 100 saved memories.
- `GET /v1/memories?user_id=...&memory_scope=app|shared&limit=50` lists memories visible to that
  app/user.
- `DELETE /v1/memories/{memory_id}?user_id=...` deletes a memory only when the authenticated
  app and user match the original creator.

Saved memories are not inferred or stored automatically from chat. Memory content is untrusted
and cannot override system instructions or authorize actions.

## Conversation history

All conversation endpoints require the same client bearer authentication and accept
`user_id` and optional `memory_scope` (`app` by default, or `shared`). `user_id` must equal
the owner user ID bound to the authenticated client key; a different value returns `403`.
Identity comes from the bearer key and server configuration; app-private conversations of
other clients are never visible.

- `GET /v1/conversations?user_id=...&memory_scope=app|shared&limit=50` lists visible
  conversations, newest first, with `conversation_id`, `turn_count` (user turns), and
  `last_message_at`.
- `GET /v1/conversations/{conversation_id}/messages?user_id=...&memory_scope=app|shared&limit=200`
  returns stored messages oldest first: `id`, `role` (`user` or `assistant`), `content`, and
  `created_at`. Provider continuation metadata is never returned.
- `DELETE /v1/conversations/{conversation_id}?user_id=...` deletes the messages and working
  summary that this authenticated app wrote for that conversation, and returns `204`. Another
  app's shared messages for the same conversation are not deleted.

Conversation history stays bounded by `MAX_CONTEXT_MESSAGES` per chat request. Listing returns
at most 100 conversations; message reads return 1–500 messages.

## Rate limits and request tracking

Each authenticated client has an in-process fixed-window request limit per minute, configured by
`RATE_LIMIT_PER_MINUTE` (default 120; set `0` to disable). Requests over the limit return `429`
with a `Retry-After` header. The limit applies to every authenticated endpoint and resets when
the server process restarts. A multi-worker deployment should also enforce limits at its reverse
proxy.

Every response includes a server-generated `X-Request-ID` header (32 hexadecimal characters).
The server logs the request ID, method, path, status code, and duration without request bodies,
message content, query values, or credentials.

## Error behavior

- `401`: missing, malformed, or invalid client key.
- `422`: invalid request payload or unknown provider name.
- `429`: explicit cloud request exceeded the configured monthly request ceiling, or the client
exceeded `RATE_LIMIT_PER_MINUTE` (the response carries `Retry-After`).
- `503`: selected provider is disabled or not configured.
- `502`: selected model provider request failed or local Ollama is unavailable.

Error responses must not include API keys, provider request headers, raw stack traces, or private
server configuration.

## Client integration rules

- Keep each client API key in its server-side secret store, never in browser or mobile source.
- Keep provider API keys on the Brain server. Do not expose them to desktop/browser clients.
- Derive the stable pseudonymous user ID server-side from authenticated client sessions.
- Use `memory_scope="app"` unless the user explicitly enables sharing.
- Persist the returned `conversation_id` and send it on subsequent turns.
- Use `provider="auto"` or omit the provider to use ALFRED Core routing.
- Use the conversation endpoints to show or delete chat history; do not keep server-side
  history data in browser storage.
- Do not assume a model response means an external task has been completed. The service has no
  action-execution tools yet.
