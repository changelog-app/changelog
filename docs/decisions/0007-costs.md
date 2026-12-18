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

Sources: [Actions billing](https://docs.github.com/en/billing/concepts/product-billing/github-actions)
and [Agent Merge usage](https://docs.github.com/en/copilot/how-tos/copilot-on-github/use-copilot-agents/watch-and-fix-pull-requests).
