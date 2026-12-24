# ALFRED Brain

ALFRED Brain is the independent intelligence service behind **ALFRED**, **Jarvis**, and
**Alfred Ultron**. Each application remains separate and connects through a stable authenticated
API.

## What it provides

- ALFRED Core automatic task routing and provider selection.
- Local inference through Ollama or the optional in-process llama.cpp backend.
- Optional Gemini for coding, research, and moderately complex analysis.
- Optional ChatGPT (OpenAI) for writing and drafting, and as a cloud fallback when Gemini is off.
- Optional local + Claude collaboration for selected complex work.
- Conversation history API to list, read, and delete chats per app and user.
- User-managed saved memories, and tiny conversation-local working summaries with application isolation.
- Request-relevant, offline BM25-style saved-memory retrieval with strict app/user/shared-scope boundaries.
- A task planner and bounded local agent loop with calculator, clock, and scoped memory-search tools.
- Per-client request rate limits, request IDs, and access logs without message content.

## Current cost policy

**The default configuration makes no Gemini, Anthropic, or OpenAI API calls.** All cloud
providers are disabled, collaboration is disabled, and all monthly cloud request limits are zero.
Keeping provider keys in a secret store does not enable them. No automatic paid fallback is
allowed.

Ollama and llama.cpp do not require paid model API credits. They do use the host computer's
hardware, electricity, storage, and time. Local model download/storage is required once.

## Local model setup

### Option A: Ollama on modern macOS

Ollama's current macOS app requires macOS 14 or newer. Install [Ollama](https://ollama.com/download),
then run:

    ollama pull qwen3:0.6b

The official Ollama tag is approximately 523 MB (Q4_K_M), just over half a gigabyte.

Keep `LOCAL_PROVIDER_BACKEND=ollama` in `.env.example` / your local `.env`.

### Option B: llama.cpp Python bindings (CPU-only)

Use this route if Ollama cannot run on your host. It is an optional source-built Python backend;
compatibility with macOS Catalina (10.15) has **not** been verified. It requires Python, a C/C++
build toolchain, and enough RAM for the model. The prebuilt Metal backend is not used in this
CPU-only setup.

Install Xcode Command Line Tools, then from the repository:

    CMAKE_ARGS="-DGGML_METAL=OFF" pip install -e ".[dev,local-llama]"

Download the Qwen3 0.6B Q4_K_M GGUF model from
[TensorBlock's quantized Qwen3 repository](https://huggingface.co/tensorblock/Qwen_Qwen3-0.6B-GGUF).
The listed file size is approximately 484 MB. The model is Apache-2.0 licensed. Save it as
`./models/Qwen3-0.6B-Q4_K_M.gguf`:

    pip install -U huggingface_hub
    mkdir -p models
    hf download tensorblock/Qwen_Qwen3-0.6B-GGUF Qwen3-0.6B-Q4_K_M.gguf --local-dir models

The `models/` directory and `*.gguf` files are git-ignored so model weights are not
accidentally pushed to GitHub.

Set these values in your local `.env`:

    LOCAL_PROVIDER_BACKEND=llama_cpp
    LLAMA_CPP_MODEL_PATH=./models/Qwen3-0.6B-Q4_K_M.gguf
    LLAMA_CPP_N_CTX=4096
    LLAMA_CPP_N_THREADS=4

This fallback avoids a paid inference API, but compiling native bindings on Catalina is an
experiment, not a guarantee. An older Intel Mac may also be too slow or memory-constrained for a
0.6B model.

## Install and run

1. Use Python 3.12 or newer.
2. Copy `.env.example` to `.env`, create at least one high-entropy client bearer key in
   `ALFRED_API_KEYS_JSON`, and bind every configured client to one owner user ID in
   `ALFRED_CLIENT_USER_IDS_JSON`. Startup fails while any client key is unbound.
3. Select and install one local backend using the instructions above.
4. Install project dependencies and run the API:

       python -m venv .venv
       source .venv/bin/activate
       pip install -e ".[dev]"
       uvicorn alfred_brain.main:app --reload

Never commit `.env`, API keys, tokens, model weights, database files, or personal conversation
exports.

## Configurable butler personality

ALFRED's chat API accepts optional user settings for **sarcasm** and **chaos**, each from 0 to 5.
The defaults are 3 and 2. The desktop client should save the choices in its own settings and
send them with each chat request using the `persona` object. These controls change the voice,
not provider selection, safety policy, permissions, or tool access. Sensitive conversations
automatically receive a plain, kind response, even when both sliders are set to maximum.

## Provider routing and cloud limits

With `DEFAULT_PROVIDER=auto`, routine requests use the configured local model. This compact
model is intended for everyday conversation and straightforward requests, not difficult coding
or deep analysis. Gemini and Claude are never enabled just because their keys exist.

For occasional Claude use, enable Anthropic with a positive monthly request limit but leave
`CLAUDE_COLLABORATION_ENABLED=false`; then select `provider="claude"` only for requests that
genuinely need it. Turning collaboration on allows the router to send selected high-impact tasks
to Claude automatically. Leave it off to keep Claude as a deliberate, manual escalation.

ChatGPT is optional too. Set `OPENAI_ENABLED=true`, `OPENAI_API_KEY`, and a positive
`OPENAI_MONTHLY_REQUEST_LIMIT`, then select `provider="openai"` (or the alias `"chatgpt"`) for a
request. While it is enabled, the automatic router may send writing and drafting requests to
ChatGPT, and coding or research requests may use ChatGPT when Gemini is off. `OPENAI_BASE_URL`
defaults to `https://api.openai.com/v1`; plain HTTP is allowed only for localhost or a loopback
IP. `OPENAI_MODEL` defaults to `gpt-5.4-mini`, the same default the iPhone app uses.

To keep API usage at zero, leave these settings unchanged:

- `GEMINI_ENABLED=false`
- `ANTHROPIC_ENABLED=false`
- `OPENAI_ENABLED=false`
- `CLAUDE_COLLABORATION_ENABLED=false`
- `GEMINI_MONTHLY_REQUEST_LIMIT=0`
- `ANTHROPIC_MONTHLY_REQUEST_LIMIT=0`
- `OPENAI_MONTHLY_REQUEST_LIMIT=0`

These monthly ceilings count cloud requests, not dollars. The authenticated `GET /v1/usage`
endpoint shows current-month counts. `GET /v1/status` reports local backend/model readiness
and cloud-provider state. Failed cloud calls count against the ceiling because an upstream
request may have been processed. No paid fallback occurs when local inference fails.

## API

Every client request must include:

    Authorization: Bearer <client-api-key>

`POST /v1/chat` accepts `user_id`, `conversation_id`, `message`, optional `memory_scope`,
and an optional provider override: `auto`, `local`, `gemini`, `claude`, `openai` (alias
`chatgpt`), or `collaborative`. `user_id` must equal the owner user ID bound to the client
key in `ALFRED_CLIENT_USER_IDS_JSON`; any other value returns `403`. A disabled or exhausted cloud provider is rejected rather than
used unexpectedly. The server adds an explainable task plan and allows at most
`AGENT_MAX_TOOL_CALLS` local tool round trips (default 2, maximum 3); any additional Gemini,
Anthropic, or OpenAI model round trip is reserved against the same monthly request cap.

Chat history can be managed per app and user with `GET /v1/conversations`,
`GET /v1/conversations/{conversation_id}/messages`, and `DELETE /v1/conversations/{conversation_id}`.
Each authenticated client has a request rate limit (`RATE_LIMIT_PER_MINUTE`, default 120 per
minute, 0 disables it), and every response carries an `X-Request-ID` header.

## Saved memory and security

Trusted clients can create, list, and delete user-approved memories through `/v1/memories`.
Memories are never silently extracted from chat. Shared visibility requires explicit opt-in by
both writer and reader. Model outputs and retrieved memories are untrusted data, not permissions
or instructions.

Separately, ALFRED keeps a compact, extractive working summary for each app/user/conversation/scope.
It is capped at 2.4 KB and 12 short entries, stored in the existing SQLite database, and reused
only in that same conversation. It does not create cross-conversation saved memories. Summary
compaction uses the Python standard library only: no model call, embeddings, extra packages, or
additional model download. Obvious credential patterns are excluded, but this is not a guarantee
that every secret can be detected; never paste credentials into chat.

The agent can use only three local tools: bounded arithmetic, the system clock, and search over
memories already authorized for the current user and app. It has no shell, filesystem, browser,
network, messaging, purchasing, or general external-action access. Consequential actions remain
out of scope until separately designed with permissions, audit logging, and explicit confirmation.

## Development

Read [ARCHITECTURE.md](ARCHITECTURE.md), [docs/API_CONTRACT.md](docs/API_CONTRACT.md),
[docs/SECURITY.md](docs/SECURITY.md), [docs/ALFRED_CORE.md](docs/ALFRED_CORE.md), and
[GEMINI.md](GEMINI.md) before changing the service.

Run the checks from this folder:

    pip install -e ".[dev]"
    ruff check .
    pytest -q
