# Dev loop and self-improving factory

Status: research, 2026-12-11. Not a decision. Proposed changes go through
normal PR gates. Baseline only: 118 runs, 216 jobs, PRs #1–#8, issues
#4–#5, all from 2026-12-11.

## Merged since baseline (before consolidation)

This section records the pre-consolidation factory. For current CI, controller
and digest behavior, see [Architecture](../ARCHITECTURE.md#how-the-factory-works).

- `CI` keeps branch checks. `CI iOS` runs on PRs and pushes to `main`.
  Copilot setup checks use path filters. `CI iOS` selects an available
  simulator; the pinned tuple and zero-test check below remain proposals.
- `scripts/check.sh` exists for local checks; CI has separate steps.
  `.github/workflows/codeql-swift-shadow.yml` exists. Default CodeQL
  switchover unverified.
- `.github/factory/models.yml` pins high `gpt-6.2-astra` and mid
  `gpt-6.2-sol`. Planner and threat detection pins match the role map.
  Assignment reads that map, including its Dependabot pin.
- [ADR 0010](../decisions/0010-control-plane.md) tracks live merge evidence
  and unverified enforcement. [ADR 0011](../decisions/0011-iterative-factory.md)
  tracks the idea-to-merge loop.
- [#36](https://github.com/changelog-app/changelog/issues/36) shipped a
  deterministic retro, not gh-aw. `.github/workflows/factory-retro.yml`
  collects the previous week's metrics when the digest is due. `scripts/factory/retro.py`
  proposes speed-only fixes with `factory:improve`, at most 3 in 7 days and
  3 open. Owner submits ideas. Live scheduled publication unverified here.

## Baseline findings

- Loop blocker found: 13 of 13 `pull_request_target` runs ended
  `startup_failure`. Auto-merge and Dependabot triage never started.
  #9 moved both to `workflow_run` and schedule. Baseline did not verify arming.
- Critical path `ci-ios`, median 364 s. Build 34–57 s, test 0.005 s, wait
  before first test 180–322 s (8 runs). Xcode 27.1 picked iOS 27.2 runtime.
- 13 of 22 branch SHAs ran `ci-ios` twice (`push` and `pull_request`): 72.5
  extra macOS minutes.
- CodeQL Swift autobuild idles ~9 min, then compiles only `Packages/Core`.
  `App/` not scanned.
- 3 of 4 red agent-branch commits failed checks runnable before push.
- Planner: 7 min idea to plan, 5.8 AIC avg per run, model `gpt-6.2-sol` (mid
  tier). Threat detection ran `claude-haiku-5.5`, which owner rules out.
- Caching, sharding, mise, flaky SaaS: skip; gain under 40 s or no data.
- Original loop proposal: daily numeric metrics, then weekly gh-aw retro.
  At most 3 proposals; owner files each. Rigor changes become briefs.

## Evidence

| Phase | n | Median | Note |
|---|---|---|---|
| Idea to plan comment | 2 | 7.0 min | #4 7.1, #5 6.8 |
| Planner run, wall | 3 | 8.9 min | 6 jobs; model step 54 s |
| Brief to owner reply | 1 | 84 s | #5 |
| Assign to agent PR | 0 | n/a | assignment disabled |
| `ci-preflight` | 37 | 11 s | |
| `ci-core` | 35 | 66 s | setup-swift 38 s |
| `ci-ios` | 34 | 364 s | queue median 3 s, max 511 s |
| CodeQL `Analyze (swift)` | 12 | 624 s | `macos-26-arm64` |
| Copilot Setup Steps job | 23 | 62 s | runs on every push |
| PR open to merge | 2 | n/a | #2 58 min, #6 12 min |
| Planner AIC | 3 | 5.3 | 17.3 total |

Sources: `gh run list`, jobs API, job logs, `gh aw logs --json`. Public
standard runners bill $0. AIC = GitHub AI Credits, $0.01 each.

| Red `ci-core` step, unique SHAs | n | Runnable before push |
|---|---|---|
| Verify the planner lock | 2 (1 Dependabot) | yes, needs gh-aw |
| Scan without executing PR source | 1 | yes |
| Check Core boundary and lint | 1 | yes |
| setup-swift | 1 | no |

## Candidates

| Candidate | License, maintenance | Gain from data | Verdict |
|---|---|---|---|
| Move `ci-ios` to own workflow on `pull_request` and `main` | built in | 72.5 macOS min at baseline | now |
| Setup-steps path filter | GitHub docs pattern | 26 baseline runs | now |
| Pinned Xcode/runtime/device, timed boot | Apple tools | target 180–322 s wait | now, measured |
| xcbeautify `--renderer github-actions` | MIT; 3.2.1 preinstalled | 868-line log to annotations | now |
| xcresult summary, zero-test fail | Apple `xcresulttool` | failures on checks page | now |
| `scripts/check.sh` before push | repo script | 3 of 4 red commits | now |
| Pin model tiers; credit caps | gh-aw MIT | default cap 1,000 AIC/run | now |
| CodeQL Swift advanced setup on `macos-26` | codeql-action MIT | ~8 min per run; `App/` coverage | now, shadow first |
| SwiftPM or DerivedData cache | actions/cache MIT v6.1.0 | 16 s and 34–57 s builds | later, build over 3 min |
| Path-skip `ci-ios` | `git diff` or dorny/paths-filter MIT | factory PRs touch `.github/` | later; needs trusted diff; brief |
| Sharding | built in | 1 test | skip |
| mise; Mint | MIT; mise v2026.12.6 active; Mint last release 2025-06 | pins already sha256-checked | skip |
| `-retry-tests-on-failure` | Apple | hides flakes | brief only |
| Flaky metric; Trunk, BuildPulse | API; SaaS free tiers | 1 test; SaaS egress | metric later; SaaS skip |
| Snapshots, screenshots; Codecov | swift-snapshot-testing MIT 1.19.7; Codecov MIT v7.1.1 | no UI; llvm-cov prints | later; Codecov skip |
| Agent Merge red-CI repair | GitHub native; AIC | unverified for agent PRs | later |
| agentics `ci-doctor`, `ci-coach`, `q`; agentic-ops audit | MIT | open PRs, broad tools | later |
| DevLake; Four Keys | Apache-2.0; archived | needs DB and Grafana | skip |

## Original adopt-now proposals

Baseline snippets passed `actionlint` 1.7.12 (with shellcheck) and `zizmor`
1.33.1. gh-aw snippets compiled with v1.4.8. macOS steps were not run.

1. Move job `ci-ios` unchanged into `.github/workflows/ci-ios.yml`; point
   `REQUIRED_JOBS` in `scripts/factory/workflow-invariants.rb` at it. Branch
   pushes keep `ci-preflight` and `ci-core`. No `ci-ios` check exists until
   PR run. Required check stays pending. Rejected: job-level `if` posts
   skipped `ci-ios`, counts as passing, while #9 arms auto-merge once `CI`
   succeeds. Canary Copilot draft PR, Dependabot PR and branch update.

```yaml
name: CI iOS
on:
  push:
    branches: [main]
  pull_request:
permissions: {}
```

2. `copilot-setup-steps.yml`: limit `push` to `main`, add `pull_request`,
   and give both `paths: [.github/workflows/copilot-setup-steps.yml,
   scripts/install-ci-tools.sh]`.

3. `ci-ios` experiment. Pin one tuple, wait for boot, time each step, fail on
   zero tests. Keep if median `ci-ios` < 240 s over 5 runs; else revert.
   `macos-26` fallback needs own tuple.

```yaml
    env:
      DEVELOPER_DIR: /Applications/Xcode_27.2.app/Contents/Developer
    steps:
      # checkout and pinned XcodeGen unchanged
      - name: Boot iPhone 17 on iOS 27.2
        run: |
          udid="$(xcrun simctl list devices available -j | jq -r \
            '.devices["com.apple.CoreSimulator.SimRuntime.iOS-27-2"][]? | select(.name == "iPhone 17") | .udid' | head -n 1)"
          test -n "$udid"
          echo "SIM_UDID=$udid" >> "$GITHUB_ENV"
          xcrun simctl bootstatus "$udid" -b
      - name: Build and test simulator
        run: |
          set -o pipefail
          xcodegen generate
          xcodebuild -project Changelog.xcodeproj -scheme Changelog \
            -destination "platform=iOS Simulator,id=$SIM_UDID" \
            -resultBundlePath "$RUNNER_TEMP/ci-ios.xcresult" CODE_SIGNING_ALLOWED=NO build test 2>&1 |
            tee "$RUNNER_TEMP/xcodebuild.log" | xcbeautify --renderer github-actions
      - name: Require tests and summarize
        if: ${{ !cancelled() }}
        run: |
          xcrun xcresulttool get test-results summary --path "$RUNNER_TEMP/ci-ios.xcresult" > "$RUNNER_TEMP/tests.json"
          jq -r '"### ci-ios \(.result): \(.passedTests)/\(.totalTestCount) passed",
            (.testFailures[]? | "- \(.testName): \(.failureText)")' "$RUNNER_TEMP/tests.json" >> "$GITHUB_STEP_SUMMARY"
          jq -e '.totalTestCount > 0' "$RUNNER_TEMP/tests.json" > /dev/null
```

4. `scripts/check.sh`, fail fast: export `LINUX_SOURCEKIT_LIB_PATH` directly;
   gitleaks, actionlint and zizmor with CI flags; gh-aw lock compile and diff;
   then every `ci-core` step, boundary canary included. `ci-core` runs it.
   `ci-preflight` stays independent; must not run PR code. Add gh-aw
   v1.4.8 (sha256
   `706ecc3eb412d19e0fa4059c87bf8e18c945e61d1e599792697e76886a567826`) to
   `scripts/install-ci-tools.sh`. `AGENTS.md` Commands: run before push.

5. Pin planner tier and caps in `factory-planner.md`, merged into existing
   keys. Recompile with pinned `--action-tag`. Owner also sets Copilot
   AI-credit budget: user budgets are hard stops; $50 Actions cap does not
   cover AIC.

```yaml
model: opus?effort=high
max-ai-credits: 50
max-daily-ai-credits: 150
safe-outputs:
  threat-detection:
    model: opus?effort=high
    max-ai-credits: 50
```

6. CodeQL shadow run. GitHub (2026-10-19): Xcode 27 cannot trace Swift
   builds; CodeQL does not support Swift 6.4. Run on `macos-26` beside
   default setup, upload off. Owner switches only after `App/` and Core
   extract and all four languages keep PR, `main` and schedule coverage.

```yaml
      - uses: github/codeql-action/init@819595899d1cfe1cc8699600736abce75d59edb3 # v4.39.6
        with: {languages: swift, build-mode: manual}
      - run: xcodegen generate && xcodebuild -project Changelog.xcodeproj -scheme Changelog -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO build
      - uses: github/codeql-action/analyze@819595899d1cfe1cc8699600736abce75d59edb3 # v4.39.6
        with: {upload: never}
```

## Model tier proposal

Owner rule: two tiers; no Haiku, flash or other low tier. Business includes
all models below. Price per 1M tokens, input/output.

| Tier | Models | Price |
|---|---|---|
| high | Opus 5.5 high effort; GPT-6.2 Astra | $4/$20; $8/$40 |
| mid | Sonnet 5.5; Opus 5.5 lower effort; GPT-6.2 Sol | $2/$10; $4/$20; $2/$10 |

| Role | Knob | Tier, floor |
|---|---|---|
| Planner (security lens, briefs) | gh-aw `model:` | high, high |
| Threat detection | `safe-outputs.threat-detection.model` | high, high |
| Cross-family reviewer, council | gh-aw `model:` | high, high |
| Implementer, sensitive or high-risk plan | assign API `agent_assignment.model` | high, high |
| Implementer, routine | same | mid, mid |
| Dependabot major review | same; sent `""` at baseline | mid, mid |
| Retro, digests | gh-aw `model:` | mid, mid |
| Triage, reminders | deterministic scripts | none; mid if a model is added |

Verified knobs: gh-aw aliases with `?effort=`; assign API `model` (empty
means auto); custom agent `model:`. No API effort field. Pin every role:
unpinned defaults can pick excluded models.

Single source, `.github/factory/models.yml`. Invariant test fails when gh-aw
`model:` differs. `factory-assign.yml` reads it from `main`. Verify API IDs
against agent-tasks API.

```yaml
tiers:
  high: {gh_aw: "opus?effort=high", api: claude-opus-5.5}
  mid: {gh_aw: sonnet, api: claude-sonnet-5.5}
roles:
  planner: {tier: high, floor: high}
  threat-detection: {tier: high, floor: high}
  implementer: {tier: mid, floor: mid}
  implementer-sensitive: {tier: high, floor: high}
  retro: {tier: mid, floor: mid}
```

Escalation: mid to high after 2 red-CI rounds or Blocker review, by
re-assigning at high with `base_branch` = stuck PR branch; canary first.
Retro reports AIC, red rounds, Blockers and reverts per tier. May move roles
between tiers when quality holds over 5 changes. Lowering floor is a brief.

## Proposed metrics schema

Deterministic `scripts/factory/metrics.py`, GitHub API only, no model. Runs
daily: planner AIC artifacts last one day. Appends numeric record to one
hidden-JSON comment per ISO week on controls issue. Paginates by day; gaps
are `null`, never zero.

| Field | Definition |
|---|---|
| `cycle_h` | Issue created to linked PR merged; 7-day and 28-day cohorts. |
| `phase_h` | Plan comment; Copilot `assigned`; PR opened; required checks green on merge candidate; merged; successful `build` job on merge SHA or descendant. |
| `red_rounds` | PR head SHAs with failed `ci-core` or `ci-ios`. |
| `actions_min` | Job durations on PR SHAs plus planner, split Linux/macOS. Proxy, not billing. |
| `macos_queue_wait_min` | Median `started_at` minus `created_at` for completed macOS jobs in the window; missing timestamps are unknown. |
| `aic` | `gh aw logs --json` per run; estimate. Cloud agent AIC has no per-repo API; owner checks billing monthly. |
| `per_tier` | Runs, AIC, red rounds, Blocker reviews, reverts per tier. |
| `flaky` | Same SHA, test ID and toolchain: fail then pass. |
| `brief_latency_h` | `needs:decision` label to valid `/decide` or `/approve`. |
| `reverts`, `escaped_bugs` | `Revert "` commits on `main`; bug issues citing a PR merged within 14 days. |
| `interventions` | Owner commits on agent branches, owner merges, reruns, `factory:halt`. |
| `startup_failures`, `red_main` | Conclusions on `main`; missing push CI counts unknown. |
| `friction` | Counts per `friction:*` label. No titles or bodies. |
| `quota` | Retro proposals in last 7 days; open `factory:improvement` issues. |
| `rechecks_per_merge` | Mean extra attempts beyond the first run of each required CI workflow, across PR heads and reruns before merge. |
| `green_to_merge_p95_min` | Nearest-rank p95 minutes from first simultaneous required-check success on the final PR head to merge. |

For [retro #36](https://github.com/changelog-app/changelog/issues/36), call
`scripts.factory.queue_metrics.collect(repo, since, until)` for the whole
UTC reporting window, or run `python3 -m scripts.factory.queue_metrics`
with `GH_REPO` and a read-only GitHub token. The CLI defaults to the last
seven complete UTC days. Output includes cohort and sample counts. Missing
samples are not zero; do not average daily percentiles.

## Weekly retro checklist

- [ ] Flag doc drift: check agent docs for caveman full. Compare claims,
      including README status, with merged code and workflows.
- [ ] Review README **Built / In progress / Next** against merged state and
      open issues. Link in-progress issues. Batch status updates in one
      weekly PR when needed. Use `humanizer`.

Outside the weekly status batch, touch `README.md` only when a PR changes
setup or usage instructions it contains.

## Original retro agent proposal

Proposed `.github/workflows/factory-retro.md`, not merged. Use gh-aw
primitives only; agentics imports open PRs with wider tools. Example
compiled with v1.4.8. Its lock would need CI's planner-lock `actionlint`
flags and compile-and-diff check.

```yaml
on:
  schedule: weekly on monday
  workflow_dispatch:
if: github.ref == 'refs/heads/main'
environment: factory
permissions: {contents: read, issues: read, pull-requests: read, actions: read}
engine: copilot
model: sonnet
model-routing: false
network: {}
tools: {github: false, bash: false, cli-proxy: false}
max-ai-credits: 30
max-daily-ai-credits: 60
timeout-minutes: 10
steps:
  - name: Compute metrics and quota
    env: {GH_TOKEN: "${{ github.token }}"}
    run: python3 -m scripts.factory.metrics --days 28 --out /tmp/gh-aw/agent/metrics.json
safe-outputs:
  report-issues: false
  report-missing-tool: false
  threat-detection: {model: "opus?effort=high", max-ai-credits: 30}
  create-issue:
    title-prefix: "[retro] "
    labels: [factory:improvement]
    max: 3
    max-issue-artifacts: 0
  add-comment: {target: "${{ vars.FACTORY_CONTROLS_ISSUE }}", max: 1}
```

Quota spent: metrics step writes `noop`. No model runs. Prompt: read
numbers only; rank top 1–3 bottlenecks by hours or AIC per merged change;
state metric, baseline, target, window and class (`speed-only` or
`rigor-change`); flag regressions.

Promotion: retro issue links prefilled `idea.yml`. Owner reviews and submits.
Planner and assignment keep author, actor and input-hash checks. Bot authors
stay off allowlist.

Example owner comment, synthetic numbers:

> Nothing needs your decision this week. In the last 7 days 4 changes
> merged, with a median of 3 h 10 min from idea to merge, down from 3 h 40
> min. CI went red twice and nothing was reverted. The iPhone simulator start
> is still the slowest step at about 4 minutes, so I proposed one fix.

## Safety rails

- Briefs, never automatic: removing, weakening, skipping or path-filtering
  check, test, lint rule, scanner, review or gate; failure-hiding retries;
  privacy, security, threat-model or ADR changes; raising budgets, caps,
  timeouts or quotas; widening permissions, network, allowlists or tokens;
  lowering model floor.
- Control plane whatever label: retro, metrics, `models.yml`, locks,
  authorization paths.
- Before/after: baseline recorded at proposal and merge. Verdict needs 5
  comparable changes; else "insufficient data".
- Regression: target worse by 10% or more, or any rigor metric worse. Retro
  proposes one revert of recorded merge SHA. Revert that removes a check is
  a brief.
- Quotas enforced before model: 3 proposals per 7 days, stop at 3 open.
  Missing quota data stops run.
- Isolation: no GitHub tool, shell, network or write token; numeric input;
  threat detection on.

## Original rollout

First:

1. Watch the first #9 auto-merge arming on a synthetic PR.
2. Items 1–5, one PR each; item 3 needs 5 runs.
3. CodeQL shadow run, then owner switch.
4. `models.yml`, invariant test, assignment pins.
5. Daily metrics job with synthetic-fixture tests; weekly numeric post.

Post-MVP, after iteration 2 ships the trusted diff gate and cross-family
review:

6. Retro agent.
7. Escalation canary; Agent Merge after measuring AIC per fix.
8. Automatic revert or promotion, only through a trusted controller with a
   single-use owner grant (`scripts/factory/grant.py`).
9. Caches, path-skip or flaky quarantine once data crosses thresholds above;
   quarantine needs an owner and expiry.

## Critique log

Reviewer: gpt-6.2-sol, adversarial. 22 findings (5 Blocker, 15 Major, 2
Minor), all accepted:

- Xcode 27 cannot trace Swift for CodeQL: `macos-26`, shadow run first.
- Event-policy option ignored merge safety: superseded by #9's trusted
  `workflow_run` triggers.
- `push` only on `main` dropped branch scans: split `ci-ios` instead.
- PR-number concurrency could cancel newest candidate: dropped.
- Numbers fixed: 72.5 macOS min, 62 s setup job, PR #2 58 min.
- Boot did not wait; 27.1 runtime lacks iPhone 17: pinned tuple,
  `bootstatus -b`, zero-test failure.
- Check script lacked scanners, lock and SourceKit path: added.
- Retro lock lint, issue reporting, attachments, expiry: fixed.
- Label promotion bound no plan; retro could reach own rails: owner-filed
  ideas, control-plane rule, automation after iteration 2.
- Free text reached model: numeric input only.
- Caps were per run; detector budget separate: pre-model quotas, detector cap,
  owner AIC budget.
- Run history not durable: daily snapshot. Metric, path-skip and revert
  definitions tightened; owner example uses 7-day numbers.
