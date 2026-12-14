# Factory review and release

Status: Accepted

## Context
Owner directs product decisions. Factory handles routine work.

## Decision
Owner approves plans, not PRs. Each idea gets one plan with
architecture/simplicity, design/accessibility, security/privacy and test
checklist reviews. Cross-family GPT, Gemini and Claude council reserved for
one-way doors. Fully checked PRs auto-merge; merges enter batched TestFlight
releases, subject to independently verified security controls.

## Consequences
Walking skeleton preceded full safeguards: synthetic inputs, no
agent-accessible secrets, rulesets did not enforce its merge policy. Owner
made repository public after scan recorded in 0003. Later rollout and
remaining gates: [ADR 0011](0011-iterative-factory.md). Factory must meet
remaining threat-model gates before relying on its controls. Council
deferred until cross-family execution verified.
