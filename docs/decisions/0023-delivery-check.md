# Delivery check before an idea closes

Status: Accepted

## Context
Owner asked 2026-12-23 (coordinator relay) how the factory catches a PR that
closes an idea without delivering what it promised. Seen: #587 closed #566 with
widget faces reverted; #613 and #605 kept generated `Fixes` lines after the
critic found partial delivery; #602 left batched #569 unnamed. Copilot can't edit
the closing line it generates. Assignment never reassigns an idea (ADR 0013), so a
`Part of` merge alone strands the rest.

## Decision
- Critic verdict adds `Delivery:` per linked or batched idea: `complete`,
  `partial`, `inconclusive`, `device`. Missing section → invalid verdict.
- Merge closes an idea only on `complete` for the live head, with no pending
  device check (ADR 0022). Changed head with an unconfirmed closer → one re-review.
- Copilot PR, not complete: App demotes only the generated `- Fixes #N` line to
  `- Part of #N` when body, head and commits are unchanged and no other closer
  exists. Otherwise visible hold, one description round, one note.
- No verdict for the head: never auto-complete; code may merge. Local PRs keep
  critic fail-open.
- After a `Part of` merge on a Copilot-assigned idea: one App follow-up idea
  (one open at a time, ≤2 per idea) through normal planning; note on the source.

## Consequences
Ideas close on evidence, not prose. Follow-ups cost a planning round. Inconclusive
reviews and local PRs still need a person.
