Changelog: native iPhone app, dependency-free domain core.
Planned backend: shared storage, local journal + snapshot.
CodeQL default setup stays active. Swift shadow removed 2026-12-13 (owner):
it never uploaded, so it protected nothing. See [#32](https://github.com/kivarsha/changelog/issues/32).

## App containers

```mermaid
flowchart LR
    Person[Caregiver] --> App[SwiftUI app]
    App --> Core[Core package]
    App -. future .-> Journal[Local journal]
    Journal -. future .-> Snapshot[App Group snapshot]
    Snapshot -. future .-> Widget[Widgets and shortcuts]
    Journal -. future .-> Cloud[Firebase Auth and Firestore]
```

App and Core: skeleton. Storage, sync, extensions: future.
Keep cloud replaceable so another client stays possible.

## Factory

```mermaid
flowchart LR
    Idea --> Plan
    Plan --> Assign
    Plan --> Inbox[Decision]
    Inbox --> Assign
    Assign --> Copilot
    Copilot --> CI
    CI --> Merge[Auto-merge]
    Merge --> Build[Unsigned build]
    Build -. planned .-> Release[TestFlight]
```

Controller admits a PR when required `ci-core` + `ci-ios` pass, Copilot session
finished and no hold label. Native merge queue requires `ci-core` and `ci-ios`.
Every push to `main` runs a privacy scan (denylist terms only); hit → halted revert PR.

Four workflow sources remain:

| Workflow | Responsibility |
| --- | --- |
| `ci.yml` | Core and iOS checks; unsigned simulator and device artifacts from `main`. |
| `copilot-setup-steps.yml` | Coding agent build environment. |
| `factory-planner.md` | Generate a plan. The gh-aw lock is generated; `aw.json` is configuration. |
| `factory-controller.yml` | Assignment, queue admission, privacy scan, canary, decisions, Dependabot triage, repair, status and digest. |

### Autonomy acceptance gate

Status: unverified. Use the [#84 evidence window](https://github.com/changelog-app/changelog/issues/84)
for the controller deployed on `main`.
Keep human and laptop recovery available until all three conditions hold:

1. Three consecutive UTC days each have a daily canary merged within two
   hours of issue creation. Link the controller run, issue, planner output, assignment,
   Copilot PR, successful `ci-core` and `ci-ios` runs on the merged PR head,
   and native merge. A skipped day, a tap, a bypass or a relaxed check breaks
   the streak.
2. One weekly drill recovers within 30 minutes. Record the interrupted
   controller run. Link the first subsequent run that resumed reconciliation
   through a GitHub event or backup cron. Use
   GitHub timestamps for elapsed time. A manual restart fails the drill.
3. The preceding 72 hours have zero human or laptop dispatches. Missing
   history is unknown, not zero.

Only then report **verified autonomous**. A green isolation probe or an
ordinary merged PR does not count as a daily canary.

Implementation ([#153](https://github.com/changelog-app/changelog/issues/153)):
controller `autonomy` job (any non-PR wake; cron is one) opens `Factory canary <UTC day>`
once per day with the writer App token, so planner wakes. Gate report: every
schedule, else once per day. Planner and assignment
admit it only if `canary.canary_day()` verifies App author,
label, exact title/body and marker day.
`wake` arms drill on week's first scheduled run, skips next event-triggered run,
logs `armed`/`skipped`/`recovered` markers on #147. Interventions: owner labels,
assignments, comments (not on #79) plus human dispatches; any
read gap → unknown. Daily evidence → #147; verdict → #84 on change; FAIL → one
Decisions card per key via stall path (`health_cards.card`).

The [owner's decision](https://github.com/kivarsha/changelog/issues/84#issuecomment-7651784643)
preauthorizes only a trusted controller's `factory:canary` idea with the canary
marker and an exact plan to replace one synthetic line in `docs/factory-canary.md`.
Any deviation takes the normal planning and approval path. A label or copied
marker alone grants nothing. gh-aw drops App-authored issue text (bot role
`none`), so planner `deduplicate` re-verifies the exact template and supplies
it to the prompt. Owner ideas still use gh-aw sanitized text.

The [stall alert decision](https://github.com/kivarsha/changelog/issues/102)
specifies one Decisions card for the oldest eligible item after four hours
without progress. A missed canary must use the same incident path.
The retro needs live queue observations for creation-to-merge
lead time and the age of the oldest eligible item. An issue's last edit or
a PR's green-to-merge time cannot establish either measurement.
The [owner chose GitHub-only recovery](https://github.com/kivarsha/changelog/issues/84#issuecomment-7651497829).
If both events and backup cron stop, no in-repository job can detect the wedge
or send a card until GitHub starts another run.

### Factory status

Owner decision 2026-12-13 removed the Pages dashboard. Pinned
[#147 Factory status](https://github.com/changelog-app/changelog/issues/147) is
the view. Body = exceptions only (hold labels, plan failure, privacy, failed CI
or merge-group checks, unverified admission, ruleset drift) + count of items
moving normally. Fixed phrases; no titles or comment text. Comments: daily
canary/drill evidence (#153) and weekly digest (stopped PRs, merged guardrail
changes, token expiry). Owner decision 2026-12-13 (shrink pass): no full
open-work table, provenance replay or log metrics.

## Invariants

- Core imports no UI, storage or backend frameworks and has zero dependencies.
- UI reports a save only after a locally verified write.
- Shared state for widgets and shortcuts is a local App Group snapshot.
- Data stays private; examples and tests use synthetic data.
- Accepted ADRs bind changes unless superseded by a decision.

## How the factory works

### Restart and reconciliation

`factory-controller.yml` routes issue and comment events, closed PRs, completed
`CI` and `Factory Planner` runs, manual dispatch and one backup cron about every 30 minutes.
No job dispatches the controller to keep it running. A missed event can wait
for the next scheduled run. GitHub does not guarantee a precise polling interval.

An event wakes a job; it grants no authority. Privileged jobs use trusted
`main` code, never PR code or upstream artifacts. Each job rechecks live state
before writing. Assignment and bounded repair use the owner PAT in `factory-assign`.
Only ready/enqueue, canary and privacy-revert jobs mint the write App token. Status and
digest do not grant permission to assign, repair or merge.

Status job (`retro.py`) rewrites [#147](https://github.com/changelog-app/changelog/issues/147)
only after admission ran (skipped admission → keep last view; failed → one
line, no CI notes).
Missing policy evidence shows as unverified. For credential health, inspect
the latest controller run; #147 does not publish a daily credential report.

### Plan and assign

Planner reviews architecture/simplicity, design/accessibility,
security/privacy and tests. Verifier logs fixed reason codes, never rejected
text. Owner decision 2026-12-13 (shrink pass): one retry budget per issue
revision, max 2. Dispatcher posts `factory-plan-retry:v1:N:<title>:<body>`
marker, then dispatches; lost dispatch still spends. Route spends on invalid
output after deleting own comment (prompt gets only reason code). Controller
`plan-retry` (any non-PR wake) spends on missing plan 30 min after last
planner activity, or resumes partial publish (input marker, decision label,
`plan:posted`) for verified plan. Budget gone → `factory:plan-failed`.
Changed or malformed issue input blocks retry. No repo-wide lock or
reservation handshake: planner per-issue concurrency queues runs; dedupe
refuses second plan. A label alone does not establish approval.
If invalid model output set `factory:plan-failed`, clear it before explicitly
replanning. The inference token stays outside the gh-aw
agent container. Owner decides consequential options, not routine PRs.
One-way doors need cross-family council when verified tooling supports it.
Assignment live since [#29](https://github.com/kivarsha/changelog/pull/29).
See [idea #55](https://github.com/kivarsha/changelog/issues/55) and
[merged PR #56](https://github.com/kivarsha/changelog/pull/56).
Assignment uses isolated `factory-assign` credentials. See queue rules below.

### Merge and build

The queue requires `ci-core` and `ci-ios`. Completed Copilot session
required for draft readiness. `Blocked:` stops managed PRs from advancing.
Unless halted, merger checks the full diff before closing a blocked Copilot
draft. Empty or toolchain-pin-only drafts close. Real changes stay open as a
draft with a PR comment. Workflow token parks and comments on the single
linked open issue in this repository. Unverified diffs stay open.

Changelog Factory (`changelog-factory`, `changelog-factory[bot]`) uses
short-lived installation tokens from `factory-write` for readiness,
native queue admission, dequeue, canary ideas and privacy revert PRs. If minting
fails, the merger skips PR writes.

`CI` runs `ci-core` and `ci-ios` for pull requests, merge groups and pushes
to `main`. Completion wakes the controller. GitHub's native queue checks
the merge-group SHA, not the previously tested PR head.
Feature-branch pushes do not start a second CI run. A manual dispatch on
a non-`main` ref runs both checks. Dispatch or schedule on `main` runs
artifact packaging without repeating those checks.
The controller requests `gh pr merge --auto` for each eligible ready head.
GitHub orders entries and tests them against `main`. PR branches need no update.
A hold cancels auto-merge or removes the entry: `factory:halt`, `factory:parked`,
`needs:decision`, `factory:major-pending`. If a queue check fails, Factory status
reports the removal. The failed head stays out; eligible Copilot work gets one
bounded repair request. See [ADR 0013](decisions/0013-factory-watchdog.md).

Repair uses fixed, head-bound owner comments: at most one per head and two
per PR, across all repair reasons: red `ci-core`/`ci-ios`, merge conflict or
failed merge-group checks. A repeated CI event grants no extra attempt. Two red CI
rounds stop work for a decision. Next failing head after two nudges: PR gets
`factory:parked` + fixed comment (workflow token); slot frees, owner decides.
Unrelated red runs no longer veto a nudge. An active session blocks it. The controller does
not rerun failed runners, restart stuck sessions or resume work by date.
Investigate those cases manually.

[Run 49103299526](https://github.com/changelog-app/changelog/actions/runs/49103299526)
published both unsigned artifacts from `main` before the workflows were combined.
An artifact does not verify signing or installation on a phone.
CI holds no signing credentials and publishes no TestFlight release.
See [owner setup](OWNER-SETUP.md#try-changelog-on-an-iphone).
`CI` packages artifacts on `main`. Every six hours it checks the latest SHA.
If either artifact is missing or expired, it rebuilds both.

### Privacy scan

Owner decision 2026-12-13 removed PR-time trusted checks, smoke and the Swift
CodeQL shadow. Controller `privacy` job (env `factory`) scans every push to
`main`: added lines, touched paths, commit messages of `before..after`, against
`FACTORY_PRIVACY_DENYLIST` terms, plus author/committer of each pushed commit
must be `*@users.noreply.github.com` or `noreply@github.com`. Output = boolean;
match text and addresses never logged.
Hit → `privacy-revert` (env `factory-write`, App token) opens
`fix/privacy-revert-<sha>` whose tree equals pre-push tree, labels it
`factory:halt` + `factory:privacy`, posts one #79 card "privacy check failed".
Status row says `Privacy check failed`. Owner reviews and merges the revert.
Residual: content is public until revert merges; no PR-time scope gate.
Guardrail changes appear in Factory status and the weekly digest.

### Dependabot

Groups action and Swift patch/minor updates. Seven days cooldown. Three
open update PRs per ecosystem. Generated gh-aw lock files excluded; change
their pins only via pinned gh-aw recompile. Read-only PR CI runs SHA-pinned
`dependabot/fetch-metadata`. Its success on the current head is a hint, not
authorization. The controller independently checks the signed Dependabot
commit before triage. Patch and minor updates follow normal admission gates.
Major updates wait for Copilot review. Owner decision 2026-12-13 (shrink
pass): Firebase SDK major → one #79 card per head
(`factory-dependabot-decision:v2:<sha>`). Owner 🚀 → controller posts major
marker → Copilot review → ready. 🎉 or no answer → stays `needs:decision`.
No PR commands; no post-review accept step. Docs recipe labels from PR
context; here labels stay in main-only controller (credential isolation
invariant forbids `pull_request` write tokens).
Live assignment isolation coverage remains [open](https://github.com/kivarsha/changelog/issues/28).

### Decisions and parking

Owner decisions plus stall/autonomy alerts use pinned [Decisions](https://github.com/changelog-app/changelog/issues/79)
([ADR 0014](decisions/0014-decision-inbox.md)). Owner decision 2026-12-13
(shrink pass): emoji only.

`decisions` job, any non-PR wake: per open allowlisted `plan:posted` issue
with `needs:decision` or `decision:made` (parked → only `needs:decision`):
- No card for plan comment → post one #79 card (@owner, 🚀 A, 🎉 B, ❤️ C,
  👍 recommended letter, source plan link, `factory-decision:v2:<plan>` marker).
- Latest owner emoji after card wins; tie between answers waits; other users,
  other emoji, out-of-range letters ignored.
- Answer → one `Recorded your choice: X` receipt on source
  (`factory-answer:v1` marker), collapse card, `needs:decision` →
  `decision:made`. Receipt final; newest receipt wins for older records.
- Command-era `decision:made` without receipt → fresh card, back to
  `needs:decision`.
No commands, acks, reminders, source links, notice batching or inbox discovery.
Stop decided work: `factory:rejected`, `factory:halt` or close issue.
Bad record → one warning, other issues continue.

`needs:decision` and `decision:made` show status, not authorization. Isolated
assign job rechecks issue, edit state, source plan and exact controller receipt
before assigning; kickoff names choice + receipt link. Neither label nor
unparking grants approval. High risk and checked sensitive areas still require
a decision pending #38. No atomic check-and-assign: later hold cannot cancel a
started session.

Receipt clears `factory:parked` only for bot decision park: unedited notice
binds active parking label event and says
`Resume when: the owner answers plan comment <plan-id>.` Owner park, dependency
park, isolation check, unknown condition or `factory:halt` stays in force.
Dependency park clears only when named issue completed.

If plan verification fails, the workflow removes its own unverified plan
comment. Allowlisted author can add the label to retry planning. Prior
brief blocks replanning; old reply cannot authorize new plan. Use new issue
in that case.

### Weekly retro

The controller posts one digest per week. It reports merged guardrail changes,
open decisions and PRs stalled after two red CI rounds. It does not file
improvement proposals or collect queue percentiles.
Compare agent docs and README status with merged work and open
issues. Batch README status changes in one PR; use `humanizer`. This step
remains manual: retro has no approved PR publishing credential.

### Assignment queue

Each eligible controller run starts at most one assignment or major review.
The read-only preflight selects a candidate before the checkout-free PAT job.
Count live Copilot PRs and pending assignments once. Closed, parked, halted,
and rejected issues and PRs do not occupy slots. The assignment job does not
reassign an issue with prior Copilot assignment history. Investigate a stalled
or withdrawn assignment manually.
Dependabot triage records the approved major head. The checkout-free
`assign` job in `factory-assign` uses the owner PAT to post a fixed `@copilot` request
for that head. It treats release notes as untrusted data. An old review cannot
clear the hold on a newer dependency update.
Queue: FIFO by creation time; `factory:unblocker` jumps the line, no extra
slot. `FACTORY_MAX_IN_FLIGHT` hard cap (default 3). Issue with open native
`blocked by` dependency: not assigned, holds no slot. Shared file paths
do not block assignment. A skip does not reset queue age. The next sweep
picks up slots freed by closed or parked work.

Actions has planned $50 monthly cap; AI and other usage need separate limits.
Escalate unresolved decisions, failed security gates, suspected exposure,
billing uncertainty to owner. Never assume alert is spending stop.
