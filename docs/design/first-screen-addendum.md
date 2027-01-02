# Pebble addendum: space after Last diaper

**Approved design: the last six hours, round 2, variant 1.**
[Owner approval on #915](https://github.com/changelog-app/changelog/issues/915#issuecomment-8240701679).
After [first run](first-run-addendum.md), keep [Today](main-screen-addendum.md) and [Bands](flat-addendum.md).
Practice entries never count.

**Owner fixes after approval, 2026-12-30. They win over the boards:** marks at full hours, one size at rest and
while nursing, at least 12 pt of air above and below. The boards still show marks counted from the left,
a bigger line while nursing and a line with five buttons at rest.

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
  Mark every full local hour, the window's first instant included. Label odd clock hours: 9 AM, 11 AM, 1 PM at 3 PM;
  7, 9, 11 PM at 12:15 AM. Leave out a label that would touch “now” or pass the left margin, never shift it.
  End with the bold “now” and endpoint dot.
  Keep the bare axis for an empty window. An empty log has [no line](main-screen-addendum.md#d-empty-offline-and-feedback). Plot even one mark at its actual time. Never invent earlier entries.
- Above: bottle, pump and nursing starts. Keep the app’s left and right half circles, solid circle for both,
  outline for unknown. Below: use `glyph-wet`, `glyph-dirty` and `glyph-mixed` from the app.
  History currently uses one diaper outline. Leave that unchanged. Omit notes and growth.
- Follow `DayLineModel.marks` rather than the older widget grouping prose. Compare consecutive positions in
  each lane, not distance to the mean. Below 0.9 chip diameters, join them. Draw the count at their mean,
  heavy at 0.56 diameter, with a second edge offset 0.18 diameter. Never group a running mark.
- Draw running nursing on top in `stopFill` with `stopLabel` glyph. Connect its start to now with `runBar`
  at 0.3 feed diameter. A session from before the window has no icon; its bar starts at the left edge.

## B. What fits?

Screen height without messages, rows of log buttons and text size pick the size (`RecentLineForm`).
Offline counts against the height. Nursing is no input: Start and Stop change nothing. The measured free space only decides shown or not, never swaps the size. Messages float and take none of it. [Pebble §§6, 8, 10–11](pebble-spec.md).
Lay out summary, diaper, estimate when present, controls, first-day edge and tab clearance first.
Center the plot in the remainder. It scrolls away with the spacer. Never expand the first screen,
wrap existing controls or introduce scrolling. Keep the estimate hidden during nursing. A [next pump](pump-reminder-addendum.md#a-what-does-the-row-show) stays (not built yet) and counts as that row.

- Up to two button rows: full, or small on shorter screens and at larger text. Three rows: small.
  Full: 36/32 pt chips, 5 pt lift, 13 pt labels, 98 pt high. Small: 22/20 pt, 3 pt lift, 11 pt labels, 64 pt high.
  Use scaled captions, at most 20 pt. Keep 16 pt side margins plus 20 pt for the endpoints in both.
- Keep at least 12 pt between the icons and the diaper band, and between the labels and the row below:
  122 pt for full, 88 pt for small at default text. Less room: no line.
- Nursing: center the plot higher where needed, so 76 pt above the log buttons stay free for the [saved message](saved-message-addendum.md), with or without one. A next-pump row there already is that room.
- Skip for accessibility sizes, and where a notice takes the room.
  Text size changed to one of them while the plot shows: newest day gets its line back at once.
  Five buttons on a 402 × 874 pt screen: small, at rest and while nursing ([bottom bar §B](bottom-bar-addendum.md#b-what-replaces-the-toolbar-pebble-811)).
  375 × 667 pt: no line.
  Keep the existing accessibility layout and reading order when absent.
- While the plot shows, the newest day starts with date or Tonight, counts, then grouped entries.
  Keep it that way as the plot scrolls offscreen. No second line or disclosure.
  When omitted, keep the existing interactive day line, including its accessibility split.
  Leave older sections unchanged. Preserve latest-entry actions and the running session edit route.

## C. When does it change?

Fade inside fixed bounds. [Pebble §§12, 14–16](pebble-spec.md).
Drop the line as soon as it cannot fit. Require 8 pt spare to show it.
One state (`RecentLineSpace`) decides both lines and changes only at the top of the list.
Fade in over 0.2 s after layout settles. No movement. Reduce Motion: swap without animation.
Keep the first history header stable during a drag. Never move focus on refresh.

Use local records only. Refresh on log edits, foreground and quarter hours.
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
