# Mac builder pilot

Status: Accepted, pilot

## Context
Copilot cloud agent builds on Linux, can't compile or run app. App changes: 2.3 failed
iPhone rounds each, median 8.4 h opened to merged. Changes from sessions on a Mac: almost none failed.
Owner approved 2026-12-26 (#771, from chat): pilot where a planned idea is built, tested and
made mergeable by one agent on a free Mac. Planning, review and release stay.
Agent with a shell would sit next to `COPILOT_GITHUB_TOKEN`, so key's reach comes first.

## Decision
- `mac-builder.yml`: `workflow_dispatch`, `main`, owner's account only. No label, state or
  assignment; controller, planner, review unchanged.
- `key-check` (Linux): `copilot_key_check.py` probes other permissions with requests that
  create nothing. One probe per permission a personal key can hold, on this
  repository and every public one of key's owner. Only GitHub's explicit
  "Resource not accessible by personal access token" passes; throttling, disabled feature, 404,
  failed list all fail. Prints permission names and statuses, never key, names or responses.
- Not testable, GitHub says "not found" with or without permission: environments, starting or stopping an
  existing codespace, discussions, merge queues. A key with Copilot Requests must
  [belong to a personal account](https://docs.github.com/en/copilot/how-tos/copilot-cli/set-up-copilot-cli/authenticate-copilot-cli)
  and a fine-grained key [reaches one owner's repositories only](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens),
  so it can't change this organization's repository: gaps reach only that account's own repositories.
- Mac job: separate PR, only after `key-check` passes. It amends this ADR.
- Invariants pin the one job, its secret, permissions, owner check.

## Consequences
Check fails → no Mac job, owner decides about the key. No key created or widened.
