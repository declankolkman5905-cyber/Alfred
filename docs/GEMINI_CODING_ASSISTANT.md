# Gemini CLI coding assistant

This repository includes Google's official Gemini CLI GitHub Action, adapted for ALFRED Brain.

## Read-only review

After this setup pull request is merged into the default branch and GitHub Actions runners are available, comment on an issue or pull request as the repository owner:

`@gemini-cli Review PR #1 in depth. Focus on API security, conversation and saved-memory isolation, shared-memory consent, memory deletion and quotas, saved-memory prompt-injection boundaries, provider SDK behavior, SQLite lifecycle, dependency risk, tests, and CI. Report findings with file paths and line references. Do not change files.`

Gemini will inspect the code and post findings or a plan. Planning is read-only apart from the review/plan comment.

## Authorizing code changes

If Gemini proposes a plan, copy the exact comment ID or its full permalink. The owner must reply:

`@gemini-cli /approve <comment-id-or-full-comment-permalink>`

A bare approval command is rejected. The approval workflow checks the comment author, exact repository issue/PR, original plan author, unedited body, and creation time before writing a verified approval record.

## Code-writing safety switch

Code-writing is **disabled by default**. This is intentional: the GitHub Actions token needs repository contents write permission to create a feature branch and update files, and prompt instructions by themselves are not branch protection.

Before enabling the write workflow:

1. In GitHub repository Settings, protect `main` with a branch ruleset or branch-protection rule that requires pull requests and blocks direct updates. The protections must apply to GitHub Actions as well as normal users.
2. Confirm direct pushes to `main` are rejected.
3. In Settings → Secrets and variables → Actions → Variables, create `GEMINI_CODE_WRITES_ENABLED` with value `true`.

Until that repository variable is enabled, an approval request only posts a note explaining the prerequisites; Gemini makes no code changes. The separate execution job is designed to create a feature branch and open a draft PR. It does not merge or deploy.

For work on the initial Brain implementation, Gemini must base its feature branch on `feature/brain-v1-foundation` and target that same branch in its draft PR. It must not base changes on `main`, because the implementation is still in PR #1.

## Permissions and guardrails

- Only owner-authored comments beginning with `@gemini-cli` trigger the assistant.
- Planning has read-only GitHub tools plus the ability to post one plan/review comment.
- Execution is gated by a separately verified plan and the repository-level write-enable variable.
- Gemini's general core tools are disabled. It receives only a narrow GitHub MCP tool allowlist.
- The workflow uses the existing `GEMINI_API_KEY` Actions secret; no API key is committed.
- Gemini is instructed to work only in this ALFRED Brain repository, never the separate Jarvis or Alfred Ultron repositories.
- Gemini cannot merge or deploy. A separate human review and successful CI remain required.

## Version pins

The workflows pin Google's `run-gemini-cli` Action to release commit `f77273f4c914e4bf38440cf36a0369cb64a37489` (v0.1.22) and the Gemini CLI package to `0.74.1`. These are two different version numbers.
