# Pebble addendum: Trends

**Approved design: Lanes, round 4, variant 1.** [Owner approval on #801, 2026-12-28](https://github.com/changelog-app/changelog/issues/801#issuecomment-8148159794). Metric and imperial units stay in Settings only.

[Main run 52263626398](https://github.com/changelog-app/changelog/actions/runs/52263626398) supplies Growth’s chrome and running timer. The captured tab still says Growth. Keep the system bar from #798 when building.

Read across, then down: Feeding and Diapers for a week, Pumping and Growth for a month. Synthetic records.

| Direction | Light | Dark |
|---|---|---|
| Lanes | <img src="mockups/trends/lanes-light.png" width="320" alt="Feeding, Diapers, Pumping and Growth in light mode"> | <img src="mockups/trends/lanes-dark.png" width="320" alt="Feeding, Diapers, Pumping and Growth in dark mode"> |
| Details | <img src="mockups/trends/states-light.png" width="320" alt="Sparse log, empty day, empty week and AX5 in light mode"> | <img src="mockups/trends/states-dark.png" width="320" alt="Sparse log, empty day, empty week and AX5 in dark mode"> |

## Decisions

Growth differs in E–G: [Growth in Trends](growth-chart-addendum.md) (#916) puts reading, scale and curve names inside a wider, taller chart, no right axis, no period header. Mockups above predate it.

Follow [Pebble](pebble-spec.md) and [Flat](flat-addendum.md). These rules supersede the Growth tab, chart and unit switch rules in Pebble §§9–10.

| Decision | Approved rule |
|---|---|
| A. Tab (§§9–10) | Trends, `chart.bar`. Replace Growth in place. No title row, + beside the tabs in every category ([bottom bar](bottom-bar-addendum.md)). |
| B. Category (§§7–8) | Keep Feeding, Diapers, Pumping and Growth in one row. Underline the active category. |
| C. Dates (§10) | Put the date range between arrows on the left. Keep Week and Month visible in a segmented switch on the right. Growth adds All time, without arrows. |
| D. Feeding (§§6, 14) | Plot bottle volume only. Show bottle volume and completed nursing session count above the chart. Repeat both for the selected day below. Never sum nursing minutes. |
| E. Banner (§14) | Center one large value above one detail line. Pair diaper count with counts by kind, pumped volume with session count, and latest measurement with its kind and date. |
| F. Chart (§§6, 8) | Reserve one row for the Feeding or Diapers legend, or the Growth measurement picker. Leave it blank for Pumping. Keep the same plot height, grid, right axis and date labels. Weight in pounds only: right axis 86 pt with "9 lb 6 oz" labels ([growth E](growth-entry-addendum.md#e-imperial-display-6-10-14)). Reserve a line below the dates for missing amounts or log start. |
| G. List (§11) | Put the day or period above its value on the left. Show All days on the right only for a selected day. Use the same leading date or time column, entry type and disclosure in every 58 pt minimum row. Growth: one line per measurement. Show durations as `8min`. |
| H. Day headings (§§10–11, 15) | For a full week or month, group Feeding, Diapers and Pumping entries by day, newest day first. Keep the period header. Start each group with a small Timeline-style date above the same value shown when selecting that day. Expose both as one VoiceOver heading. Skip days without entries. A selected day needs no extra heading. Growth keeps dates in its rows. |

## Reading the chart

Plot recorded values in Trends only. Growth adds percentiles, reference lines and All time by the [growth percentiles addendum](growth-percentiles-addendum.md), for weight also a soft shade until today by [growth chart E](growth-chart-addendum.md#e-what-fits-next-pebble-10-1415) and [ADR 0027](../decisions/0027-weight-band.md). No targets, judgments or advice. Calculate on iPhone from the local log. No new server data. Aggregate once per change, reuse daily values when selecting and load rows lazily.

- Open Feeding for the current calendar week. Respect local first weekday, time zone and calendar month boundaries. Assign finished sessions to their start day, even across midnight or a clock change. Keep the running timer separate. Exclude active timers from totals and rows.
- Keep the period when changing category. Switching week/month anchors on the chosen day, otherwise today for the current period or the first visible date for past periods. Disable forward at the current period. Clear day selection on period or category change.
- Show one position per day. Start columns at zero. Use solid, striped and outlined marks with matching words (§§3, 15). Count mixed once, never as both wet and dirty. Bottle stacks use breast milk, formula and unknown milk type. Pumping uses one solid column. Follow Settings for mL or fl oz throughout, rounding only for display.
- Keep missing amounts in the list. Count them beside the chart, even alongside known amounts. If all amounts are absent, show “No amounts recorded” instead of zero. Nursing never counts as a missing amount. Show minutes and side only in each nursing entry. Use “Side not recorded” when needed.
- Leave days before the first record blank. Name the log start when it falls inside the period. Keep empty days selectable. An empty period replaces the plot and rows with a dated message. Keep navigation and measurement choice available.
- Growth: choose Weight, Length or Head size. Join recorded points in time order. One reading gets one dot. No invented readings between points. Keep all measurements in the period editable, including those missing the plotted field. Use the Metric/Imperial preference from Settings, shared with Timeline. Omit the duplicate switch on Trends. Plus opens the [Growth sheet](growth-entry-addendum.md).
- Tap a date or mark to outline the day and filter the list. Keep period totals above. Show the date and day values below. Tap again or choose All days to restore matching entries newest first. Feeding includes both bottles and nursing. Tap a row to open its existing editor. Refresh totals and rows after edits.

## Access (§§6, 8, 15)

Keep 44 pt targets. A month is one adjustable plot, not 31 tiny buttons. Tap for the nearest day. Offer a date picker from the range and previous/next day actions for precise selection. Announce date, values by kind, missing counts and selection. Example: “Thursday, November 5. Selected. Bottle 240 milliliters. Breast milk 180 milliliters. Formula 60 milliliters. One nursing session.” Distinguish “Before first entry” from “No entries”.

At accessibility sizes stack switches, totals, legend and time below each entry label. Let content scroll above the timer. Thin axis labels before they collide. Keep full dates and values in the day readout. Check AX5, Increase Contrast, VoiceOver and Switch Control on device, including an empty day and clearing selection.

## Rejected

- Round 1, Lanes: the owner [chose session counts and a visible period switch](https://github.com/changelog-app/changelog/issues/801#issuecomment-8147548259) over the nursing chart and period menu.
- Round 1, Focus: the category menu hid the other three choices.
- Round 1, Grid: two rows replaced the single category row and daily minutes crowded the chart.
- Round 2: [inconsistent layouts](https://github.com/changelog-app/changelog/issues/801#issuecomment-8147775584) moved the chart between categories.
- Round 3: full-period lists lacked [day headings and daily values](https://github.com/changelog-app/changelog/issues/801#issuecomment-8147988610).
