# Budget and billing

Status: Accepted

## Context
Avoid surprise factory costs.

## Decision
Use the owner's Copilot Business seat and GitHub Free for the public repo.
Set a $50 monthly Actions safety cap and verify actual enforcement.

## Consequences
Public standard runners free under stated plan; AI and other usage may bill
separately, need independent monitoring and limits. Actions minutes charged
to repository owner. Agent Merge AI credits charged to user who enables it
for a PR. Verify actual usage and account policies before relying on either.

## Amendment 2026-12-18: home Mac runners

Owner decision 2026-12-18 (coordinator relay): the Free plan caps hosted
macOS at 5 concurrent jobs. Add the owner's spare Mac as 3 repo-level self-hosted runners, scope B: same-repo PR
iOS shards + nightly `qa-tour` (CodeQL `build` stays hosted: Xcode 26.6 won't run on macOS 27). Accelerator, never dependency: hosted on doubt, unstarted 10 min → hosted.
No secrets, environments or write tokens on it; merge groups, main push and `testflight` stay hosted. Costs: owner
hardware + power; no Actions minutes. Design: [ARCHITECTURE](../ARCHITECTURE.md); setup:
[owner setup](../OWNER-SETUP.md#home-mac-runners).

Sources: [Actions billing](https://docs.github.com/en/billing/concepts/product-billing/github-actions)
and [Agent Merge usage](https://docs.github.com/en/copilot/how-tos/copilot-on-github/use-copilot-agents/watch-and-fix-pull-requests).
