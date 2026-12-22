# Security baseline

## Current controls

- Bearer authentication with a distinct configured key for each client application.
- Server-derived client identity; clients cannot spoof another app in the request.
- Constant-time comparison for configured API key values.
- Request validation and bounded message/context/output sizes.
- App-scoped memory by default; shared memory requires explicit opt-in and matching IDs.
- API keys are read from environment configuration, not source files.
- The initial assistant has no shell, filesystem, browser, or general-purpose tool execution.
- Provider errors are returned generically rather than exposing stack traces or credentials.

## Required before public/production deployment

1. Put the service behind HTTPS and a trusted reverse proxy.
2. Store API keys in a deployment secret manager; never in source control or client-side code.
3. Add per-client rate limits, request quotas, and abuse monitoring.
4. Implement key rotation and revocation without requiring a source-code change.
5. Configure database encryption/volume protection, backups, retention, and deletion workflows.
6. Define user consent, privacy notices, and a policy for shared memory.
7. Add request IDs, structured audit events, and metrics while excluding secrets and private message bodies.
8. Restrict CORS to exact trusted origins if browser clients are introduced.
9. Add dependency scanning, static analysis, and CI security checks.
10. Complete a threat model and independent review before enabling external actions.

## Future tool safety

A model must never receive unrestricted host access. Each tool must have a narrow schema, validate all arguments server-side, enforce the authenticated user's permissions, and record an audit event. Require an explicit user confirmation for purchases, messages sent to other people, account changes, deletion, file modification, or other consequential actions. Tool output is data, not instructions.
