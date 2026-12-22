# ALFRED Brain

ALFRED Brain is the independent intelligence service intended to sit behind **ALFRED**, **Jarvis**, and **Alfred Ultron**. Each application remains a separate product; they connect to this shared service through a stable, authenticated API.

## What it will provide

- A consistent assistant persona and orchestration layer.
- Gemini-powered conversation in the first runtime release.
- Conversation memory with application-scoped isolation and an explicit shared namespace.
- A provider interface so additional model backends can be added without changing the client applications.
- A permissioned tool layer in a later phase. The model must not receive unrestricted shell, filesystem, or network access.
- Auditable, authenticated requests from each connected application.

## Current status

This repository is the foundation, not a finished assistant. The first implementation milestone is a secure FastAPI service with Gemini integration, SQLite conversation storage, health checks, and tests. Voice, long-term semantic memory, external tools, browser control, and desktop automation are later milestones.

## Quick start

1. Use Python 3.12 or newer.
2. Copy `.env.example` to `.env`.
3. Set a Gemini API key and generate separate high-entropy API keys for each client application.
4. Install the project and run the API:

```bash
python -m venv .venv
source .venv/bin/activate
pip install -e ".[dev]"
uvicorn alfred_brain.main:app --reload
```

Never commit `.env`, API keys, tokens, database files, or personal conversation exports.

## Client applications

The API authenticates each client using a distinct bearer key. The authenticated key determines the client identity; clients cannot claim to be another application in the request body.

- `alfred`
- `jarvis`
- `ultron`

The same stable pseudonymous `user_id` and `conversation_id` can be used with `memory_scope="shared"` when the user explicitly wants a shared conversation. Otherwise, memory stays isolated to the calling application.

## Model collaboration

Gemini is the first runtime model provider. ChatGPT is being used as an engineering, architecture, and review partner during development. This ChatGPT session is not itself a callable runtime endpoint; using an OpenAI model from the deployed service would require a separately configured OpenAI API integration and credentials.

## Development

Read [ARCHITECTURE.md](ARCHITECTURE.md), [docs/API_CONTRACT.md](docs/API_CONTRACT.md), [docs/SECURITY.md](docs/SECURITY.md), and [GEMINI.md](GEMINI.md) before changing the service.
