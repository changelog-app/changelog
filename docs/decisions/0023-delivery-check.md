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
- Critic judges each linked or batched idea against its plan, owner decision
  and source acceptance criteria (verified issue text the plan came from; a
  plan can't drop a promise). Verdict adds `Delivery:`: `complete`, `partial`,
  `inconclusive`. Missing section → invalid verdict.
- Merge closes an idea only on `complete` from a full review (nothing cut or
  unverified) of the live head. Any new head → one re-review; older verdict,
  truncated or missing evidence never confirms. A verdict that holds an idea acts on final evidence only: it waits
  for green required checks; given before they went green (no captures yet,
  #631/#626) → one re-review of that head, ≤30 min wait.
- Criterion only a real iPhone, real push included, can show ([owner 2026-12-27, from chat](https://github.com/changelog-app/changelog/pull/786#issuecomment-8133288048)):
  `complete` once the code does it and everything testable without one is tested. Nobody
  is ever asked for a step that deletes data on a phone; that check runs on simulators.
  Decided by factory ([#786](https://github.com/changelog-app/changelog/pull/786#issuecomment-8133288360)):
  same for a criterion only a deploy can show, because the deploy runs and proves itself after merge.
- Copilot PR, not complete: App demotes only the generated `- Fixes #N` line to
  `- Part of #N` when body, head and commits are unchanged and no other closer
  exists, then removes Copilot's Development link to N with GitHub's
  `removeCloseIssueReferences` (#613, coordinator 2026-12-23: the link closed
  #596 after the body said `Part of`). A hand-written `Part of #N` line on a Copilot PR drops the link too (#714). Done only when closing refs drop N; a
  refused unlink keeps a visible hold with one note. Otherwise visible hold, one
  note. No description round by Copilot since 2026-12-29 ([owner, from chat](https://github.com/changelog-app/changelog/pull/858#issuecomment-8184135414)).
- Unconfirmed: never auto-complete; Copilot code may still merge with `Part of`.
  Local PRs hold their closer until the author edits it.
- Design task the bot bound a PR to: not checked here; pick and finalize request
  prove it (ADR 0020). Live closers must be exactly that task at ready and queue
  check, else hold.
- After a `Part of` merge on a Copilot-assigned idea: one App follow-up idea
  (one open at a time, ≤2 per idea) through normal planning; note on the source.
  Nothing builds it since 2026-12-29: it says so and waits for a person ([ADR 0026](0026-mac-builder-pilot.md)), until the rest
  stays visible on the original idea instead.
  Copilot built the PR: bot author, or owner shown as author with Copilot
  assigned and a Copilot session on its timeline (#612/#524). Its planner gets
  the parent's verified criteria, plan, decision receipts and the merged head's
  review as data; missing or cut parts are named (#643, #644). `Part of` a
  follow-up continues the original idea under its cap; the spent follow-up
  closes (#645 on #644, #524). The original closes, with a note, once its
  newest follow-up closed completed by a merge whose merged head reads
  `complete` the way admission reads it (newest verdict, Delivery, no partial
  marker); another open follow-up (a spent one only if never reopened), a
  merged `Part of` without its own follow-up, a hold or a reopen at or after that
  close leaves it open (#649 → #524, #643 → #596).

## Consequences
Ideas close on evidence, not prose. Every new head costs one critic run before it
can close an idea. Follow-ups cost a planning round. Inconclusive reviews and local
PR closers still need a person.
