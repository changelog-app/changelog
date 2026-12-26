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
  Edited UI test helper → every area whose tests use it.
- Deleted: dark AX5, contrast and repeated AX5 tours, the AX1-AX4 switch-side labels, repeated
  sharing status and estimate states, stale 3 AM palette settings, the installed Care times walk (add, remove, units, deep links), three
  narrow tests. Main only: text size change over open sheets, note edit, inactive bottle sheet.
- Prefer a unit test. New UI test or `QATour/` step → PR names the serious failure
  only it catches. New screen joins the test that opens its area.

## Consequences
Found late or by hand: an installed widget that doesn't refresh or keeps another
journal's data (saved files are unit-tested on the Practice switch), AX5 layout outside
the kept pictures, Increase Contrast, sheets that close on a text size change.
Check those on a phone when a change touches them.
