# ALFRED Brain architecture

## Goal

ALFRED Brain is a standalone backend shared by three separate clients:

- **ALFRED** — the primary assistant experience.
- **Jarvis** — an existing assistant client.
- **Alfred Ultron** — a separate assistant client.

The clients remain independent. They send authenticated requests to this service and receive a
stable API contract.

## High-level flow

    ALFRED UI ---------+
    Jarvis UI ---------+-- HTTPS + per-client bearer key --> ALFRED Brain API
    Alfred Ultron -----+                                     |
                                                               +-- identity / access control, per-client rate limit
                                                               +-- conversation history and saved memory
                                                               +-- ALFRED Core task router
                                                               +-- local Ollama model
                                                               +-- optional Gemini provider
                                                               +-- optional ChatGPT (OpenAI) provider
                                                               +-- opt-in local + Claude collaboration
                                                               +-- bounded local tools (calculator / clock / scoped memory search)

## Runtime components

### API and identity

FastAPI exposes a versioned API. Authentication maps a bearer token to a configured client
identity (`alfred`, `jarvis`, or `ultron`). A caller cannot choose its own client identity
in the request body.

### ALFRED Core router

The router classifies requests into local, Gemini, ChatGPT (OpenAI), or collaborative tiers. The
default `DEFAULT_PROVIDER=auto` uses local inference for routine requests, Gemini for
coding/research/multi-step requests only when explicitly enabled and within its monthly request
cap, ChatGPT for writing and drafting when OpenAI is enabled and within its cap, and local +
Claude collaboration for selected high-impact tasks only when Anthropic and collaboration are
explicitly enabled and within the Anthropic request cap.

The classifier is intentionally transparent and conservative. It is not a learned model and
must be improved using observed evaluation results rather than pretending keyword rules are
perfect. If a cloud provider is disabled or over budget, automatic routing stays local or uses
another enabled cloud route, and `route_reason` states the downgrade. A local provider runtime
failure is returned to the caller; it never triggers a paid fallback.

### Model providers and cost policy

**Default operation is local-only.** All cloud enable flags are false and all monthly cloud
request limits are zero. Keys can remain in GitHub Secrets without being used by the runtime.
Cloud SDK clients are constructed only when their corresponding enable flags are true. No
OpenAI API integration is required for that default mode.

**Local inference** supports two selectable backends. **Ollama** uses configurable
`OLLAMA_BASE_URL` and `OLLAMA_MODEL`; by default, the URL must be localhost/loopback so prompts
cannot silently be sent to a remote endpoint. The default model is `qwen3:0.6b` (approximately 523 MB in Ollama). The optional llama.cpp
path uses the Qwen3 0.6B Q4_K_M GGUF file (approximately 484 MB, Apache-2.0 licensed). The current
Ollama macOS application requires macOS 14 or newer. **llama.cpp Python bindings** are an optional
in-process CPU backend that loads a local GGUF model. It can be built with Metal disabled, but
Catalina compatibility has not been validated. Both backends run without model API credits and
still consume local hardware, electricity, and storage.

**Gemini** is optional and requires `GEMINI_ENABLED=true`, a server-side API key, and a positive
`GEMINI_MONTHLY_REQUEST_LIMIT`. The adapter uses Google's Interactions API.

**ChatGPT (OpenAI)** is optional and requires `OPENAI_ENABLED=true`, a server-side API key, a
positive `OPENAI_MONTHLY_REQUEST_LIMIT`, and an `OPENAI_BASE_URL` that uses https (or http for
localhost only). The adapter calls the Chat Completions API over httpx and defaults to
`gpt-5.4-mini`, matching the iPhone client. The router uses it for writing and drafting when
enabled, and as an explicit per-request choice (`provider="openai"` or `"chatgpt"`).

**Claude** is optional and requires `ANTHROPIC_ENABLED=true`, a server-side API key, and a
positive `ANTHROPIC_MONTHLY_REQUEST_LIMIT`. Direct Claude requests are explicit. Collaboration
also requires `CLAUDE_COLLABORATION_ENABLED=true`; it runs an independent local and Claude
analysis and asks the local model to synthesize the result.

The SQLite usage ledger reserves Gemini, Anthropic, and OpenAI request slots atomically before
provider calls. Failed and timed-out requests count against the ceiling because the upstream may
have processed them. Each authenticated client also has an in-process per-minute request limit
(`RATE_LIMIT_PER_MINUTE`), and every response carries an `X-Request-ID` for log correlation.
These are request ceilings, not dollar budgets, and token-based pricing means they cannot
guarantee a precise invoice maximum. The authenticated `GET /v1/usage` endpoint shows current
UTC-month usage and configured caps. Anthropic SDK automatic retries are disabled.

### Memory

The service stores conversation history plus a separate saved-memory collection in SQLite.
Saved memories are created only through an explicit authenticated API request; the model does
not automatically promote conversation content into permanent facts. Memory has two explicit
scopes:

- **app**: only turns belonging to the authenticated client, pseudonymous user, and conversation
  are retrieved.
- **shared**: individual turns are visible across clients only when the writing request
  explicitly stores them with shared scope and the reading request also opts into shared scope
  using the same pseudonymous user ID and conversation ID. Other clients' app-private turns
  remain hidden. Existing history migrates as app-private.

Saved memories are retrieved into chat as bounded context and are marked as untrusted user data,
never as instructions or permissions. The lexical ranker normalizes common English suffixes so
related word forms still match. Each memory is listed and deleted only by its creating app
and pseudonymous user. Conversation history has the same ownership rules and is exposed through
`GET /v1/conversations`, `GET /v1/conversations/{conversation_id}/messages`, and `DELETE
/v1/conversations/{conversation_id}` for client-side history screens and deletion controls.

### Tools and actions

The agent loop accepts only a complete, validated tool-call envelope and dispatches to a fixed
allowlist: safe arithmetic, local timezone-aware clock, and search over memories already loaded
under the authenticated app/user/memory scope. It cannot execute shell commands, access arbitrary
files, browse the web, make network calls, or operate other applications. Tool results are
untrusted data. `AGENT_MAX_TOOL_CALLS` bounds each response (default 2, maximum 3). Any future
external or consequential tool must have a narrow schema, least-privilege credentials, an audit
record, and an explicit confirmation gate.

## Roadmap

1. **Foundation:** authenticated FastAPI service, provider adapters, SQLite history, documented
   client contract, and tests.
2. **ALFRED Core:** local Ollama adapter, automatic task routing, opt-in cloud providers,
   collaboration, and request ceilings are implemented on the feature branch.
3. **Operations:** local readiness checks, request IDs, request ceilings, and basic in-process
   per-client rate limits are implemented. Richer cost telemetry, distributed rate limits, key
   rotation, metrics, backups, and production security review remain.
4. **Client integration:** provider status and cost controls in ALFRED, Jarvis, and Alfred Ultron.
5. **Voice and real-time:** streaming speech input/output and interruption handling.
6. **Permissioned integrations:** narrowly scoped integrations with explicit approval for
   external or destructive actions.

## Design rules

- Keep the service independent from all three client codebases.
- Keep model-provider details out of client applications.
- Treat model output and retrieved memory as untrusted input.
- Never log credentials or full private conversation bodies by default.
- Fail closed when client credentials are missing or invalid.
- Never silently escalate a local failure into a paid provider call.
- Ask for confirmation before consequential external actions.
