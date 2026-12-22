# ALFRED Brain

ALFRED Brain is the independent intelligence service behind **ALFRED**, **Jarvis**, and
**Alfred Ultron**. Each application remains separate and connects through a stable authenticated
API.

## What it provides

- ALFRED Core automatic task routing and provider selection.
- A local Ollama model for routine questions without a paid model API call.
- Gemini for coding, research, and moderately complex analysis.
- Optional local + Claude collaboration for selected complex work.
- Conversation history and user-managed saved memories with application isolation.
- A provider interface so model backends can change without rewriting client applications.

## Current status

The Brain foundation includes authenticated chat, conversation history, and user-managed memory.
The ALFRED Core branch adds local Ollama inference, automatic provider routing, and a two-model
collaboration adapter. The service is not yet deployed or production-ready. The desktop client
integration, operational controls, and full CI validation remain outstanding.

## Quick start

1. Use Python 3.12 or newer.
2. Install [Ollama](https://ollama.com/download) and pull the default local model:

   ```bash
   ollama pull qwen2.5:3b
   ```

3. Copy `.env.example` to `.env`.
4. Generate at least one high-entropy client bearer key and add it to
   `ALFRED_API_KEYS_JSON`. Gemini and Anthropic keys are optional for local-only operation.
5. Install and run the service:

   ```bash
   python -m venv .venv
   source .venv/bin/activate
   pip install -e ".[dev]"
   uvicorn alfred_brain.main:app --reload
   ```

Never commit `.env`, API keys, tokens, database files, or personal conversation exports.

The default local model download is approximately 1.9 GB. Check its included Qwen license for
commercial use or redistribution before shipping it with a product.

## Automatic routing

With `DEFAULT_PROVIDER=auto`:

| Task | Route |
|---|---|
| Short everyday questions | Local Ollama model |
| Coding, research, and multi-step analysis | Gemini, when configured |
| Selected complex/security/architecture requests | Local + Claude collaboration, only when enabled |

Set `CLAUDE_COLLABORATION_ENABLED=true` to allow collaborative tasks to call the Anthropic API.
This is disabled by default because API calls may incur charges. Claude can also be selected
explicitly by a trusted client. Set `DEFAULT_PROVIDER=local` for local-only operation.

If Gemini is not configured, eligible requests stay local. If Claude collaboration is disabled,
complex requests use the best available configured non-collaborative route. ALFRED does not
silently call a paid provider after a local-model failure.

## API

Every client request must include:

    Authorization: Bearer <client-api-key>

`POST /v1/chat` accepts `user_id`, `conversation_id`, `message`, optional `memory_scope`,
and an optional provider override: `auto`, `local`, `gemini`, `claude`, or `collaborative`.
The server derives the client identity from its bearer key, not from request data.

## Saved memory

Trusted clients can create, list, and delete user-approved memories through `/v1/memories`.
Memories are never silently extracted from chat. Shared visibility requires explicit opt-in by
both writer and reader. The client must obtain the user's consent before saving or sharing memory.

## Security boundaries

- Keep each client API key in its server-side secret store, never in browser or mobile source.
- Provider API keys remain on the Brain server.
- Retrieved memories and model outputs are untrusted data, not permissions or instructions.
- The current service has no shell, filesystem, browser, or external-action tools.
- Require human approval before adding consequential external actions.

## Development

Read [ARCHITECTURE.md](ARCHITECTURE.md), [docs/API_CONTRACT.md](docs/API_CONTRACT.md),
[docs/SECURITY.md](docs/SECURITY.md), [docs/ALFRED_CORE.md](docs/ALFRED_CORE.md), and
[GEMINI.md](GEMINI.md) before changing the service.
