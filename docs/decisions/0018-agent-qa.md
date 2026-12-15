# Agent QA

Status: Accepted (owner request 2026-12-15, coordinator relay)

## Context
Owner wants QA of all shipped functionality on GitHub, no laptop step.
Deterministic `QATour` proves scripted flows; nobody explores like a tired
parent. gh-aw agents need Linux + Docker (AWF); iOS simulators need macOS.

## Decision
- Eyes and hands: workflow `agent-qa.yml`, job `qa`. `main` only,
  `workflow_dispatch` only, `macos-26`, env `factory`, `contents: read`.
  One Copilot CLI session (`--model` = `qa_agent` in
  `.github/factory/models.yml`) drives a fresh simulator through pinned
  `ios-simulator-mcp` + idb. Tools: simulator + file write; shell denied, so
  the agent never reads `COPILOT_GITHUB_TOKEN` from its environment. Agent
  changes dark mode, text size, night palette and feed interval through the
  Settings app, like a parent.
- Output: artifact `agent-qa` (14 days): `report.json` (verdict per flow:
  works, needs improvement, needs redesign, broken, not covered),
  `report.md`, PNGs. `check` validates the schema; never blocks merges.
- Invariants pin the shape: only this job may hold a secret on a macOS
  runner besides `testflight`; only `COPILOT_GITHUB_TOKEN`; only checkout +
  upload-artifact.

## Consequences
- Copilot Requests token on a macOS runner next to an agent with simulator
  tools. Blast radius: Copilot request spend. App input is our own synthetic
  app.
- One macOS job per run; free-org macOS capacity is shared with `ci-ios`.
- Simulator UI automation can be flaky; a failed run is evidence, not a gate.
