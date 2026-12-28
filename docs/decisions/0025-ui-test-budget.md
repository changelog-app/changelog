# UI test budget

Status: Accepted (owner approved the cut list in chat, 2026-12-25)

## Context
PR iPhone rounds grew from ~30 min (12-16) to ~2 h on two Macs (12-25); GitHub gives
the repo five. 46 of 47 app PRs since #530 ran every area: one unclaimed file selected all.
12-20 to 12-25: 54 of 144 red iOS jobs were UI tests, most of them simulator or test
faults (`testSyntheticWidgets` 20). Real bugs surfaced on PRs that changed that
feature (#509, #531, #549, #557, #585, #631). Main's full suite: 14 runs, none.

## Decision
- One Mac, ≤30 min with setup, unless the touched areas need more; then two. Widget
  boards and editor share a Mac: the boards warm its simulator.
- PR rounds run touched areas only, light and dark, plus one test every round:
  both timers keep working after a failed save, and its retry saves. Unclaimed UI file → Today pictures, never none.
- A PR runs only its own areas (owner 2026-12-25, changed files only): a screen's file runs the area it belongs to, not
  every area that pictures it; a UI test edit runs that test; a helper several areas call gets one
  try, in the shortest. Main's full suite runs the rest, up to 12 h later (18 h while PRs wait for Macs).
- Same rule for the two unit test suites that draw every widget state (5 min, #768): only when what they draw
  changed (`ci_paths.LAYOUT`). Of the last 26 app PRs, 12 would skip them.
- Deleted: dark AX5, contrast and repeated AX5 tours, the AX1-AX4 switch-side labels, repeated
  sharing status and estimate states, stale 3 AM palette settings, the installed Care times walk (add, remove, units, deep links), three
  narrow tests, 7 of 12 Care times text-fit probes, the idle state of the Large totals check. Main only: text size change over open sheets, note edit, inactive bottle sheet.
- Prefer a unit test. New UI test or `QATour/` step → PR names the serious failure
  only it catches. New screen joins the test that opens its area.

## Numbers for "own areas only"
68 PRs replayed (12-18 to 12-26), minutes estimated from CI times after #753:

| Rule | Median | Average | Over 30 min | One Mac |
|---|---|---|---|---|
| Every area that pictures a changed screen or uses a changed helper | 26 | 29 | 21 | 32 |
| Own areas only | 26 | 26 | 10 | 42 |

Of 38 UI tests that failed on a PR since 12-20, 13 instead of 7 would first fail on main; probably one
real (#684). The six PRs with known real bugs still fail on the PR. Always one Mac: 23 of 38, one of
those six among them (#631) → rejected. A cap that fills the 30 min with other areas: same 13, more code → rejected.

## Consequences
Found late or by hand: an installed widget that doesn't refresh or keeps another
journal's data (saved files are unit-tested on the Practice switch), AX5 layout outside
the kept pictures, Increase Contrast, sheets that close on a text size change.
No phone check for them ([owner 2026-12-27, from chat](https://github.com/changelog-app/changelog/pull/786#issuecomment-8133288048)).
