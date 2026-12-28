# Pebble addendum: Trends

**Approved design: pending.** Round 2 draft for [#801](https://github.com/changelog-app/changelog/issues/801). The owner [chose Lanes with two changes](https://github.com/changelog-app/changelog/issues/801#issuecomment-8147548259) and [clarified where minutes belong](https://github.com/changelog-app/changelog/issues/801#issuecomment-8147548639).

[Main run 52263626398](https://github.com/changelog-app/changelog/actions/runs/52263626398) supplies Growth’s chrome, unit switch and running timer. The captured tab still says Growth. Keep the system bar from #798 when building.

Read across, then down: Feeding and Diapers for a week, Pumping and Growth for a month. Synthetic records.

| Direction | Light | Dark |
|---|---|---|
| Lanes | [Four charts](mockups/trends/r2/lanes-light.png) | [Four charts](mockups/trends/r2/lanes-dark.png) |
| Details, scrolled past category controls | [Sparse log, empty day, empty week, AX5](mockups/trends/r2/states-light.png) | [Same states](mockups/trends/r2/states-dark.png) |

## Decisions

Follow [Pebble](pebble-spec.md) and [Flat](flat-addendum.md). Recommend **Lanes** with Focus’s period switch and single Feeding chart.

| Decision | Recommendation |
|---|---|
| A. Tab (§§9–10) | Trends, `chart.bar`. Replace Growth in place. Keep the inline title. |
| B. Category (§§7–8) | Keep Feeding, Diapers, Pumping and Growth in one row. Underline the active category. |
| C. Dates (§10) | Show Week and Month together in a segmented switch below the categories. Previous and next arrows flank the date range. |
| D. Feeding (§§6, 14) | Plot bottle volume only. Show bottle volume and completed nursing session count above the chart. Repeat both for the selected day below. Never sum nursing minutes. |
| E. Other summaries (§14) | Show diaper counts by kind, pumped volume and latest recorded measurement. Skip averages when the log may be incomplete. |

## Reading the chart

Proposed exception to §10’s no-charts rule: plot recorded values here only. No percentiles, comparisons with other children, targets, judgments or advice. Calculate on iPhone from the local log. No new server data. Aggregate once per change, reuse daily values when selecting and load rows lazily.

- Open Feeding for the current calendar week. Respect local first weekday, time zone and calendar month boundaries. Assign finished sessions to their start day, even across midnight or a clock change. Keep the running accessory separate. Exclude active timers from totals and rows.
- Keep the period when changing category. Switching week/month anchors on the chosen day, otherwise today for the current period or the first visible date for past periods. Disable forward at the current period. Clear day selection on period or category change.
- Show one position per day. Start columns at zero. Use solid, striped and outlined marks with matching words (§§3, 15). Count mixed once, never as both wet and dirty. Bottle stacks use breast milk, formula and unknown milk type. Pumping uses one solid column. Follow Settings for mL or fl oz throughout, rounding only for display.
- Keep missing amounts in the list. Count them beside the chart, even alongside known amounts. If all amounts are absent, show “No amounts recorded” instead of zero. Nursing never counts as a missing amount. Show minutes and side only in each nursing entry. Use “Side not recorded” when needed.
- Leave days before the first record blank. Name the log start when it falls inside the period. Keep empty days selectable. An empty period replaces the plot and rows with a dated message. Keep navigation and Growth units available.
- Growth: choose Weight, Length or Head circumference. Join recorded points in time order. One reading gets one dot. No invented readings between points. Keep all measurements in the period editable, including those missing the plotted field. Keep Metric/Imperial linked to Settings and Timeline, even when empty. Plus still opens Add measurement.
- Tap a date or mark to outline the day and filter the list. Keep period totals above. Show the date and day values below. Tap again or choose All days to restore matching entries newest first. Feeding includes both bottles and nursing. Tap a row to open its existing editor. Refresh totals and rows after edits.

## Access (§§6, 8, 15)

Keep 44 pt targets. A month is one adjustable plot, not 31 tiny buttons. Tap for the nearest day. Offer a date picker from the range and previous/next day actions for precise selection. Announce date, values by kind, missing counts and selection. Example: “Thursday, November 5. Selected. Bottle 240 milliliters. Breast milk 180 milliliters. Formula 60 milliliters. One nursing session.” Distinguish “Before first entry” from “No entries”.

At accessibility sizes stack switches, totals, legend and time below each entry label. Let content scroll above the timer. Thin axis labels before they collide. Keep full dates and values in the day readout. Check AX5, Increase Contrast, VoiceOver and Switch Control on device, including an empty day and clearing selection.
