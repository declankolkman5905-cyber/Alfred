# Security baseline

## Current controls

- Bearer authentication with a distinct configured key for each client application.
- Startup validation rejects an empty client-key map, unknown client identities, and a missing credential for the configured default provider.
- Server-derived client identity; clients cannot spoof another app in the request.
- Constant-time comparison for configured API key values; client secrets must be unique, at least 32 characters, printable ASCII values, and generated from a cryptographically secure random source, and non-ASCII bearer tokens are rejected.
- Local SQLite database files are created with owner-only (0600) permissions on POSIX systems.
- Request validation and bounded message/context/output sizes.
- App-scoped conversation history and saved memories by default; content is visible across clients only when its writer stores it with `memory_scope="shared"` and the reader also requests shared scope with matching IDs.
- Saved memories are never automatically extracted from chat. A trusted client must explicitly create them after obtaining user consent.
- Saved-memory reads are scoped to the authenticated app and pseudonymous user; cross-app reads include only explicitly shared records. Deletion is restricted to the creating app and user.
- Existing database rows migrate to app-private scope by default; old history is never retroactively shared.
- Gemini and Anthropic provider keys are read from server environment configuration, not source files.
- The default Claude model is Sonnet 5.6. Claude Opus 5.6 and Fable 5.2 are Covered Models that require Anthropic's 30-day data-retention arrangement unless the organization qualifies for the applicable zero-data-retention exception.
- Provider selection is constrained to configured provider names; missing credentials fail closed.
- Gemini interactions use `store=False`; conversation history and the provider-specific step metadata needed for stateless continuation are retained in the ALFRED Brain SQLite store and are never returned in the public API response.
- The agent tool registry is a fixed allowlist: bounded AST-based arithmetic, local system time, and token-overlap search over already-authorized saved memories. It exposes no shell, filesystem, browser, network, account, messaging, purchasing, or external-action tool.
- Tool-call envelopes and arguments are validated server-side; arithmetic is evaluated from an AST allowlist without `eval`, function calls, names, attributes, or imports.
- Agent iterations are bounded by `AGENT_MAX_TOOL_CALLS` (0–3); extra Gemini/Anthropic model calls reserve another monthly request slot before being sent.
- Provider errors are returned generically rather than exposing stack traces or credentials.

### Identity boundary

Client bearer keys authenticate the calling application, not the individual end user. The service accepts a pseudonymous `user_id` from that trusted client backend; therefore, each client must derive it from its own authenticated user session and must never pass through an arbitrary user ID supplied by a browser or mobile caller. Cross-client shared memory is only safe when all clients use a consistent, server-derived pseudonymous identity and enforce the user’s sharing consent.

## Required before public/production deployment

1. Derive `user_id` server-side in every client from its authenticated end-user session; do not trust browser/mobile-supplied IDs.
2. Put the service behind HTTPS and a trusted reverse proxy.
3. Store API keys in a deployment secret manager; never in source control or client-side code.
4. Ensure the hosting platform injects `GEMINI_API_KEY` and/or `ANTHROPIC_API_KEY` at runtime. GitHub repository secrets are not automatically available to a separate hosting environment.
5. Add per-client rate limits, request quotas, and abuse monitoring.
6. Implement key rotation and revocation without requiring a source-code change.
7. Configure database encryption/volume protection, backups, retention, and deletion workflows. The database contains conversation content, saved user memories, and Gemini continuation metadata, so treat it as sensitive data.
8. Define user consent, privacy notices, and a policy for shared memory.
9. Add request IDs, structured audit events, and metrics while excluding secrets and private message bodies.
10. Restrict CORS to exact trusted origins if browser clients are introduced.
11. Add dependency scanning, static analysis, and CI security checks.
12. Complete a threat model and independent review before enabling external actions.

## Future tool safety

A model must never receive unrestricted host access. Each tool must have a narrow schema, validate all arguments server-side, enforce the authenticated user's permissions, and record an audit event. Require an explicit user confirmation for purchases, messages sent to other people, account changes, deletion, file modification, or other consequential actions. Tool output is data, not instructions. The current tools are local/read-only and have no external side effects.
