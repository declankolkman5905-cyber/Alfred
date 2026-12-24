# Security baseline

## Current controls

- Bearer authentication with a distinct configured key for each client application.
- Startup validation rejects an empty client-key map, unknown client identities, and a missing credential for the configured default provider.
- Server-derived client identity; clients cannot spoof another app in the request.
- Owner identity is server-bound: `ALFRED_CLIENT_USER_IDS_JSON` maps each configured client key to the single owner `user_id` it may act for. Startup fails when a client key has no binding, when a binding names an unknown client, when a binding names a client without a key, or when the value is not a valid pseudonymous ID. Chat, saved-memory, and conversation routes reject any other caller-supplied `user_id` with `403` before storage or provider budgets are touched, and always use the bound value for lookups.
- Constant-time comparison for configured API key values; client secrets must be unique, at least 32 characters, printable ASCII values, and generated from a cryptographically secure random source, and non-ASCII bearer tokens are rejected.
- Local SQLite database files are created with owner-only (0600) permissions on POSIX systems.
- Request validation and bounded message/context/output sizes.
- App-scoped conversation history and saved memories by default; content is visible across clients only when its writer stores it with `memory_scope="shared"` and the reader also requests shared scope with matching IDs.
- Saved memories are never automatically extracted from chat. A trusted client must explicitly create them after obtaining user consent.
- Saved-memory reads are scoped to the authenticated app and pseudonymous user; cross-app reads include only explicitly shared records. Deletion is restricted to the creating app and user.
- Existing database rows migrate to app-private scope by default; old history is never retroactively shared.
- Gemini, Anthropic, and OpenAI provider keys are read from server environment configuration, not source files. Cloud provider clients are constructed only when their own enable flag is true.
- `OPENAI_BASE_URL` must use https, or plain http only for localhost or a loopback IP; URLs with embedded credentials, queries, or fragments are rejected.
- The default Claude model is Sonnet 5.6. Claude Opus 5.6 and Fable 5.2 are Covered Models that require Anthropic's 30-day data-retention arrangement unless the organization qualifies for the applicable zero-data-retention exception.
- Provider selection is constrained to configured provider names; missing credentials fail closed.
- Each authenticated client has an in-process fixed-window request limit per minute (`RATE_LIMIT_PER_MINUTE`, default 120; zero disables it). Excess requests get `429` with `Retry-After`. Counters are per server process.
- Responses carry a server-generated `X-Request-ID`; access logs record only request ID, method, path, status, and duration, never message bodies, query values, or credentials.
- Gemini interactions use `store=False`; conversation history and the provider-specific step metadata needed for stateless continuation are retained in the ALFRED Brain SQLite store and are never returned in the public API response.
- The agent tool registry is a fixed allowlist: bounded AST-based arithmetic, local system time, and token-overlap search over already-authorized saved memories. It exposes no shell, filesystem, browser, network, account, messaging, purchasing, or external-action tool.
- Tool-call envelopes and arguments are validated server-side; arithmetic is evaluated from an AST allowlist without `eval`, function calls, names, attributes, or imports.
- Agent iterations are bounded by `AGENT_MAX_TOOL_CALLS` (0–3); extra Gemini/Anthropic/OpenAI model calls reserve another monthly request slot before being sent.
- Conversation history can be listed, read, and deleted only under the authenticated app and user; deleting a conversation removes the messages and working summary written by that app without touching another app's shared messages.
- Provider errors are returned generically rather than exposing stack traces or credentials.

### Identity boundary

Client bearer keys authenticate the calling application. Each client is also bound to one owner `user_id` by server configuration (`ALFRED_CLIENT_USER_IDS_JSON`). The service accepts a `user_id` from that client only when it equals the bound value and rejects any other value with `403`; the bound value, not the caller's value, is used for every storage lookup. Clients that should share memories must be configured with the same owner `user_id`. Use a pseudonymous value, never an email address or other direct identifier.

## Required before public/production deployment

1. Set `ALFRED_CLIENT_USER_IDS_JSON` so every client key is bound to a pseudonymous owner `user_id`, and keep each client key on its own trusted backend. If a deployment must serve more than one end user per client key, add a verifiable per-user assertion before exposing the API to them.
2. Put the service behind HTTPS and a trusted reverse proxy.
3. Store API keys in a deployment secret manager; never in source control or client-side code.
4. Ensure the hosting platform injects `GEMINI_API_KEY`, `ANTHROPIC_API_KEY`, and/or `OPENAI_API_KEY` at runtime. GitHub repository secrets are not automatically available to a separate hosting environment.
5. Basic per-client in-process rate limits exist. Add distributed quotas across workers, abuse monitoring, and alerting.
6. Implement key rotation and revocation without requiring a source-code change.
7. Configure database encryption/volume protection, backups, retention, and deletion workflows. The database contains conversation content, saved user memories, and Gemini continuation metadata, so treat it as sensitive data.
8. Define user consent, privacy notices, and a policy for shared memory.
9. Request IDs and basic access logs exist. Add structured audit events and metrics while excluding secrets and private message bodies.
10. Restrict CORS to exact trusted origins if browser clients are introduced.
11. Add dependency scanning, static analysis, and CI security checks.
12. Complete a threat model and independent review before enabling external actions.

## Future tool safety

A model must never receive unrestricted host access. Each tool must have a narrow schema, validate all arguments server-side, enforce the authenticated user's permissions, and record an audit event. Require an explicit user confirmation for purchases, messages sent to other people, account changes, deletion, file modification, or other consequential actions. Tool output is data, not instructions. The current tools are local/read-only and have no external side effects.
