# ALFRED Brain

ALFRED Brain is the independent intelligence service behind **ALFRED**, **Jarvis**, and
**Alfred Ultron**. Each application remains separate and connects through a stable authenticated
API.

## What it provides

- ALFRED Core automatic task routing and provider selection.
- A local Ollama model for routine questions with no paid model API calls.
- Optional Gemini for coding, research, and moderately complex analysis.
- Optional local + Claude collaboration for selected complex work.
- Conversation history and user-managed saved memories with application isolation.

## Current cost policy

**The default configuration makes no Gemini or Anthropic API calls.** Both cloud providers are
disabled, collaboration is disabled, and both monthly cloud request limits are zero. Keeping
provider keys in a secret store does not enable them. No automatic paid fallback is allowed.

Ollama and the local model do not require paid model API credits. They do use your Mac's hardware,
electricity, storage, and time. The whole service therefore has no guaranteed literal $0 cost in
every environment, but its default inference path does not call paid AI APIs.

## Quick start

1. Use Python 3.12 or newer.
2. Install [Ollama](https://ollama.com/download) and pull the default local model:

   ```bash
   ollama pull qwen2.5:3b
   ```

3. Copy `.env.example` to `.env`.
4. Generate at least one high-entropy client bearer key and add it to
   `ALFRED_API_KEYS_JSON`.
5. Install and run the service:

   ```bash
   python -m venv .venv
   source .venv/bin/activate
   pip install -e ".[dev]"
   uvicorn alfred_brain.main:app --reload
   ```

Never commit `.env`, API keys, tokens, database files, or personal conversation exports.

## Provider routing

With `DEFAULT_PROVIDER=auto`, routine requests use local Ollama. The Gemini tier and
local+Claude collaborative tier are available only after explicit cloud enablement, API-key
configuration, and a positive monthly request limit. Claude collaboration also requires
`CLAUDE_COLLABORATION_ENABLED=true`.

To keep API usage at zero, leave these settings unchanged:

- `GEMINI_ENABLED=false`
- `ANTHROPIC_ENABLED=false`
- `CLAUDE_COLLABORATION_ENABLED=false`
- `GEMINI_MONTHLY_REQUEST_LIMIT=0`
- `ANTHROPIC_MONTHLY_REQUEST_LIMIT=0`

These monthly ceilings count cloud requests, not dollars. The authenticated `GET /v1/usage`
endpoint shows current-month counts. Failed cloud calls count against the ceiling because an
upstream request may have been processed. No paid fallback occurs when local inference fails.

## API

Every client request must include:

    Authorization: Bearer <client-api-key>

`POST /v1/chat` accepts `user_id`, `conversation_id`, `message`, optional `memory_scope`,
and an optional provider override: `auto`, `local`, `gemini`, `claude`, or `collaborative`.
A disabled or exhausted cloud provider is rejected rather than used unexpectedly.

`GET /v1/usage` returns current UTC-month cloud request counters and limits. `GET /v1/status`
reports whether the configured Ollama model is installed and ready, plus cloud enablement and
usage information. Both require client bearer authentication.

## Saved memory and security

Trusted clients can create, list, and delete user-approved memories through `/v1/memories`.
Memories are never silently extracted from chat. Shared visibility requires explicit opt-in by
both writer and reader. Model outputs and retrieved memories are untrusted data, not permissions
or instructions.

The current service has no shell, filesystem, browser, or external-action tools. Require human
approval before adding consequential external actions.

## Development

Read [ARCHITECTURE.md](ARCHITECTURE.md), [docs/API_CONTRACT.md](docs/API_CONTRACT.md),
[docs/SECURITY.md](docs/SECURITY.md), [docs/ALFRED_CORE.md](docs/ALFRED_CORE.md), and
[GEMINI.md](GEMINI.md) before changing the service.
