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
                                                               +-- identity / access control
                                                               +-- conversation and saved memory
                                                               +-- ALFRED Core task router
                                                               +-- local Ollama model
                                                               +-- Gemini provider (optional)
                                                               +-- local + Claude collaboration (opt-in)
                                                               +-- permissioned tools (future)

## Runtime components

### API and identity

FastAPI exposes a versioned API. Authentication maps a bearer token to a configured client
identity (alfred, jarvis, or ultron). A caller cannot choose its own client identity in the
request body.

### ALFRED Core router

The router classifies requests into local, Gemini, or collaborative tiers. The default
`DEFAULT_PROVIDER=auto` uses local inference for simple requests, Gemini for coding/research/
multi-step requests when configured, and local + Claude for selected complex tasks only when
`CLAUDE_COLLABORATION_ENABLED=true`. Explicit provider overrides are available to trusted clients.

The classifier is intentionally transparent and conservative. It is not a learned model and
must be improved using observed evaluation results rather than pretending keyword rules are
perfect. If a cloud provider is not configured, the router selects an available non-paid tier;
provider runtime failures are reported and do not trigger hidden paid retries.

### Model providers

**Local Ollama** is always registered as the local provider, using the configurable
`OLLAMA_BASE_URL` and `OLLAMA_MODEL` settings. The default model is `qwen2.5:3b`. Ollama must
be installed and running on the Brain host, and the model must be pulled before chat requests
can use it. Local inference does not require a model API key.

**Gemini** uses Google's Interactions API through the official `google-genai` Python SDK. It is
used for more involved requests when `GEMINI_API_KEY` is configured. Provider keys stay on the
server and are never sent to clients. Gemini interaction state is not stored by Google's API
in this implementation; continuation metadata remains internal to ALFRED Brain.

**Claude** uses Anthropic's official asynchronous Python SDK. A trusted client can explicitly
select Claude when the key is configured. The collaboration provider sends selected requests
to the local model and Claude independently, then asks the local model to synthesize the final
answer. This is disabled by default because Anthropic API usage can incur charges. Only enable
it after configuring the Anthropic key and accepting the cost/privacy implications.

There is no OpenAI API dependency. ChatGPT subscription access does not create runtime API
credentials for ALFRED.

### Memory

The service stores conversation history plus a separate saved-memory collection in SQLite.
Saved memories are created only through an explicit authenticated API request; the model does
not automatically promote conversation content into permanent memory. Memory has two explicit
scopes:

- **app**: only turns belonging to the authenticated client, pseudonymous user, and conversation
  are retrieved.
- **shared**: individual turns are visible across clients only when the writing request
  explicitly stores them with shared scope and the reading request also opts into shared scope
  using the same pseudonymous user ID and conversation ID. Other clients' app-private turns
  remain hidden. Existing history migrates as app-private.

Saved memories are retrieved into chat as bounded context and are marked as untrusted user data,
never as instructions or permissions. Each memory is listed and deleted only by its creating app
and pseudonymous user. Semantic search, embeddings, expiry/retention policies, and consent UX
remain future work.

### Tools and actions

The model cannot execute arbitrary shell commands, access the filesystem, control a browser, or
operate other applications. Future capabilities must be implemented as narrow server-side tools
with schemas, least-privilege credentials, audit records, and confirmation gates for
consequential actions.

## Roadmap

1. **Foundation:** authenticated FastAPI service, Gemini and Claude adapters, SQLite history,
   documented client contract, and tests.
2. **ALFRED Core:** local Ollama adapter, automatic task routing, and opt-in local + Claude
   collaboration are implemented on the feature branch.
3. **Operations:** monthly provider budgets, rate limits, model readiness checks, key rotation,
   metrics, tracing, backups, and production security review.
4. **Client integration:** provider status and setup controls in ALFRED, Jarvis, and Alfred Ultron.
5. **Voice and real-time:** streaming speech input/output and interruption handling.
6. **Permissioned integrations:** narrowly scoped integrations with explicit approval for
   external or destructive actions.

## Design rules

- Keep the service independent from all three client codebases.
- Keep model-provider details out of client applications.
- Treat model output and retrieved memory as untrusted input.
- Never log credentials or full private conversation bodies by default.
- Fail closed when client credentials are missing or invalid.
- Never silently escalate an error into a paid provider call.
- Ask for confirmation before consequential external actions.
