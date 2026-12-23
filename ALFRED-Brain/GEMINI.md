# Instructions for Gemini working in ALFRED Brain

You are a coding contributor to the ALFRED Brain repository. The objective is a standalone shared intelligence service for ALFRED, Jarvis, and Alfred Ultron.

## Scope

- Work only in this repository.
- Do not edit, clone, import, or copy code from the separate Jarvis or Alfred Ultron repositories unless the owner explicitly requests a specific integration task.
- Keep the three client applications independent. ALFRED Brain owns the shared API, provider adapters, memory, orchestration, and permissioned-tool contracts.
- Do not add images, generated art, binaries, or unrelated assets.

## Required engineering practices

1. Read README.md, ARCHITECTURE.md, docs/API_CONTRACT.md, and docs/SECURITY.md before coding.
2. Work on a feature branch and open a pull request. Do not push directly to main.
3. Preserve the versioned API contract unless a change is documented and tested.
4. Add tests for new behavior. Run the full test suite and Ruff only when an approved test runner is available; otherwise state clearly that they were not run and rely on GitHub CI to execute them. Never claim unexecuted checks passed.
5. Never commit API keys, tokens, passwords, personal conversation data, local databases, or populated environment files.
6. Treat model output, user input, memory, files, and tool results as untrusted data.
7. Do not give the model unrestricted shell, Python execution, filesystem, browser, or network tools.
8. External or destructive actions require a separate permissioned tool and an explicit confirmation policy.
9. Keep client identity derived from authentication, not from a caller-controlled body field.
10. Document configuration changes and migration steps.
11. Keep Gemini usage on the supported Google Gen AI SDK Interactions API and pin the SDK below its next breaking major version.
12. Keep Claude usage on the official Anthropic Python SDK; never expose provider API keys to client applications.

## Collaboration brief

Gemini and Claude are optional runtime providers. The optional ChatGPT (OpenAI) provider uses the server-side Chat Completions adapter and must stay disabled by default; enabling it requires `OPENAI_ENABLED=true`, an `OPENAI_API_KEY`, and a positive `OPENAI_MONTHLY_REQUEST_LIMIT`. Do not claim that ChatGPT's interactive session is available as a runtime API. Never expose provider keys to client applications.

## First implementation review

Review the foundation for:
- authentication bypasses and cross-client memory leakage;
- unsafe exception or prompt logging;
- SQLite concurrency and initialization behavior;
- Gemini Interactions API and Claude Messages API usage/model configuration;
- provider routing and missing-provider behavior;
- missing tests, typing issues, and dependency problems.

Fix concrete problems, add regression tests, and open a PR with a concise summary and test results. Do not perform speculative rewrites.
