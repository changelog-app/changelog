# Factory watchdog

Status: Accepted; amended by [choice A](https://github.com/kivarsha/changelog/issues/79#issuecomment-7651355060) for [#78](https://github.com/kivarsha/changelog/issues/78#issuecomment-7651417293).
Stall notification amended by [choice A for #102](https://github.com/kivarsha/changelog/issues/102#issuecomment-7660514539).
Dated session retries authorized by [choice A for #101](https://github.com/kivarsha/changelog/issues/101#issuecomment-7660515667).

## Context
Branches, PRs and planned ideas can stall between jobs.

## Decision
Run the watchdog from the main-only factory tick and on dispatch. The reporting job
uses the Actions token; it never reads environment secrets or checks out PR code.
Report stale branches and red or draft PRs in one rolling issue. Report a
branch after 30 minutes observed at the same head; commit dates do not prove
branch age. Keep the two-hour reminder for reported stalls outside the inbox rule,
at most once per rolling day. Name only those items in the reminder.
For eligible work, alert only in Decisions. After a complete tick inventory,
select the oldest item with four hours of no observed progress. Break ties
by issue or PR number. Post one card per item and progress timestamp. Include
the number, UTC timestamp and what the factory checked. Exclude work waiting
for an owner decision, halted or parked work, and blocked or rejected work.
Keep repair attempts, safety alerts and the weekly digest separate.
Daily capability warnings use the same inbox. No external monitor or wake service.
The tick also runs assignment and decision-reminder controllers.
Keep their gates. Emit structured metric events for actions.

Completion of `CI` or `CI iOS` wakes the tick. It uses `main` and live
repository state, not the run's code or artifacts. One watchdog runs at a
time. Tick restarts also cover issue and PR events, fresh dispatches while
work remains, and backup cron. A stopped tick cannot observe its own silence
until GitHub delivers another wake.

Run merge selection on each full tick or standalone watchdog dispatch.
Exclude probe and standalone daily parking runs.
Only the first run attempt can advance the queue. Retry via a new watchdog
dispatch; rerunning old jobs could reuse election outputs after a handoff.
Under the watchdog lock, the merger nominates eligible PR heads. Keep the
active candidate while its checks progress. When starting without a candidate,
prefer an armed PR already current with `main`. Use oldest first within each
eligible group, including Dependabot. Election reads live state and proposes
a handoff without recording it. Use `behind_by` from the comparison of live
`main` to the nominated head, not the PR's base SHA, to determine freshness.
A confirmed red candidate, 60 minutes
without progress, or a PR leaving the queue
allows handoff on the same `main` SHA.

The merger disarms noncandidates before arming the candidate. Only after
the arm job succeeds does the recorder write the handoff in a bot-owned
comment on the rolling watchdog issue. If `main` advanced while arming,
skip the stale proposal. A PUT requires a recorded reservation for the
candidate PR, base SHA and head SHA. `update_behind`
rechecks the reservation's head and current `main` before writing. Require a
non-draft, open PR from an eligible author and the same repository,
targeting `main`, no halt or park, and `mergeable: true` with
`mergeable_state: behind`. Send `expected_head_sha`. Release a reservation
only when the workflow can prove it never sent the update. Keep the reservation
if the request's outcome is unknown. An update GitHub already accepted can
finish after rotation; the old candidate stays disarmed.
The App write starts normal PR checks; branch protection still controls the
merge. Retry a failed token mint once, then skip the update and flag the run
in the rolling watchdog issue. Never update with the Actions token.
When the trusted checks are pinned, the merger can arm only a `CLEAN` PR.
The recorded candidate may receive one guarded update for its head and
`main` SHA before arming ([decision receipt](https://github.com/kivarsha/changelog/issues/132#issuecomment-7666879019)).

The separate `nudge` job runs on ticks or full watchdog dispatches
from `main` when assignment is enabled. `CI iOS` completion never triggers a
nudge. It uses the owner's assignment credential only
in `factory-assign` for the comment POST. Use the read-only workflow token for
PR state and check runs. Recheck the open, same-repository Copilot PR and expected
head before posting. Require a conflict or a failed required check and no
active Copilot session. Send fixed text once per head, at most twice per PR.
Report unresolved PRs at the limit without pinging the owner.

Check `factory:parked` issues daily. Verify one unedited bot notice bound
to the current parking event (format in `AGENTS.md`). Remove only the parked
label when the dependency is completed or the specified decision is answered.
Skip halted issues. Only the owner clears a halt.

For a stuck Copilot assignment, check the session timeline, linked PRs and
pushes. Allow one reassignment through the normal assignment queue after
30 minutes without a start, over 60 minutes running, or completion without
output. If still stuck, park with the reason and a UTC retry date. Only
verified stuck-session parks may resume by date. After two dated retries,
leave the issue parked for manual review. Preserve budgets across heads.
For a major dependency update, Copilot works on an existing PR. Check that
PR's approved head, session, and review progress before treating it as stuck.

After 30 minutes without a plan, reserve and dispatch at most two retries
on the eligible issue. Wait for active planner runs. Report exhaustion in
the rolling watchdog issue.

Retry a verified `ci-ios` infrastructure failure once per head, at most
twice per PR. Three distinct PRs with the same failure signature within
one hour pause repair nudges and parking. Record the outage in the rolling
issue. A later successful `ci-ios` run clears it; elapsed time does not.

## Consequences
The watchdog cannot create PRs, merge, close work, or bypass existing
controllers. The owner PAT mention starts repair; it grants no merge authority.
Under the [#82 scope](https://github.com/kivarsha/changelog/issues/82#issuecomment-7658926695),
skip and report an unverifiable item. Incomplete shared state cannot authorize
a write. A sweep failure does not stop the other controllers.
An owner-dispatched probe may mention Copilot only on a marked, halted,
owner-authored synthetic draft. No App-token wake probe is required. Revisit
the PAT if GitHub supports Copilot mentions from bot accounts.

[#63](https://github.com/kivarsha/changelog/issues/63#issuecomment-7647273500)
verified `update_behind` started `CI` and `CI iOS` via `pull_request` on the
new head of #58.
