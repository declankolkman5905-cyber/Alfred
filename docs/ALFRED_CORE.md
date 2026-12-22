# ALFRED Core — routing and model strategy

## Purpose

ALFRED Core is ALFRED's orchestration layer. It is application software, not a newly trained
foundation model. It owns task classification, provider selection, collaboration policy, and
response provenance.

## Provider tiers

1. **Local tier:** Ollama serves a local open-weight model (default `qwen2.5:3b`). It handles
   routine questions without sending prompts to a paid model API. Install Ollama and pull the
   model with `ollama pull qwen2.5:3b`. The model download is approximately 1.9 GB. Review the
   model's Qwen license before commercial redistribution or use.
2. **Gemini tier:** Gemini handles coding, research, analysis, and moderately complex requests
   when its API key is configured.
3. **Collaborative tier:** the local model and Claude independently analyse selected high-impact
   tasks. ALFRED Core compares both outputs and asks the local model to synthesize the final
   response. This tier is opt-in via `CLAUDE_COLLABORATION_ENABLED=true` because Claude API
   requests can incur charges.

## Routing and cost rules

- No OpenAI API key or ChatGPT subscription is required.
- `DEFAULT_PROVIDER=auto` selects a tier based on the task classifier.
- Local-only operation works without Gemini or Anthropic API credentials.
- Claude collaboration is disabled by default; enabling it explicitly permits selected
  collaborative tasks to call Anthropic's API.
- An unavailable local or cloud provider does not silently trigger a different paid provider.
- `MAX_OUTPUT_TOKENS` caps generated output for each provider call.
- Model outputs are untrusted data; the orchestrator does not grant tools or permissions.
- Conversation prompts are sent to Claude only for explicit Claude requests or when
  collaboration is enabled and the classifier selects that tier.
- Responses identify the provider, model, and routing reason.

## Implemented in this branch

- Deterministic task classifier and availability resolver.
- Ollama HTTP provider using the local `/api/chat` endpoint.
- Gemini and Claude provider adapters from the Brain foundation.
- Two-model collaborative provider: local + Claude analyses in parallel, local synthesis.
- Automatic routing in `POST /v1/chat`, including explicit provider overrides.
- Tests for route decisions, local provider serialization, and collaboration behavior.

## Remaining work

- Execute the complete CI suite on a working GitHub Actions runner.
- Add an owner-facing setup flow for Ollama installation and model selection.
- Add rolling usage accounting and a configurable monthly Anthropic/Gemini budget.
- Add a model download/availability check and expose readiness separately from liveness.
- Integrate the API into the ALFRED desktop client and add visible provider/routing controls.
- Harden deployment, backups, request rate limits, and retention controls before production.
