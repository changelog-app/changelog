# Pebble addendum: Trends

**Approved design: pending.** Round 1 draft for [#801](https://github.com/changelog-app/changelog/issues/801). No app change.

[Main run 52263626398](https://github.com/changelog-app/changelog/actions/runs/52263626398) supplies Growth’s chrome, unit switch and running timer. The captured tab still says Growth. Keep the system bar from #798 when building.

Read across, then down: Feeding and Diapers for a week, Pumping and Growth for a month. Same synthetic records in each direction.

| Direction | Light | Dark |
|---|---|---|
| 1. Lanes | [Four charts](mockups/trends/r1/lanes-light.png) | [Four charts](mockups/trends/r1/lanes-dark.png) |
| 2. Focus | [Four charts](mockups/trends/r1/focus-light.png) | [Four charts](mockups/trends/r1/focus-dark.png) |
| 3. Grid | [Four charts](mockups/trends/r1/grid-light.png) | [Four charts](mockups/trends/r1/grid-dark.png) |
| Shared details, scrolled past category controls | [Sparse log, empty day, empty week, AX5](mockups/trends/r1/states-light.png) | [Same states](mockups/trends/r1/states-dark.png) |

## Decisions

Follow [Pebble](pebble-spec.md) and [Flat](flat-addendum.md). Recommend **1. Lanes**. Thursday’s two marks share a date and a selection, each with its own unit.

| Decision | Recommendation | Alternatives |
|---|---|---|
| A. Tab (§§9–10) | Trends, `chart.bar`. Replace Growth in place. Keep the inline title. | Focus: Summary, `chart.bar.fill`. Grid: Charts, `chart.xyaxis.line`. Boards hold the title constant for comparison. |
| B. Category (§§7–8) | Underline one of four visible labels. One tap changes category. | Focus frees width with a checked menu. Grid spends a second row on wider, checked keys. |
| C. Dates (§10) | Previous and next arrows flank the range and Week/Month menu. | Focus puts a segmented period switch next to the category. Grid opens a calendar from the date, with previous and next inside. |
| D. Feeding (§§6, 14) | Bottle volume above, nursing minutes below on the same dates. Each lane has a period total. | Focus leads with bottle total and completed nursing count. Grid labels milk totals and prints minutes under each column. Use a separate minutes plot when monthly numbers crowd. |
| E. Other summaries (§14) | Show diaper counts by kind, pumped volume and latest recorded measurement. Name the period. | Focus centers one total. Grid favors the breakdown and number of days logged. Skip averages: a partial log gives no denominator for unrecorded days. |

## Reading the chart

Proposed exception to §10’s no-charts rule: plot recorded values here only. No percentiles, comparisons with other children, targets, judgments or advice. Calculate on iPhone from the local log. No new server data. Aggregate once per change, reuse daily values when selecting and load rows lazily.

- Open Feeding for the current calendar week. Respect local first weekday, time zone and calendar month boundaries. Assign finished sessions to their start day, even across midnight or a clock change. Keep the running accessory separate. Exclude active timers from totals and rows.
- Keep the period when changing category. Switching week/month anchors on the chosen day, otherwise today for the current period or the first visible date for past periods. Disable forward at the current period. Clear day selection on period or category change.
- Show one position per day. Start columns at zero. Use solid, striped and outlined marks with matching words (§§3, 15). Count mixed once, never as both wet and dirty. Bottle stacks use breast milk, formula and unknown milk type. Pumping uses one solid column. Follow Settings for mL or fl oz throughout, rounding only for display.
- Keep missing amounts in the list. Count them beside the chart, even alongside known amounts. If all amounts are absent, show “No amounts recorded” instead of zero. Never convert nursing to volume. Show minutes and recorded side, or “Side not recorded”.
- Leave days before the first record blank. Name the log start when it falls inside the period. Keep empty days selectable. An empty period replaces the plot and rows with a dated message. Keep navigation and Growth units available.
- Growth: choose Weight, Length or Head circumference. Join recorded points in time order. One reading gets one dot. No invented readings between points. Keep all measurements in the period editable, including those missing the plotted field. Keep Metric/Imperial linked to Settings and Timeline, even when empty. Plus still opens Add measurement.
- Tap a date or mark to outline the day and filter the list. Keep period totals above. Show the date and day values below. Tap again or choose All days to restore matching entries newest first. Feeding includes both bottles and nursing. Tap a row to open its existing editor. Refresh totals and rows after edits.

## Access (§§6, 8, 15)

Keep 44 pt targets. A month is one adjustable plot, not 31 tiny buttons. Tap for the nearest day. Offer a date picker from the range and previous/next day actions for precise selection. Announce date, values by kind, missing counts and selection. Example: “Thursday, November 5. Breast milk 180 milliliters. Formula 60 milliliters. Nursing 8 minutes, left.” Distinguish “Before first entry” from “No entries”.

At accessibility sizes stack switches, totals, legend and time below each entry label. Let content scroll above the timer. Thin axis labels before they collide. Keep full dates and values in the day readout. Check AX5, Increase Contrast, VoiceOver and Switch Control on device, including an empty day and clearing selection.
