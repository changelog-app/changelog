# Delivery check before an idea closes

Status: Accepted, amended 2026-12-29 (no follow-up ideas)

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
- After a `Part of` merge (owner, 2026-12-29, from chat: the factory files its own tickets only when `main` breaks. Price he accepted: someone
  has to notice unfinished ideas): nothing is filed, idea stays open, ideas it blocks wait until it is closed. Whoever built the part. Details
  decided by factory:

  | Where | What |
  |---|---|
  | Comment on the idea, once per part (`parts.tell`, sweeps and `main` CI) | What the review of the merged version names after `partial` or `inconclusive`, else its must-fix list, plus the PR's own `Missing` line. Links, how to go on. None under `factory:halt` |
  | "Right now" | "A part is missing, needs a start by hand". Review says `complete`: "Merged, close it by hand if nothing is missing" |
  | Automatic start | None once a part merged after the plan (`assignment.begun`). Merged before it: went into the plan, usual rules |
  | Start by hand, same idea, same plan | New build from `main`. Brief names merged parts and what they left out; a fix round's brief doesn't, its PR may have the rest |
  | PR of a later part | Always `Part of`: its review sees only that part's diff, so it can't confirm the whole idea (#780 on #775). Merges without a hold |
  | End | A person closes the idea once nothing is missing |

  Counts: merged PR by the owner, the App or Copilot with a line that starts with `Part of #N`. Nobody else's: its author could still edit words the
  builder reads.
- Verdict says what is missing after `partial` or `inconclusive`. For a `Part of` PR the critic no longer asks for a follow-up issue's
  number (#780 got a must-fix for that). What counts as `complete`, a must-fix or ready to merge didn't change.
- Before (2026-12-23 to 12-29): one App ticket per part of a Copilot idea, `factory:followup`, at most two per idea, a sweep that closed
  the original once the last one was complete. Ten filed, six closed as not planned. All ten and their originals are closed. One opened again: no
  plan, no build.

## Consequences
Ideas close on evidence, not prose. Every new head costs one critic run before it
can close an idea. A later part costs one start and one close by hand. Inconclusive reviews and local
PR closers still need a person.
