# Mac builder pilot

Status: Accepted, pilot

## Context
Copilot cloud agent builds on Linux, can't compile or run app. App changes: 2.3 failed
iPhone rounds each, median 8.4 h opened to merged. Changes from sessions on a Mac: almost none failed.
Owner approved 2026-12-26 (#771, from chat): pilot where a planned idea is built, tested and
made mergeable by one agent on a free Mac. Planning, review and release stay.

## Decision
- `mac-builder.yml`: `workflow_dispatch`, `main`, owner's account only. No label, state or
  assignment; controller, planner, review unchanged.
- `key-check` (Linux): `copilot_key_check.py` fails unless the key can only make Copilot requests.
- `build` (`xcode-27`, 180 min, 3,000 credits): Copilot CLI on the base commit, no history, no
  remote, github.com blocked. Reads issue, bot plan, owner comments; nobody else's.
  Only `builder` builds and tests: one command at a time, simulator off during builds.
  `builder done` needs a green iPhone round, app pictures and lint on the same code.
- Lost Mac: 20-minute slices, each followed by an upload (patch, notes, logs, pictures).
  `resume: <run ID>` continues from the last one. Memory line every minute.
- `push` (Linux): only main's code runs, patch is data. Privacy scan, gitleaks, then branch
  `mac-builder/<issue>-<run>`. No PR. Workflow and factory files refused.
- Invariants pin jobs, secrets, permissions, owner check.
- First use: replays of #722 and #691 from their old base. Never merged.

## Consequences
Key sits on a Mac next to an agent with a shell ([threat model](../THREAT-MODEL.md)). Worst
case Copilot spend. Pilot ends with a report; keep, change or delete this workflow then.
