# Gemini CLI coding assistant

This repository includes Google's official Gemini CLI GitHub Action, adapted to ALFRED Brain's security boundaries.

## How to ask Gemini for help

After this setup pull request is merged into the default branch, comment on an issue or pull request as the repository owner:

`@gemini-cli Review PR #1 in depth. Focus on the CI failure, provider SDK compatibility, API authentication, memory isolation, SQLite lifecycle, and test coverage. Read the diff and repository instructions. Propose a prioritized plan with concrete file paths and acceptance criteria. Do not change files yet.`

Gemini responds with a plan. Review it carefully. To authorize the proposed code changes, reply with:

`@gemini-cli /approve <plan-comment-link-or-id>`

Gemini is then allowed to create a separate feature branch, edit repository files through the GitHub API, and open a pull request. It cannot merge that PR or write to the default branch.

## Permissions and guardrails

- Only comments from the repository owner that begin with `@gemini-cli` trigger the workflow.
- Planning is read-only. Code changes require the separate `/approve` command.
- The code-writing workflow has only the GitHub API tools needed to create a branch, update files, and open a pull request.
- The workflows disable Gemini CLI's built-in core tools and do not grant a general shell, browser, or filesystem tool.
- The action uses the existing `GEMINI_API_KEY` repository Actions secret. The key is not stored in the repository.
- Gemini is instructed to work only in this ALFRED Brain repository and never modify the separate Jarvis or Alfred Ultron repositories.
- Gemini changes remain subject to CI and human review. It cannot merge or deploy.

The workflows are based on Google's official assistant examples. They pin the patched `run-gemini-cli` Action to release commit `f77273f4c914e4bf38440cf36a0369cb64a37489` (v0.1.22) and pin the Gemini CLI package separately to stable version `0.74.1`. These are two different version numbers.
