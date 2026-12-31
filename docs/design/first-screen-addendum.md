# Pebble addendum: space after Last diaper

**Approved design: the last six hours, round 2, variant 1.**
[Owner approval on #915](https://github.com/changelog-app/changelog/issues/915#issuecomment-8240701679).
After [first run](first-run-addendum.md), keep [Today](main-screen-addendum.md) and [Bands](flat-addendum.md).
Practice entries never count.

## A. What belongs here?

Give the [day line](widgets-addendum.md) both lanes and the full width.
No lane titles, “Last 6 hr”, card, targets or ratings. The estimate stays in its own row.

| Board | Light | Dark |
|---|---|---|
| Today and history | <img src="mockups/first-screen/today-light.png" width="300" alt="Six-hour line at rest, nursing, with five buttons and scrolled, light"> | <img src="mockups/first-screen/today-dark.png" width="300" alt="Six-hour line at rest, nursing, with five buttons and scrolled, dark"> |
| Line details and small phones | <img src="mockups/first-screen/cases-light.png" width="300" alt="Empty, single, clustered and overnight entries, plus small phones, light"> | <img src="mockups/first-screen/cases-dark.png" width="300" alt="Empty, single, clustered and overnight entries, plus small phones, dark"> |

[Main captures](https://github.com/changelog-app/changelog/actions/runs/52733153851), synthetic logs.
Read across, then down: 402 × 874 pt at rest, nursing, five buttons, then history after another wet diaper.
Second board: empty, one entry, clusters, then 12:15 AM. Captions explain the samples, not app copy.
Bottom: 375 × 667 pt QA frame at rest and nursing, then the unchanged history header as a reference.

- Plot six elapsed hours through now, including a save at now. Never reset at midnight or at the Tonight boundary.
  Use hourly ticks, local times at the start and every two hours, then the bold “now” and endpoint dot.
  Keep the bare axis for an empty window. Plot even one mark at its actual time. Never invent earlier entries.
- Above: bottle, pump and nursing starts. Keep the app’s left and right half circles, solid circle for both,
  outline for unknown. Below: use `glyph-wet`, `glyph-dirty` and `glyph-mixed` from the app.
  History currently uses one diaper outline. Leave that unchanged. Omit notes and growth.
- Follow `DayLineModel.marks` rather than the older widget grouping prose. Compare consecutive positions in
  each lane, not distance to the mean. Below 0.9 chip diameters, join them. Draw the count at their mean,
  heavy at 0.56 diameter, with a second edge offset 0.18 diameter. Never group a running mark.
- Draw running nursing on top in `stopFill` with `stopLabel` glyph. Connect its start to now with `runBar`
  at 0.3 feed diameter. Clip the bar at the left edge for a session already underway.

## B. What fits?

Measure the existing spacer, never the phone model. [Pebble §§6, 8, 10–11](pebble-spec.md).
Lay out summary, diaper, estimate when present, controls, first-day edge and tab clearance first.
Center the plot in the remainder. It scrolls away with the spacer. Never expand the first screen,
wrap existing controls or introduce scrolling. Keep the estimate hidden during nursing.

- Try full at 120 pt, small at 72 pt, otherwise nothing. Require actual fit at current text size and locale.
  Keep 16 pt side margins plus half a feed chip and 2 pt for the endpoints. Never shrink text to fit.
  Full: 36/32 pt chips, 5 pt lift, 13 pt labels. With 180 pt spare use 44/40 pt and 7 pt lift.
  Small: 22/20 pt, 3 pt lift, 11 pt labels. Use scaled captions. Keep both lanes and times in both forms.
- Skip for accessibility sizes, a message or an expanded timer. Five buttons can fit small; skip if tighter.
  Keep the existing accessibility layout and reading order when absent.
- When the plot fits, the first section starts with date or Tonight, counts, then grouped entries.
  Keep it that way as the plot scrolls offscreen. No second line or disclosure.
  When omitted, keep the existing interactive day line, including its accessibility split.
  Leave older sections unchanged. Preserve latest-entry actions and the running session edit route.

## C. When does it change?

Fade inside fixed bounds. [Pebble §§12, 14–16](pebble-spec.md).
Drop a form as soon as it cannot fit. Require 8 pt spare to promote again after a drop.
Fade in over 0.2 s after layout settles. No movement. Reduce Motion: swap without animation.
Keep the first history header stable during a drag. Never move focus on refresh.

Use local records only. Refresh on log edits, time-zone changes, foreground and quarter hours.
Move the window on refresh, not the layout. Never change form based on the number of entries.
No per-second timer work, permissions, location, network or new storage.

VoiceOver: one localized sentence after Last diaper, before the estimate or actions. No separate marks,
automatic announcements or focus stop when absent. Verify both forms, Stop and the omitted state by swiping.

“In the last six hours, three feeds, one pump and three diapers were logged.”
Count entries, not stacks. Omit absent kinds. Empty: “No feeds, pumps or diapers logged in the last six hours.”

## Rejected

- Round 1, dots and diamonds: [the owner chose app icons](https://github.com/changelog-app/changelog/issues/915#issuecomment-8239947365) to distinguish entry kinds and free the label column.
- Round 1, finished-entry totals: sums hide the spacing between feeds and changes.
- Round 1, lighthouse: the scene gives no timing information.
