# Control-plane merge policy

Status: Accepted; updated by owner decision

## Context
Factory enforcement changes need independent safeguards.

## Decision
Control-plane changes auto-merge under the same required checks as other PRs.
Owner decision 2026-12-13 (direct, coordinator relay) removes PR-time trusted
checks (`factory/invariants|privacy|plan-scope|review`, App `changelog-checks`),
post-merge smoke with auto-revert, and the Swift CodeQL shadow. Supersedes
[#159 choice C](https://github.com/changelog-app/changelog/issues/159#issuecomment-7679993350),
[#161 choice A](https://github.com/changelog-app/changelog/issues/161#issuecomment-7681966839),
[#151](https://github.com/changelog-app/changelog/issues/151), [#89](https://github.com/kivarsha/changelog/issues/89#issuecomment-7659535044)
and [#108](https://github.com/kivarsha/changelog/issues/108#issuecomment-7662003915).
Admission = required `ci-core` + `ci-ios`, finished Copilot session, no hold.
Replacement: controller scans each push to `main` for denylist terms; hit →
halted revert PR (`factory:halt` + `factory:privacy`) + one #79 card.
Same decision removes the Pages dashboard; pinned #147 Factory status is the view.
Workflow invariants still run in CI. Report merged guardrail changes in Factory status
and in the weekly digest ([#144 decision receipt](https://github.com/changelog-app/changelog/issues/144#issuecomment-7669699095)).
The `factory:halt` kill switch remains.
Rulesets, repository settings and environment secrets remain outside agents'
reach and require owner credentials.
Privileged automation uses `workflow_run` after CI, `issue_comment` where a
decision is needed, and scheduled reconciliation. These workflows run from
`main`, read live PR state through GitHub's API, and do not check out PR code
or consume run artifacts. Under the [owner decision in #143](https://github.com/changelog-app/changelog/issues/143),
the merger admits each eligible head independently. GitHub serializes merges.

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

The controller's bounded repair job may use `GH_AW_AGENT_TOKEN` in `factory-assign`
to post a fixed, head-bound repair request as the owner. Bot-authored
mentions do not wake Copilot. The PAT-bearing write runs from `main`, with no
checkout, artifact download, or PR code execution. The rolling report
continues to use the Actions token.

## Consequences
Owner accepts residual risk: agent could weaken in-repo guard for future
PRs; no PR-time privacy or scope gate, private text public until revert merges. Iteration 1 relied on strict CI; accepted, time-boxed gap. Trigger migration
avoids public-repository `pull_request_target` startup failure; artifact and
API data remain untrusted, privileged jobs must not execute either.

## Rollout

- [#47](https://github.com/kivarsha/changelog/pull/47) added trusted checks;
  2026-12-13 owner decision removed them (env `factory-checks` and App
  `changelog-checks` retired by owner).
- [#63](https://github.com/kivarsha/changelog/issues/63#issuecomment-7648078277)
  verified an App-armed merge triggered `push` workflows on `main`.
  Owner set `FACTORY_APP_MERGE_VERIFIED=true`. Legacy arming migration enabled.
