# ALFRED Core — routing and model strategy

## Purpose

ALFRED Core is ALFRED's orchestration layer. It is application software, not a newly trained
foundation model. It owns task classification, provider selection, collaboration policy, and
response provenance.

## $0 API-cost default

The default configuration is local-only:

- Ollama serves the local open-weight model (`qwen2.5:3b` by default).
- `GEMINI_ENABLED=false`.
- `ANTHROPIC_ENABLED=false`.
- `CLAUDE_COLLABORATION_ENABLED=false`.
- `GEMINI_MONTHLY_REQUEST_LIMIT=0`.
- `ANTHROPIC_MONTHLY_REQUEST_LIMIT=0`.
- `DEFAULT_PROVIDER=auto`.

Keeping Gemini or Anthropic keys in GitHub Secrets does not enable their use. ALFRED does not
construct their provider clients unless their separate enable flags are switched on. No paid
provider is used as a fallback when local inference fails.

Ollama software and local model inference do not require model API credits. The Mac still uses
electricity, storage, memory, and processing time; a model download is required once. This is
not a promise that the whole machine or deployment has literally zero operating cost.

## Provider tiers

1. **Local tier:** Ollama serves the local model. Install Ollama and pull the model with
   `ollama pull qwen2.5:3b`. It handles routine questions without sending prompts to a paid
   model API.
2. **Gemini tier:** optional. Enable only by setting `GEMINI_ENABLED=true`, providing
   `GEMINI_API_KEY`, and choosing a positive `GEMINI_MONTHLY_REQUEST_LIMIT`.
3. **Collaborative tier:** optional. Enable Anthropic with `ANTHROPIC_ENABLED=true`, supply
   `ANTHROPIC_API_KEY`, set a positive `ANTHROPIC_MONTHLY_REQUEST_LIMIT`, and explicitly set
   `CLAUDE_COLLABORATION_ENABLED=true`. The local model and Claude independently analyse a
   selected task; the local model synthesizes the final response. This uses Anthropic API
   capacity and may incur charges.

## Routing and cost controls

- No OpenAI API key or ChatGPT subscription is required.
- Cloud keys alone do not enable a provider.
- A zero monthly request limit blocks all cloud calls.
- Monthly counters are stored in SQLite and reserved atomically before a paid request.
- Concurrent requests cannot all slip through the same remaining request slot.
- Failed and timed-out cloud requests still count against the request cap because the upstream
  provider may have processed the request.
- `MAX_OUTPUT_TOKENS` caps generated output for each provider request.
- The authenticated `GET /v1/usage` endpoint displays current-month request counts and caps.
- These are request-count ceilings, not dollar-denominated billing meters. They do not account
  for differing input/output token prices or provider-side SDK retries.
- When an automatic cloud route hits its configured request cap, ALFRED stays local. An
  explicitly requested cloud route returns HTTP 429 at the cap.
- A failed local model call never silently triggers a paid provider.
- Model outputs are untrusted data; the orchestrator does not grant tools or permissions.
- Responses identify the provider, model, and routing reason.

## Implemented in this branch

- Deterministic task classifier and availability resolver.
- Ollama HTTP provider using the local `/api/chat` endpoint.
- Gemini and Claude adapters, instantiated only after explicit enablement.
- Two-model collaborative provider: local + Claude analyses in parallel, local synthesis.
- Automatic routing in `POST /v1/chat`, including explicit provider overrides.
- Atomic monthly request ceilings and authenticated usage reporting.
- Tests for route decisions, local provider serialization, collaboration, and usage accounting.

## Remaining work

- Execute the complete CI suite on a working GitHub Actions runner and address any failures.
- Add local model download/selection controls to the desktop client; authenticated Ollama readiness checks are implemented.
- Add stronger cost telemetry if cloud providers are ever enabled; request limits are not dollar
  budgets.
- Integrate the service into the ALFRED desktop client with visible provider and cost controls.
- Harden deployment, backups, rate limits, and retention controls before production.
