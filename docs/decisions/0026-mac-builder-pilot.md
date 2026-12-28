# Mac builder pilot

Status: Accepted, pilot

## Context
Copilot cloud agent builds on Linux, can't compile or run app. App changes: 2.3 failed
iPhone rounds each, median 8.4 h opened to merged. Changes from sessions on a Mac: almost none failed.
Owner approved 2026-12-26 (from chat): pilot where a planned idea is built, tested and
made mergeable by one agent on a free Mac. Planning, review and release stay.

## Decision
- `mac-builder.yml`: `workflow_dispatch`, `main`, owner's account only. No label, state or
  assignment.
- No overlap ([owner 2026-12-27, from chat](https://github.com/changelog-app/changelog/pull/790#issuecomment-8135160214); rule in [ADR 0013](0013-factory-watchdog.md)): before building it runs
  assignment's own check and stops, naming the PR or idea that changes the same app files. While it runs, its open idea
  counts as current work for assignment, with or without app files; a queued run doesn't, it checks when it starts. After the
  run its PR counts, once open. The idea's own open PR stops it too, parked or idle as well: merge or close that first.
  Two starts within the same minute can still miss each other. Closed idea = replay, never merged: no check, doesn't count.
  Decided by factory ([#790](https://github.com/changelog-app/changelog/pull/790#issuecomment-8135160621)): job gains
  `issues: read`, `pull-requests: read` for that; still no write.
- Review ([owner 2026-12-27, from chat](https://github.com/changelog-app/changelog/pull/785#issuecomment-8132258441)): PR from `mac-builder/*` in this repository, never a fork → must-fix only for a real
  defect, a missing part of the idea, a data or privacy risk, a security problem; a changed
  screen needs its light and dark picture. Rest = nit
  ([ADR 0015](0015-adversarial-review.md)). Still one independent review per PR, same tests, same merge rules.
  Branch name decides: a hand-pushed commit on such a branch gets the same list. Pushing there needs write access.
- Key: existing `COPILOT_GITHUB_TOKEN`. Owner checked its page on GitHub: only permission is
  Copilot Requests (read), no repositories. It can't change this repository: such a key must
  [belong to a personal account](https://docs.github.com/en/copilot/how-tos/copilot-cli/set-up-copilot-cli/authenticate-copilot-cli),
  a fine-grained key [reaches one owner's repositories only](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens),
  and an organization owns this one.
- `build` (`xcode-27`, 180 min, 3,000 credits): Copilot CLI on the base commit, no history, no
  remote, github.com blocked. Reads issue, bot plan, owner comments; nobody else's.
  Only `builder` builds and tests: one command at a time, simulator off during builds.
  Simulator starts only through the normal iPhone job's `ci-ios.sh`.
  `builder done` needs a green iPhone round and lint on the same code. Stops mistakes, not a
  hostile agent: it could write the marks itself. So results get the normal round again, no merge.
  That round here: unit tests plus the idea's own areas only (plan's, else changed files'), 2026-12-27.
  #691's 20 areas took 80 min, never finished. PR round covers the rest; a break elsewhere shows one round later.
- Before any credits: unit tests and one short UI test. Another Mac went silent there at load 500
  (run 52067742840).
- Lost Mac: one small artifact a minute with load, memory, busiest processes, and patch and
  notes saved every 10 minutes: a lost Mac loses its log, commit statuses would need a write token.
  Logs and pictures follow after each 30-minute slice. `resume: <run ID>` continues from the
  newest save, same issue and base commit only.
- Everything sent is public before the privacy scan. Mac holds public code, public issue text and
  synthetic data only; saved files are searched for the key first.
- `push` (Linux): only main's code runs, patch is data. Privacy scan, gitleaks, then branch
  `mac-builder/<issue>-<run>`. No PR. Workflow and factory files refused.
- Invariants pin jobs, secrets, permissions, owner check.
- First use: replays of #722 and #691 from their old base. Never merged.

## Consequences
No key created or widened. Worst case Copilot spend ([threat model](../THREAT-MODEL.md)). Pilot
ends with a report; keep, change or delete this workflow then.
