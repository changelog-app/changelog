# Control-plane merge policy

Status: Accepted; updated by owner decision

## Context
Factory enforcement changes need independent safeguards.

## Decision
Control-plane changes auto-merge under the same required checks as other PRs.
Under the [2026-12-13 choice C receipt](https://github.com/changelog-app/changelog/issues/159#issuecomment-7679993350),
`factory/review` passes without independent review of control-plane changes.
The owner accepts this risk. Plan scope, privacy and workflow invariants
still run. Report merged guardrail changes in Factory status
and in the weekly digest ([#144 decision receipt](https://github.com/changelog-app/changelog/issues/144#issuecomment-7669699095)).
The `factory:halt` kill switch remains.
Rulesets, repository settings and environment secrets remain outside agents'
reach and require owner credentials.
Privileged automation uses `workflow_run` after CI, `issue_comment` where a
decision is needed, and scheduled reconciliation. These workflows run from
`main`, read live PR state through GitHub's API, and do not check out PR code
or consume run artifacts. Under the [owner decision in #143](https://github.com/changelog-app/changelog/issues/143),
the merger admits each eligible head independently. GitHub serializes merges.

The [choice A receipt in #161](https://github.com/changelog-app/changelog/issues/161#issuecomment-7681966839)
amends [#151](https://github.com/changelog-app/changelog/issues/151).
Before marking a PR ready or requesting queue admission, check
`factory/invariants`, `factory/privacy`, `factory/plan-scope` and `factory/review`.
To count a pass, each must report completed `success` on the live head, from `FACTORY_CHECKS_APP_ID`
(not the merge App), with `external_id` equal to `factory:v1:<PR>:<base SHA>:<head SHA>`.
Start in warn mode. Report trusted failures with fixed reason codes in Factory status;
they do not block admission. A failure breaks the streak. Three consecutive distinct
real PRs passing all four checks permanently restore blocking. Reruns cannot count
as extra PRs. Pending checks neither count nor break a streak. In blocking mode,
missing or failed verification prevents admission.
On reconciliation, withdraw any queue entry or pending auto-merge request that no longer qualifies.
Holds and required CI checks apply in both modes. The [#84 canary decision](https://github.com/changelog-app/changelog/issues/84#issuecomment-7651784643)
requires the daily canary to pass all four trusted checks before admission,
including during rollout. It grants no scope outside the dated one-line change.
The serialized merger keeps the streak on [merged PR #154](https://github.com/changelog-app/changelog/pull/154).
It verifies the writer App's comment and label event and reads back each change. An unverifiable record blocks
admission; the public Factory status table cannot reset or authorize the mode.
If `main` advances, old successes no longer qualify. Rerunning PR CI triggers
evaluation against the new base without changing the PR branch.

Ruleset `29270149` still requires only `ci-core` and `ci-ios`. The trusted
publisher runs after PR CI, not on `merge_group`. A PR-head result proves
nothing about the queue's synthetic SHA. Do not require these contexts in the
ruleset without evidence that all four report on that SHA. Environment checks
use the evaluator's read-only workflow token. No App permission changes or owner setup are needed.

The [#152 decision receipt](https://github.com/changelog-app/changelog/issues/152#issuecomment-7671608753)
replaces the tick and watchdog dispatch chain with one controller. Route
events to separate jobs and use one off-minute backup cron. No self-dispatch.
See [ADR 0013](0013-factory-watchdog.md) for triggers and queue failures.
CI rejects any workflow that declares `pull_request_target`; GitHub's
default public-repo policy blocks that event at startup.

The merger's `enable` job uses a short-lived installation token from
`factory-write` for readiness and native auto-merge. The App has no bypass.
Its merges can trigger `push` workflows on `main`. After the first verified
App merge, withdraw legacy requests armed by `github-actions[bot]`. Recheck
each head before requesting admission with the App. Under [#78](https://github.com/kivarsha/changelog/issues/78#issuecomment-7651446188)
and its [decision receipt](https://github.com/kivarsha/changelog/issues/79#issuecomment-7651355060),
the merger skips PR writes when minting fails. A workflow-token fallback
could arm a PR outside the App-controlled handoff.

After a factory merge, smoke dispatches read-only probes on `main`. A failed
probe can open one revert PR per original PR under the
[#108 decision receipt](https://github.com/kivarsha/changelog/issues/108#issuecomment-7662003915).
Only the separate recovery job uses the write App for this purpose.
It files a bug with job evidence. Never revert a revert, push to `main`,
or bypass a halt or required check.

The controller's bounded repair job may use `GH_AW_AGENT_TOKEN` in `factory-assign`
to post a fixed, head-bound repair request as the owner. Bot-authored
mentions do not wake Copilot. The PAT-bearing write runs from `main`, with no
checkout, artifact download, or PR code execution. The rolling report
continues to use the Actions token.

## Consequences
Owner accepts residual risk: agent could weaken in-repo guard for future
PRs. Iteration 1 relied on strict CI; accepted, time-boxed gap. Trigger migration
avoids public-repository `pull_request_target` startup failure; artifact and
API data remain untrusted, privileged jobs must not execute either.

## Rollout

- [#47](https://github.com/kivarsha/changelog/pull/47) merged trusted check
  workflows and merge checks for the exact PR, base and head.
  [#89 decision receipt: A](https://github.com/kivarsha/changelog/issues/89#issuecomment-7659535044)
  separates the check issuer from the merger. Only `publish` mints a
  `changelog-checks` token in `factory-checks`, limited to Checks write.
  This App issues the checks; `evaluate` uses no App key.
  The independent issuer's integration ID is `6187041`.
- [#63](https://github.com/kivarsha/changelog/issues/63#issuecomment-7648078277)
  verified an App-armed merge triggered `push` workflows on `main`.
  Owner set `FACTORY_APP_MERGE_VERIFIED=true`. Legacy arming migration enabled.
