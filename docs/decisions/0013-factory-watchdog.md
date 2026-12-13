# Factory watchdog

Status: Accepted; amended by [choice A](https://github.com/kivarsha/changelog/issues/79#issuecomment-7651355060) for [#78](https://github.com/kivarsha/changelog/issues/78#issuecomment-7651417293).
Stall notification amended by [choice A for #102](https://github.com/kivarsha/changelog/issues/102#issuecomment-7660514539).
Dated session retries authorized by [choice A for #101](https://github.com/kivarsha/changelog/issues/101#issuecomment-7660515667).
Native merge queue authorized by the [owner decision in #143](https://github.com/changelog-app/changelog/issues/143), 2026-12-13.
Capability reporting amended by [choice A for #144](https://github.com/changelog-app/changelog/issues/144#issuecomment-7669699095).
Trusted-check repairs authorized by the [direct owner decision in #151](https://github.com/changelog-app/changelog/issues/151).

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
Daily capability warnings appear in Factory status. Decisions contains only
owner decisions and the stall alert. No external monitor or wake service.
The tick also runs assignment and decision-reminder controllers.
Keep their gates. Emit structured metric events for actions.

Completion of `CI` or `CI iOS` wakes the tick. It uses `main` and live
repository state, not the run's code or artifacts. One watchdog runs at a
time. Tick restarts also cover issue and PR events, fresh dispatches while
work remains, and backup cron. A stopped tick cannot observe its own silence
until GitHub delivers another wake.

On each full sweep, verify Copilot finished work on the live head before
marking a managed draft ready. Request `gh pr merge --auto` for each
eligible ready head with the writer App token. For a Copilot head, wait for
green required checks and verify queue admission. Withdraw a request still
pending outside the queue: it could survive another push. GitHub orders the
queue and checks each merge group. Never update PR branches to catch up with `main`.
`factory:halt`, `factory:parked`, `needs:decision` and `factory:major-pending`
cancel pending auto-merge or remove the queued entry.

Report a failed dequeue in Factory status. Do not resubmit the failed head.
Request one repair on an eligible Copilot PR within the existing nudge budget.
An intentional removal is not a failed check.

The separate `nudge` job runs on ticks or full watchdog dispatches
from `main` when assignment is enabled. `CI iOS` completion never triggers a
nudge. It uses the owner's assignment credential only
in `factory-assign` for the comment POST. Use the read-only workflow token for
PR state and check runs. Recheck the open, same-repository Copilot PR and expected
head before posting. Do not nudge an active Copilot session. A conflict,
failed required check, failed dequeue or named trusted-check failure can trigger repair.
During the [#161 rollout](https://github.com/changelog-app/changelog/issues/161#issuecomment-7681966839),
a trusted-check warning alone does not trigger a nudge.
For missing or stale trusted results, wait at least 20 minutes after `ci-core`
completes on the live head. A current pending trusted check waits without a nudge.
All repair reasons share one budget: send fixed text once per head, at most twice per PR.
Trusted-check repairs need no additional permission.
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
