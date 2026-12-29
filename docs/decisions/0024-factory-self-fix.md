# Factory self-fix pilot

Status: Retired 2026-12-29. Accepted 2026-12-23.

## Retired
Owner, 2026-12-29, from chat: the Mac builder makes all app changes, and the factory files its own tickets only when
`main` breaks. He knows the price: someone has to notice recurring failures.

- Why: factory cleanup. Never filed an idea: label `factory:self-fix` was never created (filing creates it), no issue of the
  factory App carries its marker. So no idea to reopen, and nothing for admission's `self_fix_scope` to protect.
- Gone: `selffix.py` (search, filing, reopening, pause until 2027-01-10, scope check), `canary.self_fix`, the hold and its note
  in admission, the re-read of a cited run in planning, decisions, design and assignment, `actions: read` in planner job
  `deduplicate` and controller job `assign`.
- Stays: red-main ideas, first-attempt test failures (`flakes`, #84, daily), `retro`'s traceback in the job log. A controller
  job that keeps crashing shows as a red run only.
- Way back: revert the removal PR.

Below: as it was until then.

## Context
Owner approved 2026-12-23 (zero-interventions plan, coordinator relay): the
factory files bounded fixes for its own repeated failures. #602, #598 and #585
all went red at `CaregiverScreens.swift:192`, a harness race none of them
touched; diagnosis gave up and a person fixed it (#630). Controller crashes were
also found and fixed by hand.

## Decision
- Paused 2026-12-27 to 2027-01-10 00:00 UTC ([owner 2026-12-27, from chat](https://github.com/changelog-app/changelog/pull/789#issuecomment-8134149702):
  no factory development for two weeks, only what blocks an idea gets fixed):
  `selffix.PAUSE` stops the whole sweep, so nothing is filed or reopened. Ends by itself. Admission's
  `self_fix_scope` check stays on.
- `selffix.sweep` runs each sweep wake. It files one App idea
  (`factory:self-fix`) per failure signature:
  - `script`: a code-bug traceback (`KeyError`, `TypeError` and similar; not
    transport errors, `ValueError` or `RuntimeError` refusals) in a read-only
    report script, on 3+ failed `main` controller runs within 6 h.
  - `test`: one UI test assertion (xcfail `path:line`) red at the current heads of
    2+ pull requests that never changed its file, with diagnosis exhausted on
    one of them. Skipped while a red-main idea is open.
- The idea names the run, head, affected jobs or PRs, an acceptance test, and its
  files: the script plus `tests/test_<script>.py`, or the test's UI test
  directory. `canary.self_fix` verifies the exact shape. Planning and assignment
  re-read the cited run, which must still be a failure at that head.
- Only one self-fix idea is open at a time, with no unblocker priority and no
  extra seat. Normal plan, critic, required checks and merge queue apply.
- Admission holds `self_fix_scope` (one PR note per head) when a PR linked to the
  idea changes, renames or deletes a file outside that list.
- Recheck: when the signature recurs after the idea closed completed (same
  threshold), the factory reopens the idea, parks it and posts one note. The
  signature is never refiled; any closed idea blocks a new one. A self-fix
  merged as `Part of` gets no follow-up idea (ADR 0023); it stays open.
- Off-limits: `.github/`, credentials, permissions, triggers, environments,
  rulesets, privacy controls, test thresholds, and the admission, review,
  planning, assignment, repair and canary scripts. This pilot is off-limits too.
  A halt stops filing.

## Consequences
Shared harness failures and report-script crashes reach a fix without a person.
`retro` prints its traceback without the message, so its code bugs qualify
(2026-12-24; before, it swallowed them). Scripts that swallow exceptions leave no
traceback and never qualify. Widening the script list or adding signatures
needs an amendment here.
