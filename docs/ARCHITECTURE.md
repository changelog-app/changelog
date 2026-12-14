Changelog: native iPhone app, dependency-free domain core.
Planned backend: shared storage, local journal + snapshot.
CodeQL default setup stays active. Swift shadow workflow: Xcode 26, manual
app build, no uploads. Verify extraction of `App/` and `Packages/Core`
before changing default setup. Read-only Linux PR gate uses base classifier.
Skip macOS only when complete diff has no build inputs. Unknown paths or
classifier failure still run shadow build. Main pushes and weekly schedule
always run it. See [#32](https://github.com/kivarsha/changelog/issues/32).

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

The controller warns on PR-bound trusted failures until three consecutive real
PRs pass all four checks. It then requires all four before queue admission.
The native merge queue requires `ci-core` and `ci-ios`.

Eight workflow sources remain:

| Workflow | Responsibility |
| --- | --- |
| `ci.yml` | Core and iOS checks; unsigned simulator and device artifacts from `main`. |
| `codeql-swift-shadow.yml` | Swift extraction check alongside CodeQL default setup. |
| `copilot-setup-steps.yml` | Coding agent build environment. |
| `factory-planner.md` | Generate a plan. The gh-aw lock is generated; `aw.json` is configuration. |
| `factory-controller.yml` | Assignment, queue admission, decisions, Dependabot triage, repair, status, digest and Pages. |
| `factory-trusted-checks.yml` | Evaluate protected policy and publish the four PR-bound results. |
| `factory-canary.yml` | Probe credential isolation with a synthetic value. |
| `factory-smoke.yml` | Probe a merged factory change; propose a checked revert on verified failure. |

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
controller `autonomy` job (schedule) opens `Factory canary <UTC day>` once per
day with the writer App token, so planner wakes. Planner, assignment and
`factory/plan-scope` admit it only if `canary.canary_day()` verifies App author,
label, exact title/body and marker day; plan-scope then allows `docs/factory-canary.md` only.
`wake` arms drill on week's first scheduled run, skips next event-triggered run,
logs `armed`/`skipped`/`recovered` markers on #147. Interventions: owner labels,
assignments, comments (not #79 answers or `/decide`) plus human dispatches; any
read gap → unknown. Daily evidence → #147; verdict → #84 on change; FAIL → one
Decisions card per key via stall path (`health_cards.card`).

The [owner's decision](https://github.com/kivarsha/changelog/issues/84#issuecomment-7651784643)
preauthorizes only a trusted controller's `factory:canary` idea with the canary
marker and an exact plan to replace one synthetic line in `docs/factory-canary.md`.
Any deviation takes the normal planning and approval path. A label or copied
marker alone grants nothing.

The [stall alert decision](https://github.com/kivarsha/changelog/issues/102)
specifies one Decisions card for the oldest eligible item after four hours
without progress. A missed canary must use the same incident path.
The retro and dashboard need live queue observations for creation-to-merge
lead time and the age of the oldest eligible item. An issue's last edit or
a PR's green-to-merge time cannot establish either measurement.
The [owner chose GitHub-only recovery](https://github.com/kivarsha/changelog/issues/84#issuecomment-7651497829).
If both events and backup cron stop, no in-repository job can detect the wedge
or send a card until GitHub starts another run.

### Public dashboard

The controller builds the [Pages dashboard](https://github.com/changelog-app/changelog/deployments)
from public issue, PR and Actions metadata. The build runs from `main`;
upstream run artifacts and PR code never enter it. The snapshot job screens `data.json` before upload. Only the
deploy job can publish to Pages. GitHub reports the deployed URL for the
current repository (`https://<repo-owner>.github.io/<repo-name>/` by default).

Each card represents one issue or one same-repository PR targeting `main`.
The generator checks the author and title edits before including the title.
The snapshot contains the public repository slug but no author identities,
issue bodies, comments or logs.
It counts human dispatches over the preceding 72 hours using factory
`workflow_dispatch` runs. User credentials count even if a script used
them. The count excludes the Actions bot; an unattributed dispatch or
incomplete run history gives an unknown count. A manual rerun is not a
new dispatch; it still disqualifies a canary that needed it to merge.

Stage rules, first match wins:

1. PR merged in the last seven days: **Shipped**. Exclude older merges and
   other closed items.
2. `needs:decision` or `factory:halt`: **Needs owner**.
3. `factory:parked` or `factory:rejected`: **Idea** (inactive backlog).
4. Open issue: **Building** if assigned, **Planning** if `plan:posted`,
   otherwise **Idea**.
5. Open PR: **Building** if draft, **Merging** if auto-merge is armed and
   both required checks pass, otherwise **CI**. Missing checks show as unknown.

The page fetches the same-origin snapshot every 60 seconds. Stage lists put
Needs owner first. Shipped shows the five latest merges by default.
Expand a row for dated GitHub milestones and related issue or PR links.
The snapshot records opening, selected recent timeline events, the latest
required checks on the PR head, active auto-merge and merge. It does not
reconstruct missing transitions or publish raw timeline labels.
The dashboard cannot approve, assign or merge work.

## Invariants

- Core imports no UI, storage or backend frameworks and has zero dependencies.
- UI reports a save only after a locally verified write.
- Shared state for widgets and shortcuts is a local App Group snapshot.
- Data stays private; examples and tests use synthetic data.
- Accepted ADRs bind changes unless superseded by a decision.

## How the factory works

### Restart and reconciliation

`factory-controller.yml` routes issue and comment events, closed PRs, completed
`CI` and `Factory Planner` runs, manual dispatch and one backup cron at minutes 7 and 37.
No job dispatches the controller to keep it running. A missed event can wait
for the next scheduled run. GitHub does not guarantee a precise polling interval.

An event wakes a job; it grants no authority. Privileged jobs use trusted
`main` code, never PR code or upstream artifacts. Each job rechecks live state
before writing. Assignment and bounded repair use the owner PAT in `factory-assign`.
Only the separate ready/enqueue job uses the write App for queue admission.
The controller never mints the trusted-check issuer token. Status, digest
and Pages do not grant permission to assign, repair or merge.

Dispatch the controller on `main` with `dry_run: true` to probe access without
writing. Leave `dry_run` off for normal reconciliation. The status job
reports live work and admission failures on [#147](https://github.com/changelog-app/changelog/issues/147).
It distinguishes required CI contexts from PR-bound admission checks.
Missing policy evidence shows as unverified. For credential health, inspect
the probe jobs; #147 does not publish a daily credential report.

### Plan and assign

Planner reviews architecture/simplicity, design/accessibility,
security/privacy and tests. Verifier logs fixed reason codes, never rejected
text. Invalid model output gets one retry on the same issue revision after
the bot removes its unverified comment. Retry prompt gets only the code.
Changed or malformed issue input blocks retry. With `FACTORY_PLANNER_ENABLED`
set, timer and manual runs can reserve up to two retries for a missing plan.
A label alone does not establish approval.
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
native queue admission, dequeue and post-merge revert PRs. If minting
fails, the merger skips PR writes.

On a `main` push, smoke inspects the full first-parent diff. A merged PR
touching `.github/workflows/factory-*`, `scripts/factory/` or `.github/factory/`
dispatches each factory workflow with `dry_run: true`. Smoke tracks returned
run IDs and requires the expected probe jobs to pass on the tested SHA.
A timeout, missing receipt or run for a
different SHA files an incident; none establishes a failure of that merge.
GitHub rejecting a dispatch with `404` or `422` counts as a failure only
while `main` still names the merge. Recovery records the bug before minting
the App token. A verified failure can propose at most one revert per original
PR; normal merge checks still apply.

`CI` runs `ci-core` and `ci-ios` for pull requests, merge groups and pushes
to `main`. Completion wakes the controller. GitHub's native queue checks
the merge-group SHA, not the previously tested PR head.
Feature-branch pushes do not start a second CI run. A manual dispatch on
a non-`main` ref runs both checks. Dispatch or schedule on `main` runs
artifact packaging without repeating those checks.
The Swift CodeQL shadow and PR-bound trusted checks do not run on that SHA.
The controller requests `gh pr merge --auto` for each eligible ready head.
GitHub orders entries and tests them against `main`. PR branches need no update.
A hold cancels auto-merge or removes the entry: `factory:halt`, `factory:parked`,
`needs:decision`, `factory:major-pending`. If a queue check fails, Factory status
reports the removal. The failed head stays out; eligible Copilot work gets one
bounded repair request. See [ADR 0013](decisions/0013-factory-watchdog.md).

Repair uses fixed, head-bound owner comments: at most one per head and two
per PR, across all repair reasons. Missing or stale trusted checks get a
20-minute grace period after `ci-core` completes. A pending check does not
trigger a nudge. A repeated CI event grants no extra attempt. Two red CI
rounds stop work for a decision. A nudge requires a verified successful
`main` simulator run and fewer than three possibly failing PRs since then.
An unknown runner or session state blocks the nudge. The controller does
not rerun failed runners, restart stuck sessions or resume work by date.
Investigate those cases manually.

[Run 49103299526](https://github.com/changelog-app/changelog/actions/runs/49103299526)
published both unsigned artifacts from `main` before the workflows were combined.
An artifact does not verify signing or installation on a phone.
CI holds no signing credentials and publishes no TestFlight release.
See [owner setup](OWNER-SETUP.md#try-changelog-on-an-iphone).
`CI` packages artifacts on `main`. Every six hours it checks the latest SHA.
If either artifact is missing or expired, it rebuilds both.

### Trusted checks

Both trusted-check jobs run the same `main` revision after PR CI. The evaluator
compares the recorded PR base and head by object ID and reads changed blobs as
text. It overlays workflow changes on protected `main` only when their original
content matches. Neither job checks out a PR, runs its scripts, or downloads
its artifacts. Unsupported inputs (including binary files, symlinks,
truncated responses, over 200 paths or over 2 MiB of changed blobs) fail
closed. The publishing job rechecks the live PR and posts results on its
head with a Checks-write token from `changelog-checks` (App ID `6187041`)
in `factory-checks`. The evaluator stays in `factory` without an App key.
Before marking a PR ready or requesting admission, the controller verifies
all four successes for the live PR, base and head. During the
[#161 rollout](decisions/0010-control-plane.md), Factory status reports failures
without blocking admission. Once blocking resumes, a failed recheck withdraws
an existing queue entry or disarms pending auto-merge.
Check summaries contain fixed reason codes, never paths, excerpts or API errors.
Factory status distinguishes checks awaiting publication (`check_pending`) from
evidence it cannot bind to the live PR (`check_unverified`).
Under the [#159 decision](https://github.com/changelog-app/changelog/issues/159#issuecomment-7679993350),
`factory/review` does not require independent model review. Guardrail changes, including assignment-secret
allowlist changes, appear in Factory status and the weekly digest.

For `factory/plan-scope`, link exactly one open plan issue via GitHub's
closing-issue link. Owner posts one unedited comment on that issue:

```text
/approve-scope #17 123456
["App/Example.swift", "Packages/Core/Tests/CoreTests/Example*"]
```

Replace `17` with the PR number and `123456` with the numeric ID of the
unchanged Factory plan comment (from its permalink). Approve only the paths
needed for that plan, including both ends of a rename. Up to 25 paths;
wildcards may match only a filename suffix after a literal prefix. A plain
`/approve` resolves an assignment decision but grants no file scope.
Rerun the PR’s CI after approval. Each evaluation checks the seven-day
approval window and binds the result to the current base and head.

The four trusted results bind issuer, PR number, base and head.
A green result from another PR with the same commit is insufficient.
Do not require PR-only contexts on merge groups without a verified issuer
for those groups.
GitHub’s manual merge UI checks the commit, not this PR binding. A passing result is a
snapshot: expiry or a later issue edit does not revoke it. Keep ADR 0010’s
residual risk until enforcement is verified. Signing and TestFlight follow
public hardening.

### Dependabot

Groups action and Swift patch/minor updates. Seven days cooldown. Three
open update PRs per ecosystem. Generated gh-aw lock files excluded; change
their pins only via pinned gh-aw recompile. Read-only PR CI runs SHA-pinned
`dependabot/fetch-metadata`. Its success on the current head is a hint, not
authorization. The controller independently checks the signed Dependabot
commit before triage. Patch and minor updates follow normal admission gates.
Major updates wait for Copilot review. For Firebase SDK majors, the owner first approves the review.
After Copilot finishes, the owner replies `/accept <head SHA>` to accept the upgrade or `/defer <head SHA>` to keep it on hold.
Live assignment isolation coverage remains [open](https://github.com/kivarsha/changelog/issues/28).

### Decisions and parking

Only owner decisions and the stall alert use the pinned [Decisions inbox](https://github.com/kivarsha/changelog/issues/79)
([ADR 0014](decisions/0014-decision-inbox.md)). Source links its inbox
comment without a mention. Inbox batches notices for 30 minutes.
Urgent or blocking decisions can notify owner immediately. Rolling report
links inbox and waiting issues. Legacy source briefs keep answers.
Phone-push delivery still needs owner confirmation. Weekly digest links
issues and PRs marked `needs:decision`, including parked briefs awaiting answers.

Only `kivarsha` answers: 👍 accepts the recommended letter, 🚀 selects A,
🎉 selects B, ❤️ selects C, 👎 holds, and 😕 asks a question. 👀 grants no approval.
Commands: `/decide A` or `/approve` on source; `/decide #34 A`
or `/approve #34` in inbox. A qualified reference must name this repository.
The controller polls reactions on its backup schedule. A source comment
can wake it without waiting for a poll.
Latest inbox decision wins. Tied answers need clarification.
For legacy source briefs, remove conflicting command replies before retrying.
A sole `/reject` answers the question for status and parking but never authorizes assignment.

`needs:decision` and `decision:made` show status, not authorization. The
isolated assignment job rechecks the issue, edit state, source plan and live
owner answer before assigning. Neither a label nor unparking grants approval.
A verified decision receipt adds the chosen option and receipt link to kickoff.
A hold, question, or ambiguous answer blocks assignment.
High risk and checked sensitive areas still require a decision pending #38.
GitHub has no atomic check-and-assign operation: a later hold cannot cancel
an already-started session.

An answer clears `factory:parked` only for a decision-specific deferral.
The bot's unedited parking notice must identify the active parking label
event and say `Resume when: the owner answers plan comment <plan-id>.`
The controller checks both source and inbox answers. A dependency park
requires evidence that the specified dependency was completed.
An isolation check, dependency, unknown condition or `factory:halt` remains
in force after the owner answers.

If plan verification fails, the workflow removes its own unverified plan
comment. Allowlisted author can add the label to retry planning. Prior
brief blocks replanning; old reply cannot authorize new plan. Use new issue
in that case. Recovery still needs end-to-end test.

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
The queue uses creation time. `FACTORY_MAX_IN_FLIGHT` sets normal capacity
(default 3). One labeled `factory:unblocker` may occupy an extra slot.
When normal work finishes, its slot is free even if the unblocker is still active.
A `Blocked by #N` line alone does not grant the extra slot. Shared file paths
do not block assignment. A skip does not reset queue age. The next sweep
picks up slots freed by closed or parked work.

Actions has planned $50 monthly cap; AI and other usage need separate limits.
Escalate unresolved decisions, failed security gates, suspected exposure,
billing uncertainty to owner. Never assume alert is spending stop.
