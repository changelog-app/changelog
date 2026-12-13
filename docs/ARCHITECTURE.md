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

Strict CI live. Trusted scope, privacy, invariants and review gates not enforced.

### Autonomy acceptance gate

Status: unverified. Keep human and laptop recovery available until all three
conditions hold:

1. Three consecutive UTC days each have a daily canary merged within two
   hours of issue creation. Link the tick, issue, planner output, assignment,
   Copilot PR, successful `ci-core` and `ci-ios` runs on the merged PR head,
   and native merge. A skipped day, a tap, a bypass or a relaxed check breaks
   the streak.
2. One weekly drill recovers within 30 minutes. Record the tick that stopped
   before self-dispatch and suppressed its own wake. Link the first subsequent
   tick that resumed the sweep through a GitHub event or backup cron. Use
   GitHub timestamps for elapsed time. A manual restart fails the drill.
3. The preceding 72 hours have zero human or laptop dispatches. Missing
   history is unknown, not zero.

Only then report **verified autonomous**. A green isolation probe or an
ordinary merged PR does not count as a daily canary.

The [owner's decision](https://github.com/kivarsha/changelog/issues/84#issuecomment-7651784643)
preauthorizes only the trusted tick's `factory:canary` idea with the canary
marker and an exact plan to replace one synthetic line in `docs/factory-canary.md`.
Any deviation takes the normal planning and approval path. A label or copied
marker alone grants nothing.

The [tick](https://github.com/kivarsha/changelog/issues/82) checks live queues.
The [stall alert](https://github.com/kivarsha/changelog/issues/102) posts one
Decisions card for the oldest eligible issue or PR after four hours without
progress. A missed canary must use the same incident path.
The retro and dashboard still need tick observations for creation-to-merge
lead time and the age of the oldest eligible item. An issue's last edit or
a PR's green-to-merge time cannot establish either measurement.
The [owner chose GitHub-only recovery](https://github.com/kivarsha/changelog/issues/84#issuecomment-7651497829).
If both events and backup cron stop, no in-repository job can detect the wedge
or send a card until GitHub starts another run.

### Public dashboard

`factory-dashboard.yml` rebuilds the [Pages dashboard](https://github.com/kivarsha/changelog/deployments)
from public issue, PR and Actions metadata on factory events, manual dispatch and a
backup schedule. It runs from `main`; upstream run artifacts and PR code never
enter the build. The snapshot job screens `data.json` before upload. Only the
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

`factory-tick.yml` runs from `main` on dispatch, CI or planner completion,
issue and comment changes, and backup cron at minutes 7 and 37. A PR close
wakes the tick through the slot signal's completion. The PR event itself
never starts privileged jobs. Events carry no assignment or merge authority.

Each wake runs watchdog (including candidate election and auto-merge),
assignment, decisions, Dependabot triage, and the retro due check. Jobs keep
their own token permissions and environments. A bad item does not stop the
other sweeps. The inventory job records failures, last observed progress
and oldest eligible age by queue in one bot-owned watchdog issue comment.
It uses GitHub timestamps and holds the watchdog lock when writing.
Under that lock the tick also edits the pinned **Factory status** issue.
Each open issue and PR has a row. `Since` is the first sweep that observed
that reason on that head. Unchanged rows keep their timestamp. The header
shows the last complete sweep, the remaining REST budget and occupied slots.
Retry counts come from verified controller records; a dash means no count
was reported. Pages reads the same fixed-template table. Neither surface
grants permission to assign, retry or merge.
For stall alerts, inventory compares progress on individual items. A review
on one PR cannot reset another PR's clock. For a new PR head, use GitHub's
last PR update as a conservative bound; later comments on that head do not
count as progress. Planned, unassigned issues and Copilot assignments without
a linked PR use their queue-entry or latest eligibility transition.
Incomplete inventory cannot establish the oldest eligible item.

Daily watchdog maintenance also checks protected `main` factory runs since
the previous successful daily poll. Two consecutive runs with the same job,
failed step and runner exit code file one `bug` labeled `factory:unblocker`.
Timeouts and other recognized terminal errors use the job conclusion instead.
A successful run breaks the streak. The bug links both run attempts.
Unknown diagnostics never become public signatures. Replaying a signature
does not recreate a closed bug.

The watchdog reserves `ci-ios` reruns on the PR for missing simulators,
lost runners, or timeouts without test failures. An outage pauses repair
nudges and parking until a later run passes. Missing outage evidence also
withholds clearance. See [ADR 0013](decisions/0013-factory-watchdog.md) for limits.

The tick counts explicit API attempts, including pagination and retries.
It lists opaque `gh` operations separately: one command can make several
requests. Read retries respect rate-limit headers. A write with an unknown
outcome needs a fresh state check before another attempt.

One full sweep runs at a time. A new full sweep can replace a pending one,
never a running one. If work remains or inventory is incomplete, the final
job waits 300 seconds and dispatches a fresh tick on `main`. An empty queue
needs no sleeping runner. Events and backup cron can restart it.

### Plan and assign

Planner reviews architecture/simplicity, design/accessibility,
security/privacy and tests. Verifier logs fixed reason codes, never rejected
text. Invalid model output gets one retry on the same issue revision after
the bot removes its unverified comment. Retry prompt gets only the code.
Changed or malformed issue input blocks retry. For a missing plan, the
watchdog dispatches the planner on `main` with the issue number, revision
and retry reservation. It does not replay a label. The watchdog lists spent
retries and incomplete plan evidence by issue number without an owner ping.
If invalid model output set `factory:plan-failed`, clear it before explicitly
replanning. The inference token stays outside the gh-aw
agent container. Owner decides consequential options, not routine PRs.
One-way doors need cross-family council when verified tooling supports it.
Assignment live since [#29](https://github.com/kivarsha/changelog/pull/29).
See [idea #55](https://github.com/kivarsha/changelog/issues/55) and
[merged PR #56](https://github.com/kivarsha/changelog/pull/56).
Assignment uses isolated `factory-assign` credentials. See queue rules below.

### Merge and build

Strict ruleset requires `ci-core` and `ci-ios`. Completed Copilot session
required for draft readiness. `Blocked:` stops managed PRs from advancing.
Unless halted, merger checks the full diff before closing a blocked Copilot
draft. Empty or toolchain-pin-only drafts close. Real changes stay open as a
draft with a PR comment. Workflow token parks and comments on the single
linked open issue in this repository. Unverified diffs stay open.

Changelog Factory (`changelog-factory`, `changelog-factory[bot]`) uses
short-lived installation tokens from `factory-write` for readiness,
native auto-merge, watchdog branch updates and post-merge revert PRs. Only the App writes PRs.
If minting fails, the merger skips PR writes. The updater retries once.
App merge triggered `push` workflows and App branch update triggered
`pull_request` CI: [#63 evidence](https://github.com/kivarsha/changelog/issues/63).

On a `main` push, smoke inspects the full first-parent diff. A merged PR
touching `.github/workflows/factory-*`, `scripts/factory/` or `.github/factory/`
dispatches each factory workflow with `dry_run: true`. Smoke tracks returned
run IDs and checks the tested SHA. A timeout, missing receipt or run for a
different SHA files an incident; none establishes a failure of that merge.
GitHub rejecting a dispatch with `404` or `422` counts as a failure only
while `main` still names the merge. Recovery records the bug before minting
the App token. A verified failure can propose at most one revert per original
PR; normal merge checks still apply.

`CI` and `CI iOS` completion wake the factory merger through the tick.
GitHub's native queue requests `ci-core` and `ci-ios` on the merge-group SHA.
The Swift CodeQL shadow and PR-bound trusted checks do not run on that SHA.
Standalone merger dispatch wakes the watchdog with `merge_only=true` to
skip routine reporting and repair nudges.
The watchdog lock covers nomination through branch update. Keep one candidate
while checks progress, even if a Dependabot PR becomes eligible. The election
only proposes the next candidate. Disarm other PRs before arming it, then
record the handoff and any update reservation in a bot-owned watchdog report
comment. Recheck candidate, base and head before
submitting an update. Never repeat a submission for that combination,
even if the response was lost. A confirmed red result,
60 minutes without progress, or a candidate leaving the queue lets the next
eligible PR proceed without another `main` push. See [ADR 0013](decisions/0013-factory-watchdog.md).

Unsigned simulator build verified. Device IPA packaging merged for local
re-signing and sideloading. Successful device build unverified:
[first run failed](https://github.com/kivarsha/changelog/actions/runs/48977482288).
CI holds no signing credentials and publishes no TestFlight release.
See [owner setup](OWNER-SETUP.md#try-changelog-on-an-iphone).
Six-hour sweep builds the latest unbuilt `main` revision. Intermediate
merges can batch into that artifact.

### Trusted checks

Both trusted-check jobs run the same `main` revision after PR CI. The evaluator
compares complete Git trees by object ID, reads changed blobs as text and runs
protected policy. Neither job checks out a PR, runs its scripts, or downloads
its artifacts. Unsupported inputs (including binary files, symlinks,
truncated responses, over 200 paths or over 2 MiB of changed blobs) fail
closed. The publishing job rechecks the live PR and posts results on its
head with a Checks-write token from `changelog-checks` (App ID `6187041`)
in `factory-checks`. The evaluator stays in `factory` without an App key.
Checks remain advisory until the coordinator verifies post-merge publication
and pins all four required contexts to `6187041` in `factory-main`.
Control-plane review starts only after the other three checks pass.
Neither model receives credentials or the privacy denylist. Each round
asks both model families for Blockers. A missing or invalid verdict cannot
pass. `changelog-checks` records each round in the review ledger before
inference. A ledger entry from the former issuer blocks review; switching
issuers must not reset the PR's two-round budget. Second unsuccessful round
sends owner a brief. Guardrail changes, including assignment-secret
allowlist changes, get a post-merge PR summary and weekly digest entry.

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

After pinning, verify the strict ruleset with a synthetic PR. With pins
active, draft-ready and merge gates
check issuer, PR number, base and head in each result. A green result from
another PR with the same commit is insufficient. Only a `CLEAN` PR gets a
head-matched native merge request; pending requests are withdrawn. A behind
PR cannot be armed in pinned mode. Only the recorded candidate may receive
one guarded branch update for its head and `main` SHA before arming.
GitHub’s manual merge UI checks the commit, not this PR binding. A passing result is a
snapshot: expiry or a later issue edit does not revoke it. Keep ADR 0010’s
residual risk until enforcement is verified. Signing and TestFlight follow
public hardening.

### Dependabot

Groups action and Swift patch/minor updates. Seven days cooldown. Three
open update PRs per ecosystem. Generated gh-aw lock files excluded; change
their pins only via pinned gh-aw recompile. Patch/minor PRs can auto-merge
after triage and required checks. Other majors stay blocked until Copilot
assigned and reports release-note review. Firebase SDK majors need owner decision.
Live assignment isolation coverage remains [open](https://github.com/kivarsha/changelog/issues/28).

### Decisions and parking

New briefs share pinned [Decisions inbox](https://github.com/kivarsha/changelog/issues/79)
([ADR 0014](decisions/0014-decision-inbox.md)). Source links its inbox
comment without a mention. Inbox batches notices for 30 minutes.
Urgent or blocking decisions can notify owner immediately. Rolling report
links inbox and waiting issues. Legacy source briefs keep answers.
Phone-push delivery still needs owner confirmation. Weekly digest links
issues and PRs marked `needs:decision`, including parked briefs awaiting answers.

Only `kivarsha` answers: 👍 accepts the recommended letter, 🚀 selects A,
🎉 selects B, ❤️ selects C, 👎 holds, and 😕 asks a question. 👀 acknowledges
receipt only. Commands: `/decide A` or `/approve` on source; `/decide #34 A`
or `/approve #34` in inbox. `kivarsha/changelog#34` also works.
While a decision is open, the tick waits five minutes between sweeps.
Runner queues and sweep duration can extend the poll interval.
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
The daily watchdog sends these parks to the decision controller so it checks
both source and inbox answers. The watchdog checks completed dependencies itself.
An isolation check, dependency, unknown condition or `factory:halt` remains
in force after the owner answers.

If plan verification fails, the workflow removes its own unverified plan
comment. Allowlisted author can add the label to retry planning. Prior
brief blocks replanning; old reply cannot authorize new plan. Use new issue
in that case. Recovery still needs end-to-end test.

### Weekly retro

Seven daily Actions metrics. One numeric ledger comment per ISO week on
controls issue. Group runs by UTC creation day. Count startup failures on
`main`, red push CI on `main`, distinct PR heads with failed required
jobs, and human dispatches of factory workflows. Split observed PR and
planner job durations by Linux/macOS (minutes, not billing). macOS queue
wait: median minutes from job creation to start.
Missing observations stay unknown.
The weekly digest totals dispatches for the final three UTC days of that
week. Use the dashboard's rolling window to evaluate the gate at its
snapshot time.

The first tick at or after Monday 03:37 UTC can publish the previous week's
retro. Same-repository push CI can also publish it. The daily metrics job
shares their concurrency group.
Retro checks the bot-authored digest marker for the previous ISO week-year
before doing weekly work. Collect missing ledger days after missed cron.

Repeated failures or queue delays can produce `factory:improve` issues with
a baseline, target and measurement window. At most three in seven days and
three open. Unknown quota stops publication. Owner submits selected ideas
through normal planner and assignment checks. Only proposals that lower
rigor need a Decisions inbox brief. Current templates preserve every check.
No model, assignment credential, PR checkout or run artifact. `factory:halt`
on controls pauses collection and filing.

Digest links verified PR stalls after two red CI rounds. No routine owner
mention. Compare agent docs and README status with merged work and open
issues. Batch README status changes in one PR; use `humanizer`. This step
remains manual: retro has no approved PR publishing credential.
Hidden numeric data on the digest records the queue collector's rechecks
per merge, p95 green-to-merge minutes and sample counts for the whole week.

### Assignment queue

One main-only assignment job handles planned issues and Dependabot majors.
Count live Copilot PRs and pending assignments once. Closed, parked, halted,
and rejected issues and PRs do not occupy slots. The watchdog lists holders.
Cap skips log the holders in the job and its summary. Stuck-session recovery
checks the assignment, session, links, and pushes before freeing a slot.
After more than 24 hours idle, park the issue with a reason and unassign Copilot.
Keep existing retry limits. Recheck eligibility before reassigning.
Dependabot triage records
the approved major-update head so a stale label cannot authorize a new head.
Copilot's completion reply must postdate the head commit. Its final nonblank,
unquoted line must be exactly `Factory major review complete.`
The queue uses creation time. `FACTORY_MAX_IN_FLIGHT` sets normal capacity
(default 3). One labeled `factory:unblocker` may occupy an extra slot.
When normal work finishes, its slot is free even if the unblocker is still active.
A `Blocked by #N` line alone does not grant the extra slot. The queue compares
backticked plan paths with live PR diffs (including renamed paths). Dependabot
PRs do not block planned issues on overlap. Log the overlapping PR on a skip.
A skip does not reset queue age. A no-secret workflow relays close and park events
to the same queue sweep. If GitHub suppresses the event, such as for a PR
with a merge conflict, the next tick can pick up the free slot.

Actions has planned $50 monthly cap; AI and other usage need separate limits.
Escalate unresolved decisions, failed security gates, suspected exposure,
billing uncertainty to owner. Never assume alert is spending stop.
