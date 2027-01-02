# Factory reconciliation and bounded repair

Status: Accepted; amended by [choice A](https://github.com/changelog-app/changelog/issues/79#issuecomment-7651355060) for [#78](https://github.com/changelog-app/changelog/issues/78#issuecomment-7651417293).
Stall notification amended by [choice A for #102](https://github.com/changelog-app/changelog/issues/102#issuecomment-7660514539).
Dated session retries authorized by [choice A for #101](https://github.com/changelog-app/changelog/issues/101#issuecomment-7660515667).
Native merge queue authorized by the [owner decision in #143](https://github.com/changelog-app/changelog/issues/143), 2026-12-13.
Capability reporting amended by [choice A for #144](https://github.com/changelog-app/changelog/issues/144#issuecomment-7669699095).
Trusted-check repairs authorized by the [direct owner decision in #151](https://github.com/changelog-app/changelog/issues/151).
Consolidation authorized by the [#152 decision receipt](https://github.com/changelog-app/changelog/issues/152#issuecomment-7671608753).
Owner decisions 2026-12-13 removed trusted checks, runner-outage pause, unrelated-red veto, owner ping on park, planner lock and reservation handshake.
Owner decision 2026-12-13 (option A, Project chat): daily owner Copilot Automation heartbeat replaces dead Actions cron as backup wake.

## Context
Branches, PRs and planned ideas can stall between jobs.

## Decision
Controller runs bounded repair and reporting as separate jobs. Reporting
uses the Actions token; never reads environment secrets or checks out PR
code. Factory status (#147) showed live work and observable setup problems until the owner retired it
(2026-12-22): stall notes go on the stalled item, bot lines on closed #84.
Commit timestamp alone does not establish a stall. Triggers: issue and
comment events, closed PRs, completed `CI` and `Factory planner` runs,
manual dispatch, backup wakes. Backup = user-owned Copilot Automation
`Factory heartbeat (user)`, daily 14:00 UTC: edits one owner comment on #147
(`<!-- factory-heartbeat:v1 -->`); that `issue_comment` run sweeps like
cron. Off-minute cron kept as free fallback (scheduled runs currently dead).
Only wake service = that heartbeat; no self-dispatch, duplicate watchdog
sweep or external monitor. Missed-wake drill recovery bar: 25 h. Owner
2026-12-23: daily docs canary, weekly iOS canary and #84 autonomy gate
retired (gate never passed; coordinator writes as owner). Weekly drill kept,
bot-log lines only. Events
grant no authority: trusted `main` code and live state only, never run code or
artifacts. Stopped controller cannot see its own silence until GitHub
delivers another wake.

Stall alert: after complete inventory, oldest eligible item with four hours
of no observed progress (ties by number) gets one Decisions card per item
and progress timestamp: number, UTC timestamp, what was checked. Exclude
work awaiting owner decision, halted, parked, blocked (label or open native
`blocked_by`), rejected, in a Mac build ([ADR 0026](0026-mac-builder-pilot.md)), or planned and unassigned while other ideas are being
built (coordinator relay 2026-12-15, #261/#264). Keep
repair attempts, safety alerts and weekly digest separate. Decisions holds
only owner decisions and incident cards (stall; autonomy-gate failure, retired
2026-12-23, and privacy hit added later).

Each full sweep verifies Copilot finished on live head before marking a
managed draft ready, then requests `gh pr merge --auto` per eligible ready
head with the writer App token. Copilot head: wait for green required
checks, verify queue admission, withdraw a request pending outside the
queue (it could survive another push). GitHub orders the queue and checks
each merge group; never update PR branches to catch up with `main`.
`factory:halt`, `factory:parked`, `needs:decision`, `factory:major-pending`
cancel pending auto-merge or dequeue. Failed dequeue → PR note,
never resubmit that head, one repair within nudge budget. Intentional
removal is not a failed check.

Amended 2026-12-29 ([owner, from chat](https://github.com/changelog-app/changelog/pull/858#issuecomment-8184135414), [ADR 0026](0026-mac-builder-pilot.md)): Copilot repairs only its designs. The
rounds, budgets and parking below are for those. An app PR gets a fix round on a Mac, `@copilot` only for a conflict that is
its one problem, else a `Held:` note. No Copilot seats or cap any more.

Repair job runs from `main` when assignment is enabled: owner credential in
`factory-assign` only for the comment POST, read-only workflow token for
PR state and check runs. Recheck open same-repository Copilot PR and
expected head before posting; never nudge an active session. Triggers:
failed required check, failed dequeue. A required job cancelled by its
timeout (failure annotation "has exceeded the maximum execution time",
steps ran) is a failed check and a red round; superseded cancels are not
(coordinator relay 2026-12-16, #301/#296/#300 sat silent 1-3 h). Shared budget: fixed text
once per head, max twice per PR. Next failing head → park PR
(`factory:parked`, workflow token), no owner ping. Parked PR whose head is green and CLEAN (REST `clean`, or not dirty,
mergeable and required CI passed: #296) on a new push since the park
(same head = its merge group failed; #301 looped), or DIRTY with conflict
budget left, unparks itself on the next wake (`stop`; bot park label +
unedited repair notice only; owner parks stay; #291 parked pre-#305). Conflict (DIRTY after `main` moved) has its own budget: one nudge
per new `main` SHA, max 3 per PR head; never spends the red-CI budget, never
parks (coordinator relay 2026-12-16, #296/#291 parked while only DIRTY). Per
head, not per PR (coordinator ask 2026-12-16): #328 resolved 3 nudges, then
sat DIRTY 74 min unnudged; a resolved nudge is progress, not a loop.
Conflict plus an allowed review round on the same head (owner 2026-12-25; #585
spent an iPhone round on a merge-only push): one comment asks for both in one
push, with both receipts, each counted in its own budget. Head, `main`, conflict
and both budgets are read again before the post. Only one allowed → that one
alone, as before. Unrelated red
runs do not veto repair; never rerun failed jobs. Exception (coordinator relay
2026-12-15, #241): PR CI jobs cancelled before any runner picked them up are
not a red round; `stop` re-runs failed jobs every 5 min until they get a runner,
the head changes or the PR closes or is halted (Actions token). Decided by factory
2026-12-25 (coordinator relay): no limit of our own, because "not acquired"
costs no runner minutes and says nothing about the code; 3× left #341 silent,
6 h left #719 for a hand re-run. GitHub allows 50 re-runs per run. A job that
got a runner and died is not this case. Run without any job (GitHub starts one for a push with a workflow's own
token; #909 2026-12-30) = no round, no diagnosis; head whose last started run passed never stalls. None on a
conflicting PR or a hand-parked one: green can't merge or unpark it (coordinator 2026-12-24, #651, #598). Optional `ci-ios-timer` alone unacquired: no re-run, not red
(coordinator 2026-12-22, xcode-27 shortage). A real timer red (ran, failed) gets repair and
admission hold (coordinator 2026-12-23, #598); by hand in `feed-timer.yml` since [ADR 0025](0025-ui-test-budget.md), so no red round, no diagnosis. Same for the newest `main` push CI run;
a merge group (Linux only since 2026-12-26) re-queues every time; never a stall (coordinator relay
2026-12-15, #249, #253). Held red (coordinator retro 2026-12-19; #428 spent 3
Copilot rounds on CI plumbing): every failed shard stopped in a setup or
upload step, or its failure annotations name a lost runner or simulator host,
or it hit its job cap after its tests passed (coordinator 2026-12-22; #549,
#553); a shard that fast-failed on its sibling follows the sibling (infra);
or every failed shard failed only in iOS tests at sites the #414
bot-log line (#84; #147 until 2026-12-22) named costliest in 3 days (flake). Held → no fix round, not a
red round; `stop` re-runs failed jobs once per head (PR marker). Infra still
red → one line per head on the open `factory:ci-infra` issue (opened once).
First red iOS round stops at its first failure, later ones list every failure (coordinator 2026-12-25). A PR
stalled on a cut list restarts once: branch updated, limits from zero (#679), except merge requests: no cut list ever spent one.
Head's CI run still open → repair asks only for a red ci-core, never parks (`stop` judges first; #684, #679). Flake still red → normal red round. Second red round → one `factory-diagnose` run
per PR (read-only gh-aw agent, safe-output comment, threat detection; owner choice in chat 2026-12-26, coordinator relay:
same agent, but whole logs, UI trees, diff and files at the head instead of excerpts, after a shadow test on ten stuck items);
repair links its verified diagnosis in one owner `@copilot` round (design; on an app PR it is for whoever fixes it). Failed
diagnosis or none within 30 min → asked again, also for a PR it already
stalled or repair parked. Fix worked but another test fails on the new head
(#679) → its own diagnosis; with a full list, one of its tests fixed is enough. Max three per PR in all. No
progress or the third failed →
`factory:stalled` (final once newer than the request). Compile-only red head:
no round or stall (coordinator 2026-12-24, #679/#684); the builder's PR gets its fix round. Parks and stalls
from before #311 get the same one diagnosis: a red repair-parked PR gets
the request and stays parked until it is ready, then unparks for its
round; a stall notice without a request drops the label and requests
(coordinator 2026-12-16, #296/#300/#301). Then `factory:stalled`, not
`needs:decision`, and no @mention: owner is pinged only by an owner-class
ask on its source item (owner 2026-12-22, was #79 cards; coordinator 2026-12-15; diagnose: coordinator decision 2026-12-16,
measured: about 8 hand nudges on 12-15).

No overlapping work ([owner 2026-12-27, from chat](https://github.com/changelog-app/changelog/pull/790#issuecomment-8135160214)):
two ideas don't change the same app files at once. 60 of 79 app PRs merged since 12-20 were open together
with another on the same app source file, 29 got a conflict notice. Every plan names its files.
Assignment starts the first ready idea clear of all current work, else none. Clear = shares at most two app source
files with each piece of it (owner 2026-12-28, from chat, [ADR 0026](0026-mac-builder-pilot.md)). Before: order only, all
overlap → oldest started anyway. Plan without an app source file, or
unreadable work = overlap while other app work runs.
`factory:unblocker` keeps its priority. Weak spot: the plan's list. Plans of 71
idea PRs since 12-20 named 119 of 1,015 changed source files, before the
planner had to list them.
No deadlock: a PR with a `STOP` label (parked, blocked, halted) holds nobody
back. Decided by factory ([#790](https://github.com/changelog-app/changelog/pull/790#issuecomment-8135160621)):
nor does one untouched for 24 h (an abandoned local draft gets no label). Either
PR still keeps its own idea from a second build until it is merged or closed.
Same decision: a plan naming only tests names no app source file (#775). Nobody rebases onto an unmerged PR: it can still change
in review. Not solved: an overlap that shows up only after both started;
conflict repair handles it.

Parked issues: verify one unedited bot notice bound to current parking
event (format in `AGENTS.md`). Remove only the parked label, once
dependency completed or named decision answered. Skip halted issues; only
the owner clears a halt.

Shelved (owner 2026-12-22, coordinator relay: "close out issues that are
parked that we don't plan on taking on … revive the idea down the line"):
closed as not planned + `shelved` + one note `Shelved: <reason>. Revive:
reopen this issue.`, by owner or coordinator only; factory never shelves.
Planner dedupe refuses closed or `shelved` issues; assignment, design and
recovery skip `shelved`. Revive: `repair plan` finds an open `shelved`
issue whose latest `reopened` actor is allowlisted, rewrites each earlier
bot comment as a collapsed "Retired" copy (plan header and markers
neutralized, `factory-retired:v1`), removes the assignees the factory set
(planning skips assigned ideas, #596), drops `shelved`, `factory:parked`,
`plan:posted`, `decision:made`, `needs:decision`, `factory:plan-failed`
and design labels (`shelved` last), then recovery plans it in the same pass
with a fresh retry budget. Other reopen: left shelved. Weekly digest counts
shelved ideas.

Planner: after 30 minutes without a plan and no run at work, max two retries per issue
revision, shared with invalid-output retries. Amendment (owner 2026-12-28,
from chat; replaces just-in-time planning, coordinator 2026-12-15): open native
`blocked_by` holds only the build. Stale plans, the old reason: planner reads what lands first,
builder checks what the plan assumes. Owner cards may come in a burst again (13 on
2026-12-15). Still held: own design picked, not merged. Per-issue planner concurrency
serializes runs. Verified plan, incomplete publish → controller finishes it
(input marker, decision label, `plan:posted`).

Recovery limits, not a promise a retry runs. Controller automates only
missing-plan retries, runner-starved CI re-runs (no limit) and one held
(infra or flake) re-run per head; a merge group that failed only outside
its tests re-queues once per head, one that never got a runner every time; a head failing only `main`'s tracked
failure waits, then gets one branch update when that fix merges
(owner-approved plan 2026-12-23, coordinator relay); other reruns,
stuck-session restarts and date-based
unparking are manual. Stuck Copilot session (design, major update): check session timeline,
linked PRs and pushes. Allow one reassignment after 30 minutes without
start, over 60 minutes running, or completion without output. Still stuck →
park with reason and UTC retry date. Only verified stuck-session parks
resume by date; after two dated retries, leave parked for manual review.
Preserve budgets across heads. Assignment never reassigns an issue with
Copilot assignment history, so reassignment is manual. Major dependency
update: Copilot works on the existing PR; check its approved head, session
and review progress before calling it stuck.

## Consequences
Repair cannot create PRs, merge, close work or bypass admission. Owner PAT
mention starts repair, grants no merge authority. Under the
[#82 scope](https://github.com/changelog-app/changelog/issues/82#issuecomment-7658926695),
skip and report an unverifiable item. Incomplete shared state cannot
authorize a write. Reporting failure grants no retry or merge authority. No
retry evidence → leave item for manual review. Failed or incomplete probe
never authorizes assignment or repair. Revisit the PAT if GitHub supports
Copilot mentions from bot accounts.
