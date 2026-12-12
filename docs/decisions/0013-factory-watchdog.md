# Factory watchdog

Status: Accepted; amended by [choice A](https://github.com/kivarsha/changelog/issues/79#issuecomment-7651355060) for [#78](https://github.com/kivarsha/changelog/issues/78#issuecomment-7651417293).

## Context
Branches, PRs and planned ideas can stall between jobs.

## Decision
Run a main-only watchdog every 30 minutes and on dispatch. The reporting job
uses the Actions token; it never reads environment secrets or checks out PR code.
Report stale branches and red or draft PRs in one rolling issue. Report a
branch after 30 minutes observed at the same head; commit dates do not prove
branch age. Ping owner at most once per rolling day when a reported stall
persists for two hours. Dispatch assignment and decision-reminder controllers.
Keep their gates. Emit structured metric events for actions.

Completion of `CI` or `CI iOS` also wakes the watchdog. It uses `main` and live
repository state, not the run's code or artifacts. One watchdog runs at a time.
Skip routine reporting if reconciliation succeeded less than 25 minutes ago.
Candidate selection does not wait for that reporting interval.
Non-scheduled runs warn and emit `schedule_missing_24h` if no watchdog
cron run appeared in the past 24 hours. Without cron or CI activity, the
watchdog cannot detect its own silence.

Run merge selection on regular schedule, dispatch, PR CI completion or push CI
completion for the current `main` SHA. Exclude probe and daily parking runs.
Only the first run attempt can advance the queue. Retry via a new watchdog
dispatch; rerunning old jobs could reuse election outputs after a handoff.
Under the watchdog lock, the merger nominates eligible PR heads. Keep the
active candidate while its checks progress. When starting without a candidate,
prefer an armed PR already current with `main`. Use oldest first within each
eligible group, including Dependabot. Election reads live state and proposes
a handoff without recording it. A confirmed red candidate, 60 minutes
without progress, or a PR leaving the queue
allows handoff on the same `main` SHA.

The merger disarms noncandidates before arming the candidate. Only after
the arm job succeeds does the recorder write the handoff in a bot-owned
comment on the rolling watchdog issue. If `main` advanced while arming,
skip the stale proposal. A PUT requires a recorded reservation for the
candidate PR, base SHA and head SHA. `update_behind`
rechecks the reservation's head and current `main` before writing. Require an
armed, non-draft, open PR from an eligible author and the same repository,
targeting `main`, no halt or park, and `mergeable: true` with
`mergeable_state: behind`. Send `expected_head_sha`. Release a reservation
only when the workflow can prove it never sent the update. Keep the reservation
if the request's outcome is unknown. An update GitHub already accepted can
finish after rotation; the old candidate stays disarmed.
The App write starts normal PR checks; branch protection still controls the
merge. Retry a failed token mint once, then skip the update and flag the run
in the rolling watchdog issue. Never update with the Actions token.
When the trusted checks are pinned, the merger can arm only a `CLEAN` PR.
It cannot arm a behind PR to make it eligible for an update. The updater
never updates an unarmed branch.

The separate `nudge` job runs on `CI` completion, regular schedule or dispatch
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

## Consequences
The watchdog cannot create PRs, merge, close work, or bypass existing
controllers. The owner PAT mention starts repair; it grants no merge authority.
GitHub API failures fail the run; unverified state is not treated as success.
An owner-dispatched probe may mention Copilot only on a marked, halted,
owner-authored synthetic draft. No App-token wake probe is required. Revisit
the PAT if GitHub supports Copilot mentions from bot accounts.

[#63](https://github.com/kivarsha/changelog/issues/63#issuecomment-7647273500)
verified `update_behind` started `CI` and `CI iOS` via `pull_request` on the
new head of #58.
