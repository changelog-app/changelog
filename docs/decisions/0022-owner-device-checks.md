# Owner device checks

Status: Superseded by [ADR 0023](0023-delivery-check.md) ([owner 2026-12-27, from chat](https://github.com/changelog-app/changelog/pull/786#issuecomment-8133288048)).
Why: owner does no phone checks. What tests prove counts as working; a problem he notices becomes a follow-up idea.
Ideas it listed (#285, #288, #652) closed before that; no card is open.

## Context
Owner approved 2026-12-23 (zero-interventions plan, coordinator relay): some
criteria CI can't observe (two phones, real push, Lock Screen, Dynamic
Island). #288's trial ran by hand three times; results lived in coordinator
notes, never in the factory.

## Decision
- Checks live on trusted main: `.github/factory/device-checks.json` (issue,
  steps, expected, screenshots, `after` commit, `complete`). PR nominates by
  adding an entry; normal review.
- Card on the source issue only after a verified upload (job green + upload
  record) containing `after`. Label `needs:test`, no mention, one reminder
  after 24 h. One card per issue; never beside a decision card or a halt.
- Result = owner's fresh unedited first line `PASS N` / `FAIL N: notes` for the
  card's build. No emoji, proxy or silence pass.
- Pass: receipt, label off, close source as completed if `complete`.
  Fail: receipt, label off, one App fix idea (safe notes + reply link); fresh
  card once a newer upload contains the closed fix.
- `covers` lists ideas whose owner trial rides on the same run (#285 reopened for
  #288's run): one linked result each, closed on pass; never a second card.
- Never ask the owner for a step that deletes data on a phone: that check runs
  on simulators. List its issue under `simulators`: no card, label or reminder;
  no follow-up idea, and a merge never closes it (#652, coordinator 2026-12-26).
- Pilot: #288 (sync both ways, offline entry after reconnect, Lock Screen timers).

## Consequences
Owner tests from one filter; results drive the factory. A test result never
authorizes a privacy or release decision. Project view "Needs my test" is a
`project_sync` follow-up.
