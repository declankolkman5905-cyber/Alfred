# ALFRED Brain

ALFRED Brain is the independent intelligence service intended to sit behind **ALFRED**, **Jarvis**, and **Alfred Ultron**. Each application remains a separate product; they connect to this shared service through a stable, authenticated API.

## What it provides

- A consistent assistant persona and provider-routing foundation.
- Gemini Helium as the default everyday model provider, through Google's Interactions API.
- Claude Sonnet 5.6 as an explicitly selectable reasoning and coding specialist.
- Conversation history plus user-managed saved memories, with application-scoped isolation and explicit shared visibility.
- A provider interface so additional model backends can be added without changing the client applications.
- A permissioned tool layer and task orchestration are planned for later phases. The runtime currently has no shell, filesystem, browser, or external-action tools.

## Current status

The v0.4 foundation adds authenticated saved-memory create/list/delete endpoints and bounded retrieval into chat context. Memories are stored only when a trusted client explicitly posts them; ALFRED does not silently turn conversations into permanent facts. The service is not yet deployed or production-ready. Voice, semantic search/embeddings, external tools, browser control, and desktop automation remain later milestones.

## Quick start

1. Use Python 3.12 or newer.
2. Copy `.env.example` to `.env`.
3. Set the Gemini and/or Anthropic API key. Generate separate high-entropy API keys for each client application. The service validates configuration at startup and refuses to start without at least one client key and the credential for the selected default provider.
4. Install the project and run the API:

```bash
python -m venv .venv
source .venv/bin/activate
pip install -e ".[dev]"
uvicorn alfred_brain.main:app --reload
```

Never commit `.env`, API keys, tokens, database files, or personal conversation exports.

## Model selection

Gemini is the default when no provider is specified. A client may send `"provider": "claude"` in `POST /v1/chat` to choose Claude for that request. The provider can also be set server-wide with `DEFAULT_PROVIDER`. Claude defaults to `claude-sonnet-5-6`; deployments can override it with `ANTHROPIC_MODEL`. Claude Opus 5.6 and Claude Fable 5.2 are available as higher-end overrides, but Anthropic marks them as Covered Models requiring 30-day data retention unless the organization qualifies for the applicable zero-data-retention arrangement. If a requested provider's key is not configured, the API returns `503`; it does not silently switch models.

## Provider checks and Claude review

The on-demand provider smoke test and Claude review tool are staged in draft PRs #1 and #4. GitHub only exposes a `workflow_dispatch` action after its workflow file exists on the default branch. Merge the small workflow-enablement PR #4 first; that does not merge the Brain service.

Then open **Actions** and select the `feature/brain-v1-foundation` ref:
- **Provider credential smoke test** makes a minimal request to Gemini and Claude and reports only pass/fail plus model IDs. It does not store a conversation in ALFRED Brain. The test may incur small provider API charges.
- **Claude read-only pull-request review** accepts an open PR number, sends a redacted PR diff to Claude, and posts its findings as a comment. It can read repository/PR data and post a comment, but cannot edit files, push commits, merge, or deploy.

Both workflows read their respective keys from repository Actions secrets. Their actual availability and validity are confirmed only when the workflows run.
## Saved memory

Trusted client backends can create a memory with `POST /v1/memories`, list visible memories with `GET /v1/memories`, and delete a memory they created with `DELETE /v1/memories/{memory_id}`. Memories are not extracted automatically from chat. `memory_scope="app"` keeps a memory within its creating app; `memory_scope="shared"` makes it visible to other apps only when those apps also request shared scope and use the same server-derived pseudonymous user ID. Deletion is limited to the creating app and user. The trusted client must obtain the user's consent before saving or sharing a memory.

## Client applications

The API authenticates each client using a distinct bearer key. The authenticated key determines the client identity; clients cannot claim to be another application in the request body.

- `alfred`
- `jarvis`
- `ultron`

The same pseudonymous `user_id` and `conversation_id` can be used with `memory_scope="shared"` when the user explicitly wants shared conversation history. Otherwise, memory stays isolated to the calling application.

## Model collaboration

Gemini and Claude are independent runtime providers. The API selects one provider per request; it does not automatically send every message to both models. This avoids duplicate charges and keeps provider choice explicit. A future orchestrator may ask a second model for a critique on selected tasks, with cost controls and a clear policy.

ChatGPT is an engineering, architecture, and review partner during development, not a callable runtime endpoint from this conversation. Using an OpenAI model in the deployed service would require a separate OpenAI API integration and credentials.

## Development

Read [ARCHITECTURE.md](ARCHITECTURE.md), [docs/API_CONTRACT.md](docs/API_CONTRACT.md), [docs/SECURITY.md](docs/SECURITY.md), and [GEMINI.md](GEMINI.md) before changing the service.
