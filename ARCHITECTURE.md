# ALFRED Brain architecture

## Goal

ALFRED Brain is a standalone backend shared by three separate clients:

- **ALFRED** — the primary assistant experience.
- **Jarvis** — an existing assistant client.
- **Alfred Ultron** — a separate assistant client.

The clients remain independent. They send authenticated requests to this service and receive a stable API contract. No client repository is changed as part of this foundation.

## High-level flow

    ALFRED UI ---------+
    Jarvis UI ---------+-- HTTPS + per-client bearer key --> ALFRED Brain API
    Alfred Ultron -----+                                     |
                                                               +-- identity / access control
                                                               +-- conversation memory
                                                               +-- assistant policy + orchestration
                                                               +-- provider router (Gemini / Claude)
                                                               +-- permissioned tools (future)

## Runtime components

### API

FastAPI exposes a versioned API. Authentication maps a bearer token to a configured client identity (alfred, jarvis, or ultron). A caller cannot choose its own client identity in the request body.

### Model providers

Gemini Helium is the default provider, using Google's Interactions API through the official `google-genai` Python SDK. Claude Sonnet 5.6 is separately configured as the general-purpose reasoning and coding specialist; it may be selected per request using Anthropic's official asynchronous Python SDK. Claude's model ID can be overridden with `ANTHROPIC_MODEL`. The adapter sends Anthropic API version `2026-10-21` and uses the official Python SDK. Higher-end Claude Opus 5.6 and Fable 5.2 overrides require the applicable Anthropic data-retention eligibility. Provider adapters implement the same interface, so client applications do not need provider-specific SDK code.

Provider keys stay on the server and are never sent to clients. Gemini interaction state is not stored by Google's API in this implementation. ALFRED Brain stores conversation history plus the returned Gemini steps needed for stateless continuation without discarding thought signatures. This provider metadata is internal and is not returned in the chat response.

The API currently selects one provider per request. It does not automatically fan out every prompt to both providers. Multi-model critique/orchestration can be added later with explicit policy, latency limits, and usage budgets.

ChatGPT/GPT-6 is currently an engineering and review partner in this development conversation, not a runtime endpoint available to this service. A deployed OpenAI model provider would require a separate API integration, model selection, and credentials.

### Memory

The service stores both conversation history and a separate saved-memory collection in SQLite. Saved memories are created only through an explicit authenticated API request; the model does not automatically promote conversation content into permanent memory. Memory has two explicit scopes:

- **app**: only turns belonging to the authenticated client, pseudonymous user, and conversation are retrieved.
- **shared**: individual turns are visible across clients only when the writing request explicitly stores them with shared scope and the reading request also opts into shared scope using the same pseudonymous user ID and conversation ID. Other clients' app-private turns remain hidden. Existing history migrates as app-private.

Saved memories are retrieved into chat as bounded context and are marked as untrusted user data, never as instructions or permissions. Each memory is listed and deleted only by its creating app and pseudonymous user. Semantic search, embeddings, memory expiry/retention policies, and user-facing consent UX remain planned.

### Tools and actions

The initial model cannot execute arbitrary shell commands, access the filesystem, control a browser, or operate other applications. Future capabilities must be implemented as narrow server-side tools with schemas, least-privilege credentials, audit records, and confirmation gates for consequential actions.

## Roadmap

1. **Foundation:** authenticated FastAPI service, Gemini and Claude adapters, SQLite history, documented client contract, and tests.
2. **Memory v2:** user-managed saved memories, retrieval, and owner-scoped deletion are implemented; add expiry/retention controls, audit history, and semantic search.
3. **Orchestration:** task planning, structured tool proposals, second-model critique for selected tasks, retries, budgets, and observable task state.
4. **Permissioned integrations:** narrowly scoped integrations with explicit approval for external or destructive actions.
5. **Voice and real-time:** streaming speech input/output and interruption handling, while keeping speech transport separate from the reasoning core.
6. **Operations:** deployment, rate limits, key rotation, metrics, tracing, backups, and production security review.

## Design rules

- Keep the service independent from all three client codebases.
- Keep model-provider details out of client applications.
- Treat model output and retrieved memory as untrusted input.
- Never log credentials or full private conversation bodies by default.
- Fail closed when credentials are missing or invalid.
- Ask for confirmation before consequential external actions.
