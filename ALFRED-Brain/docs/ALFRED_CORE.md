# ALFRED Core — routing and model strategy

## Purpose

ALFRED Core is ALFRED's orchestration layer. It is application software, not a newly trained
foundation model. It owns task classification, provider selection, collaboration policy, and
response provenance.

## $0 API-cost default

The default configuration is local-only:

- Ollama serves the local open-weight model (`qwen3:0.6b` by default; approximately 523 MB).
- `GEMINI_ENABLED=false`.
- `ANTHROPIC_ENABLED=false`.
- `OPENAI_ENABLED=false`.
- `CLAUDE_COLLABORATION_ENABLED=false`.
- `GEMINI_MONTHLY_REQUEST_LIMIT=0`.
- `ANTHROPIC_MONTHLY_REQUEST_LIMIT=0`.
- `OPENAI_MONTHLY_REQUEST_LIMIT=0`.
- `DEFAULT_PROVIDER=auto`.

Keeping Gemini, Anthropic, or OpenAI keys in GitHub Secrets does not enable their use. ALFRED
does not construct a provider client unless its separate enable flag is switched on. No paid
provider is used as a fallback when local inference fails.

Local inference does not require model API credits. It still consumes host hardware, electricity,
storage, and time.

## Local backends

- **Ollama:** the default backend, configured by `OLLAMA_BASE_URL` and `OLLAMA_MODEL`. The current
  Ollama macOS app requires macOS 14 or newer. Pull a model with `ollama pull qwen3:0.6b`.
- **llama.cpp Python bindings:** optional in-process CPU backend for GGUF files. Install the
  optional dependency with `CMAKE_ARGS="-DGGML_METAL=OFF" pip install -e ".[dev,local-llama]"`,
  then set `LOCAL_PROVIDER_BACKEND=llama_cpp` and `LLAMA_CPP_MODEL_PATH` to a local GGUF file.
  The Qwen3 0.6B Q4_K_M file is approximately 484 MB and is available from
  [TensorBlock's Qwen3 GGUF repository](https://huggingface.co/tensorblock/Qwen_Qwen3-0.6B-GGUF).
  The model is Apache-2.0 licensed. Weights are git-ignored and must not be committed.
  Catalina compatibility has not been verified; compile from source with Xcode Command Line
  Tools, and treat this as experimental on older Intel Macs.

## Provider tiers

1. **Local tier:** use the configured Ollama or llama.cpp backend without paid inference calls.
2. **Gemini tier:** optional. Enable only by setting `GEMINI_ENABLED=true`, providing
   `GEMINI_API_KEY`, and choosing a positive `GEMINI_MONTHLY_REQUEST_LIMIT`.
3. **ChatGPT (OpenAI) tier:** optional. Enable OpenAI with `OPENAI_ENABLED=true`, supply
   `OPENAI_API_KEY`, and set a positive `OPENAI_MONTHLY_REQUEST_LIMIT`. Clients select it with
   `provider="openai"` or the alias `"chatgpt"`. While enabled, the router sends writing and
   drafting requests to ChatGPT, and may use it for coding or research when Gemini is disabled.
   `OPENAI_MODEL` defaults to `gpt-5.4-mini`; `OPENAI_BASE_URL` must use https, or http only for
   localhost or a loopback IP. OpenAI requests use OpenAI API capacity and may incur charges.
4. **Claude escalation:** optional. Enable Anthropic with `ANTHROPIC_ENABLED=true`, supply
   `ANTHROPIC_API_KEY`, and set a positive `ANTHROPIC_MONTHLY_REQUEST_LIMIT`. Keep
   `CLAUDE_COLLABORATION_ENABLED=false` to reserve Claude for explicit per-request selection
   (`provider="claude"`). Set it to true only when automatic Claude collaboration is wanted.
   Claude requests use Anthropic API capacity and may incur charges.

## Configurable butler personality

The chat request accepts user-selected persona levels:

- **Sarcasm:** 0–5, from none to theatrical deadpan and gleefully unhinged banter.
- **Chaos:** 0–5, from composed to surreal, eccentric, and over-the-top while staying coherent.

The default is sarcasm 3 / chaos 2. Clients should persist their user's choices in client settings
and send them with each chat request. These values alter style only; they do not affect routing,
provider budgets, permissions, or tool access. The system prompt requires ALFRED to become plain
and kind for sensitive topics, and to keep jokes affectionate rather than cruel.

## Routing and cost controls

- No OpenAI API key or ChatGPT subscription is required for the default configuration.
- Cloud keys alone do not enable a provider.
- A zero monthly request limit blocks all cloud calls.
- Monthly counters are stored in SQLite and reserved atomically before a paid request.
- Concurrent requests cannot all slip through the same remaining request slot.
- Failed and timed-out cloud requests still count against the request cap because the upstream
  provider may have processed the request.
- Automatic retries and continuation are disabled in the Gemini adapter; Anthropic SDK retries
  are also disabled to avoid hidden additional attempts.
- `MAX_OUTPUT_TOKENS` caps generated output for each provider request.
- The authenticated `GET /v1/usage` endpoint displays current-month request counts and caps.
- The authenticated `GET /v1/status` endpoint reports local-model readiness and cloud settings.
- These are request-count ceilings, not dollar-denominated billing meters. They do not account
  for differing input/output token prices or provider-side SDK retries.
- When an automatic cloud route hits its configured request cap, ALFRED falls back to another
  enabled cloud route or to the local model, and `route_reason` names the provider that really
  answered. An explicitly requested cloud route returns HTTP 429 at the cap.
- A failed local model call never silently triggers a paid provider.
- Model outputs are untrusted data; the orchestrator does not grant tools or permissions.
- Responses identify the provider, model, and routing reason.

## Agent runtime and local tools

Each `/v1/chat` request is processed by a bounded agent engine. The server builds an explainable
task plan (general assistance, engineering, research, planning, writing, or security review),
attaches it as guidance, and asks the selected provider for an answer. The model can request one
of three local tools using a complete JSON envelope:

- `calculator`: AST-validated Decimal arithmetic only; no Python evaluation or executable names.
- `current_time`: local timezone-aware clock using an IANA timezone identifier.
- `search_memory`: search over the saved memories already retrieved for the authenticated
  app/user and the explicitly selected memory scope. It cannot query another user's memory.

Before generation, chat retrieves up to the configured memory-context limit using a deterministic,
offline BM25-style lexical ranker over at most 100 authorized memories. It normalizes common
English suffixes so related word forms still match. Relevant saved notes are preferred over
merely recent notes. Empty queries fall back to recency; queries with no matching terms add no
unrelated memories. This is lexical retrieval, not embedding-based semantic search, and it never
bypasses app/user/shared-scope filtering.

## Conversation working memory

Chat also maintains a small extractive working summary per authenticated app, pseudonymous user,
conversation, and requested memory scope. It keeps at most 12 short, speaker-attributed entries
and 2,400 characters. The summary is persisted in the existing SQLite database and added only
to later requests in that exact app/user/conversation/scope. It is not a user-saved memory and
does not cross conversation or application boundaries.

Compaction is deterministic Python-standard-library code. It makes no model/API call, uses no
embeddings, adds no package dependency, and requires no model download. Obvious credential formats
are filtered, but this is not a complete secret detector; clients must never send credentials in
chat.

The agent executes at most `AGENT_MAX_TOOL_CALLS` calls per answer (default 2, range 0–3), then
asks the selected provider to complete the answer. Each additional Gemini, Anthropic, or OpenAI
model round trip reserves another slot in that provider's monthly request ledger. Local tool
calls do not use API credits. Every authenticated client also has an in-process per-minute
request limit (`RATE_LIMIT_PER_MINUTE`, default 120; zero disables it). Unknown tools and
malformed arguments are rejected. There is no shell, filesystem, browser, network,
message-sending, purchasing, or other external-action capability. Tool execution traces are
saved as internal provider metadata, not returned as model-authored facts.

These components make ALFRED a small tool-using orchestration agent; they do not constitute a
newly trained foundation model, autonomous general intelligence, or unrestricted computer-use agent.

## Implemented in this branch

- Deterministic task classifier and availability resolver across local, Gemini, ChatGPT (OpenAI), and collaborative tiers.
- Ollama HTTP provider and local llama.cpp provider.
- Gemini, Claude, and OpenAI adapters, instantiated only after explicit enablement; the OpenAI adapter uses the Chat Completions API over httpx.
- Two-model collaborative provider: local + Claude analyses in parallel, local synthesis.
- Automatic routing in `POST /v1/chat`, including explicit provider overrides and the `chatgpt` alias.
- Atomic monthly request ceilings for Gemini, Anthropic, and OpenAI, with authenticated status/usage reporting.
- Conversation history API for listing, reading, and deleting chats per authenticated app and user.
- Per-client in-process request rate limits, request IDs, and access logs without message content.
- Task decomposition, bounded agent/tool loop, strict local tool allowlist, and per-extra-turn cloud-budget reservations.
- Configurable user persona controls (sarcasm and chaos, each 0–5).
- Tests for route decisions, local provider serialization, collaboration, readiness, usage accounting, conversation history, rate limits, planner behavior, tool validation, and agent limits. The full local suite (169 tests) and Ruff pass.

## Remaining work

- Execute the complete CI suite on a working GitHub Actions runner and address any failures.
- Add Ollama model selection/download controls in the desktop client.
- Add stronger cost telemetry if cloud providers are ever enabled; request limits are not dollar
  budgets.
- Integrate the service into the ALFRED desktop client with visible provider and cost controls.
- Harden deployment, backups, rate limits, and retention controls before production.
