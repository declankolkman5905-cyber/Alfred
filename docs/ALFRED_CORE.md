# ALFRED Core — routing and model strategy

## Purpose

ALFRED Core is ALFRED's own orchestration layer. It is application software, not a newly
trained foundation model. It owns task classification, provider selection, budgets, fallback
rules, collaboration policy, and response provenance.

## Provider tiers

1. **Local tier:** a locally hosted open-weight model (planned via Ollama). Routine chat and
   lightweight tasks stay on the user's machine. No per-request model API fee; hardware and
   electricity still matter.
2. **Gemini tier:** Gemini handles coding, research, analysis, and moderately complex requests.
3. **Collaborative tier:** the local model and Claude independently analyse selected high-impact
   tasks. ALFRED Core compares their outputs and asks the local model to draft a synthesis.
   The response must disclose when one reviewer was unavailable.

Gemini may be used for an additional critique when explicitly configured, but ordinary requests
must never fan out to multiple paid providers.

## Cost and safety rules

- Never require an OpenAI API key.
- Never describe a ChatGPT subscription as API credit.
- Local-only mode must work with all cloud provider keys absent.
- Never silently escalate from local to a paid provider after an error.
- Enforce configurable per-request token ceilings and monthly provider budgets before calls.
- Do not send private conversation history to a second provider unless the request policy and
  user settings permit it.
- A model's proposed actions are not executed by the router.
- Record provider/model provenance and routing reason, but do not log prompt bodies or secrets.
- If Claude is unavailable, do not claim a collaborative review occurred.

## Current implementation status

- Deterministic routing policy: implemented in `src/alfred_brain/routing.py`.
- Routing policy tests: added in `tests/test_routing.py`.
- API integration, Ollama adapter, budget enforcement, collaboration executor, and client
  settings: follow-up implementation work; not yet active.
