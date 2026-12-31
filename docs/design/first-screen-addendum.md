# Pebble addendum: space after Last diaper

**Approved design: pending owner pick.** Round 1 for [#915](https://github.com/changelog-app/changelog/issues/915).
After [first run](first-run-addendum.md), keep [Today](main-screen-addendum.md) and [Bands](flat-addendum.md).
Practice entries never count.

## A. What belongs here?

**Recommend 2.** At 3 AM, bottle volume answers a question the last feed and the history counts cannot.
Keep the full interactive day line below. No targets, comparisons with yesterday or ratings.

| Direction | Light | Dark |
|---|---|---|
| 1. Last six hours | [Line](mockups/first-screen/r1/line-light.png) | [Line](mockups/first-screen/r1/line-dark.png) |
| 2. Finished entries | [Totals](mockups/first-screen/r1/totals-light.png) | [Totals](mockups/first-screen/r1/totals-dark.png) |
| 3. Lighthouse | [Day and lamp](mockups/first-screen/r1/harbor-light.png) | [Day and lamp](mockups/first-screen/r1/harbor-dark.png) |
| All three: no room | [Omit](mockups/first-screen/r1/limits-light.png) | [Omit](mockups/first-screen/r1/limits-dark.png) |

[Main captures](https://github.com/changelog-app/changelog/actions/runs/52733153851), synthetic logs.
Read across, then down: 402 × 874 pt at rest, nursing, five buttons, then history after another wet diaper.
For 3, the last panel previews the lamp on the same afternoon capture; only the artwork changes.
Shared board: 375 × 667 pt QA frame at rest and nursing, then save message and AX5 on the larger phone.

1. **Line.** Plot feed starts (including running) over diaper changes. Circles above, diamonds below.
   Label both lanes. Full: start, midpoint, end. Small: “Last 6 hr” and hourly ticks.
   Group overlapping marks with counts. No predictions. Cross midnight without resetting.
   While shown, start the first history section with date, counts, then entries. Keep the heading’s
   latest-entry action and offer “Show full day” there for the interactive plot, including pump marks and editing.
   When omitted, keep the original line inline. Leave older days alone.
2. **Totals.** Use the current Today or Tonight window from history, not a rolling 24 hours.
   At 8 PM switch to “Tonight · Since 8 PM”; keep through midnight. At 6 AM use Today from midnight.
   Sum finished entries by start time: bottles in the chosen unit, nursing minutes, wet diapers
   (Trends’ Wet category, not Mixed). Exclude pumps. During nursing label the period and “Finished entries”.
   The sample has 75 + 120 mL, 54 minutes plus 31 only after Stop, and four wet diapers.
   Small: first two available measures. History still counts all feeds, pumps and diapers.
3. **Lighthouse.** Reuse the [Welcome silhouette](icon/svg/daymark-dark-transparent.svg) on the page.
   Shorten the tower and horizon together for small. Light the lamp from 10 PM to 6 AM local time,
   independent of appearance. No sweep, pulse, onboarding outlines or link. Works before the first entry.

## B. What fits?

**Recommend measuring the existing spacer, never the phone model.** [Pebble §§6, 8, 10–11](pebble-spec.md).
Lay out summary, diaper, estimate when present, controls, first-day edge and tab clearance first.
Center a noninteractive overlay in the remainder. It scrolls away with the spacer. Never change list height,
wrap existing controls, consume touches or introduce scrolling. Keep the estimate hidden during nursing.

- Try full at 120 pt, small at 72 pt, otherwise nothing. Require actual fit at current text size and locale,
  with 24 pt side insets and at least 8 pt clear above and below. Never scale text down.
- Skip for accessibility sizes, a message or an expanded timer. Five buttons can fit small; skip if tighter.
  Keep the existing accessibility layout and reading order when absent.
- For 1 and 2 omit missing kinds, center one remaining lane or measure, and never invent zeros.
  Hide if empty or only restating the latest record. First day uses only recorded facts. No prior day required.

## C. When does it change?

**Recommend a quiet fade inside fixed bounds.** [Pebble §§12, 14–16](pebble-spec.md).
Drop a form as soon as it cannot fit. Require 8 pt spare to promote again after a drop.
Fade in over 0.2 s after layout settles. No movement. Reduce Motion: swap without animation.
Keep the first history header stable during a drag. Never move focus on refresh.

Use local records only. Refresh on log edits, unit or time-zone changes, foreground and period boundaries.
Anchor the six-hour view to its displayed end time; refresh on the quarter hour or a log change.
No per-second timer work, permissions, location, network or new storage.

VoiceOver: one localized sentence after Last diaper, before the estimate or actions. No separate marks,
automatic announcements or focus stop when absent. Verify both forms, Stop and the omitted state by swiping.

1. “In the last six hours, three feeds started and three diapers were logged.”
2. “Today, 195 milliliters by bottle, 85 minutes nursing and four wet diapers.”
3. “The lighthouse lamp is on.”
