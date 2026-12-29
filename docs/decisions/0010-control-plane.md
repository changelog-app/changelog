# Control-plane merge policy

Status: Accepted; updated by owner decision

## Context
Factory enforcement changes need independent safeguards.

## Decision
Control-plane changes auto-merge under the same required checks as other
PRs. Owner decision 2026-12-13 (direct, coordinator relay) removes PR-time
trusted checks (`factory/invariants|privacy|plan-scope|review`, App
`changelog-checks`), post-merge smoke with auto-revert, Swift CodeQL shadow
and Pages dashboard (pinned #147 Factory status replaced it; #147 itself retired 2026-12-22). 2026-12-15
(#97 gap): Swift CodeQL returns inside CI job `build` (nightly on main tip since owner
2026-12-18 Mac budget); any finding fails it. No upload (default setup, kept for actions, python, ruby,
blocks advanced uploads). Owner, 2026-12-29, from chat: the Mac builder makes all app changes, and the factory files its own
tickets only when `main` breaks; someone has to notice recurring failures. So a finding opens no idea (until then one
`factory:codeql` idea per rule + file, coordinator relay 2026-12-15; none was ever filed). It still turns the scan red, and the
controller posts one lasting bot-log line (#84) per finding with the run, without the finding's text (`autonomy.scan_notices`). Owner 2026-12-15: factory/docs-only
PRs skip ci-ios (job `paths`, `scripts/ci_paths.py` `TRIGGERS`). Owner 2026-12-26 (chat, coordinator relay; changes his
2026-12-20 call that merge groups compile): merge groups start no Mac job. 115 compiles since then found no failure and 47
lost their Mac; app PRs queued 43 min on average, 10 without it. Accepted risk: two PRs that don't build together reach
`main`; the `testflight` job is their first build, and a build error there opens a top-priority fix idea. In return the
PR's own iOS round, passed on its head, is checked by admission for every PR and by `testflight`'s proof for every PR in
the push. Supersedes
[#159 choice C](https://github.com/changelog-app/changelog/issues/159#issuecomment-7679993350),
[#161 choice A](https://github.com/changelog-app/changelog/issues/161#issuecomment-7681966839),
[#151](https://github.com/changelog-app/changelog/issues/151), [#89](https://github.com/changelog-app/changelog/issues/89#issuecomment-7659535044)
and [#108](https://github.com/changelog-app/changelog/issues/108#issuecomment-7662003915).
Admission = required `ci-core` + `ci-ios`, finished Copilot session, no
hold. Owner heartbeat comment on #147 (owner decision 2026-12-13, option A)
= wake only: sweep jobs recheck live state; grants no admission, assignment
or merge authority. Replacement: controller scans each push to `main` for denylist terms
and non-noreply commit addresses; hit → halted revert PR (`factory:halt` +
`factory:privacy`) + one owner card on that PR (was #79; owner 2026-12-22). Scan reads the push as a whole and each of its
commits, text `main` already had left out. Term only in an earlier commit → no revert, one issue: same labels, same halt,
same 24 h reminder; closing it lifts the halt (owner 2026-12-28, chat). Issue names no term, file, line or commit. Job
`privacy` posts it (`issues: write`, Actions token, fixed words): a job or key of its own would point at one push. For the
same reason the issue holds no push ID: one opened since a push covers it, also on a re-run. Owner looks it up with
`privacy_scan find FILE` on his own machine. Workflow invariants still run in CI.
Report merged guardrail changes in the weekly digest (#84 bot log since 2026-12-22)
([#144 decision receipt](https://github.com/changelog-app/changelog/issues/144#issuecomment-7669699095)).
`factory:halt` kill switch remains. Rulesets, repository settings and
environment secrets stay outside agents' reach; changes need owner
credentials.

Privileged automation runs from `main` on `workflow_run` after CI,
`issue_comment` where a decision is needed, and scheduled reconciliation;
reads live PR state via API; never checks out PR code or consumes run
artifacts. Under the [owner decision in #143](https://github.com/changelog-app/changelog/issues/143),
merger admits each eligible head independently; GitHub serializes merges.
CI rejects any workflow declaring `pull_request_target`; GitHub's default
public-repo policy blocks it at startup.

[#152 decision receipt](https://github.com/changelog-app/changelog/issues/152#issuecomment-7671608753)
replaces tick and watchdog dispatch chain with one controller: events
routed to separate jobs, one off-minute backup cron, no self-dispatch.
Backup wake now owner heartbeat (owner decision 2026-12-13, option A).
Triggers and queue failures: [ADR 0013](0013-factory-watchdog.md).

Merger `enable` job uses a short-lived `factory-write` installation token
for readiness and native auto-merge. App has no bypass; its merges can
trigger `push` workflows on `main`. Recheck each head before requesting
admission. Under [#78](https://github.com/changelog-app/changelog/issues/78#issuecomment-7651446188)
and its [decision receipt](https://github.com/changelog-app/changelog/issues/79#issuecomment-7651355060),
merger skips PR writes when minting fails: workflow-token fallback could
arm a PR outside the App-controlled handoff.

Bounded repair may use `GH_AW_AGENT_TOKEN` in `factory-assign` to post a
fixed, head-bound repair request as the owner; bot mentions do not wake
Copilot. Since 2026-12-29 only on designs, and the merge of `main` elsewhere
([owner, from chat](https://github.com/changelog-app/changelog/pull/858#issuecomment-8184135414), [ADR 0026](0026-mac-builder-pilot.md)). That write runs from `main`: no checkout, artifact download or PR
code. Reporting uses the Actions token. Same token, same environment starts
`mac-builder.yml` ([ADR 0026](0026-mac-builder-pilot.md)): fix rounds in `repair`,
lost builds and the owner's planned ideas in `builder-restart` (owner
2026-12-28, from chat).

## Consequences
Owner accepts residual risk: agent could weaken in-repo guards for future
PRs; no PR-time privacy or scope gate; private text public until revert
merges, in history also after it. Iteration 1 relied on strict CI: accepted, time-boxed gap. Trigger
migration avoids public-repository `pull_request_target` startup failure;
artifact and API data stay untrusted; privileged jobs execute neither.
[#47](https://github.com/changelog-app/changelog/pull/47) added trusted checks;
owner decision 2026-12-13 removed them and retired env `factory-checks`
and App `changelog-checks`.
[#63](https://github.com/changelog-app/changelog/issues/63#issuecomment-7648078277)
verified an App-armed merge triggers `push` workflows on `main`; owner set
`FACTORY_APP_MERGE_VERIFIED=true` and legacy `github-actions[bot]` requests
were migrated. Code no longer reads that variable.
