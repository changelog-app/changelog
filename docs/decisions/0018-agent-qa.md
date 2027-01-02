# Agent QA

Status: Retired 2026-12-29. Accepted 2026-12-15 (owner request, coordinator relay).

## Retired
Owner, 2026-12-29, from chat: remove the AI that taps through the app like a parent; he accepts that problems on
screens the scripted tests don't cover are found later.

- Why: factory cleanup. Paused since 2026-12-20 (drain); last judgment 2026-12-19 (#420, #421, #422), last run
  2026-12-20, cancelled. Five ideas filed in all, none open.
- Gone: runner, judge, generated lock, coverage list and its test (nothing else read it), `factory:qa` intake,
  daily dispatch, roles `qa_agent` and `qa_judge`, both workflow permission rules, artifact `qa-tour-shipped-manifest`
  and the bot-log sentence on app-switcher privacy (its tour steps went with #802). An Actions-bot issue is never planned,
  an old `factory:qa` one neither, reopened or not.
- Stays: `QATour` and its nightly job, full suite (every 12 h while `.github/factory/drain.json` exists), release
  checks, required checks, privacy scan. Drain still pauses the tour. Bot log keeps the last passing tour, daily.
- History: dashboard keeps the seven runs' Mac minutes; label `factory:qa` stays on its five closed issues.
- Way back: revert the removal PR.

Below: as it was until then.

## Context
Owner wants QA of all shipped functionality on GitHub, no laptop step.
Deterministic `QATour` proves scripted flows; nobody explores like a tired
parent. gh-aw agents need Linux + Docker (AWF); iOS simulators need macOS.

## Decision
- Eyes and hands: workflow `agent-qa.yml`, job `qa`. `main` only,
  `workflow_dispatch` only, `xcode-27` + Xcode 27.2 (ADR 0008 owner decision
  2026-12-17: iOS 27 only), env `factory`, `contents: read`,
  `actions: read` (coverage history).
  One Copilot CLI session (`--model` = `qa_agent` in
  `.github/factory/models.yml`) drives a fresh simulator through pinned
  `ios-simulator-mcp` + idb. Tools: simulator + file write; shell denied, so
  the agent never reads `COPILOT_GITHUB_TOKEN` from its environment.
- Amendment 2026-12-16 ([owner decision in #345](https://github.com/changelog-app/changelog/issues/345)):
  Remove `Settings.bundle`. The QA agent sets feed interval in Changelog Settings.
  Dark mode and text size stay in iOS Settings.
- Amendment 2026-12-22 ([owner answer #578](https://github.com/changelog-app/changelog/issues/578#issuecomment-7951241700)):
  retire the Night palette QA area. App appearance switches automatically per [ADR 0016](0016-design-language.md).
- Amendment 2026-12-28 ([recorded choice A on #802](https://github.com/changelog-app/changelog/issues/802#issuecomment-8148527874)):
  app may show its content in the app switcher. App switcher tour steps retired, no replacement; Agent QA doesn't check it either.
- Output: artifact `agent-qa` (14 days): `report.json` (verdict per flow:
  works, needs improvement, needs redesign, broken, not covered),
  `report.md`, PNGs. `check` validates the schema; never blocks merges.
- Paused while `.github/factory/drain.json` exists (owner drain 2026-12-19: drain open ideas first).
- Coverage (coordinator 2026-12-16): `.github/agent-qa/areas.json` lists
  areas; each shipped `docs/PRODUCT.md` item maps to one (test-pinned), plus
  cross-cutting checks. Every flow names its `area`. Step `Order coverage`
  reads `agent-qa-report` artifacts (`report.json` only, 14 days) of verified
  earlier runs and lists areas never or least recently covered first; agent
  works down the list in its 25 min budget, unreached = `not covered` (time
  box). Uncovered areas lead next run: each area within 3 runs while a run
  reaches a third of the list. Judge summary on the #84 bot log carries `Last covered`
  per area (table built by `collect`, display only).
- Invariants pin the shape: only this job may hold a secret on a macOS
  runner besides `testflight` and the hand-started Mac builder pilot
  ([ADR 0026](0026-mac-builder-pilot.md)); only `COPILOT_GITHUB_TOKEN`; only checkout +
  upload-artifact.
- Judge: gh-aw `factory-qa-judge` (Linux, env `factory`, model `qa_judge`,
  threat detection). Each Agent QA run dispatches it once: Actions-token runs
  emit no `workflow_run`. Dispatch passes `aw_context` actor = owner login for
  the gh-aw role check, like build critic (run 49691576703 skipped without). Reads the report as data; files at most 5
  `factory:qa` ideas (structured fields only: flow, persona, verdict, steps,
  expected, actual, QA run, screenshot in artifact) and one #84 bot-log summary
  (#147 until it retired 2026-12-22).
- Coordinator 2026-12-15, following the owner's ask for fully-GitHub QA:
  findings are auto-planned; redesigns are the factory's (owner 2026-12-22;
  were #79 cards). Planner admits an
  Actions-bot `factory:qa` idea only with exact shape, one gh-aw run marker,
  judge run (`factory-qa-judge`, `main`, dispatch) and QA run (`agent-qa`,
  `main`) verified through the API, issue created during the judge run.
  Ideas enter through planner recovery (30 min), normal FIFO queue.
  Owner 2026-12-22: `needs redesign` flows are filed the same way; the planner
  routes them to designer rounds, or asks the owner only for a new product
  direction.
- Trigger: controller sweep wake (cron or dispatch; the heartbeat too, until the owner removed it 2027-01-02) once per UTC
  day dispatches Agent QA when `App/` or `Packages/` changed on `main` since
  the last run; manual dispatch too. Event-driven one-shot of another
  workflow, not polling; controller no-self-dispatch (ADR 0010, 0013) holds.

## Consequences
- Agent QA and the QA tour sign simulator builds ad hoc and verify both App
  Group entitlements. Unsigned builds cannot publish or read widget snapshots.
- A dedicated, non-required CI job publishes deterministic `qa-tour`
  evidence nightly on main tip (owner 2026-12-18 Mac budget) or on dispatch.
  Flow failures stay in the manifest; missing evidence fails validation.
- Copilot Requests token on a macOS runner next to an agent with simulator
  tools. Blast radius: Copilot request spend. App input is our own synthetic
  app.
- One macOS job per run; free-org macOS capacity is shared with `ci-ios`.
- Simulator UI automation can be flaky; a failed run is evidence, not a gate.
- Model-written finding fields reach planner and Copilot. Threat detection
  on judge and planner; plan and build critics unchanged.
