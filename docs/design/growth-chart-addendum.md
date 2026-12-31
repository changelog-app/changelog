# Pebble addendum: Growth in Trends

**Approved design: pending owner choice on [#916](https://github.com/changelog-app/changelog/issues/916). Round 1 draft.**
[Owner direction](https://github.com/changelog-app/changelog/issues/916#issuecomment-8239001736): give the chart the width, cut text and explain how to see percentiles.
Proposed changes cover [Trends E–G](trends-addendum.md#decisions) and [Growth A, B and E](growth-percentiles-addendum.md).
Keep the [flat bands](flat-addendum.md), Settings, consent and calculation rules.

| Round 1 | Light | Dark |
|---|---|---|
| 1. Latest first | [Board](mockups/growth-chart/r1/lead-light.png) | [Board](mockups/growth-chart/r1/lead-dark.png) |
| 2. First entry | [Board](mockups/growth-chart/r1/row-light.png) | [Board](mockups/growth-chart/r1/row-dark.png) |
| 3. On the plot | [Board](mockups/growth-chart/r1/trace-light.png) | [Board](mockups/growth-chart/r1/trace-dark.png) |
| All three: empty Growth, Feeding, Diapers, Pumping | [Board](mockups/growth-chart/r1/shared-light.png) | [Board](mockups/growth-chart/r1/shared-dark.png) |

Read across each Growth board, then down. Synthetic readings, curves and ranks illustrate layout only.

- All time in kg, Month in cm, Week in pounds and ounces with Wednesday selected.
- Both details missing, birth date missing, sex missing with a single head measurement in inches.
- 375 × 667 pt after dismissal and with percentiles, then AX5 scrolled to the picker.

[Main run 52733153851](https://github.com/changelog-app/changelog/actions/runs/52733153851) supplies Trends chrome with nursing running.
The small frames fit that capture to the narrower width. Use native bars and safe areas on device.

## A. Where does the reading go? [Pebble §§6, 10–11](pebble-spec.md#trends-and-notes)

Recommend **2. First entry**. The date and value stay together without a second headline.

1. **Latest first.** Center the value and percentile in one band above the field picker. Keep 228 pt for the plot.
   The matching entry shows date, time and edit action instead of repeating the number.
2. **First entry.** Put the picker directly above the chart. Give the plot 270 pt.
   Enlarge the latest plotted value in its editable row. The picker names that field.
3. **On the plot.** Use the same 270 pt. Put the readout in a clear corner, with the edit row from 1.
   If neither upper nor lower corners fit, use 2. Never move a mark to fit text.

Allow another line under the value without reserving blank space. No estimate in this round.
Keep entries newest first. Preserve every other field and its percentile, even in the emphasized entry.
If newer entries lack the field, retain them and emphasize only the matching reading. Never substitute another field.
Drop the count, repeated period band, second date, age sentence and key below the plot. Age stays in Settings.

Keep Week, Month and All time, range picker, arrows and calendar spacing per [Growth B](growth-percentiles-addendum.md#b-how-do-the-lines-fit-3-8-10).
Tap a day to outline it and filter entries. Use its latest plotted reading instead of a second summary.
Show the chosen date once beside “All days”. Keep times for multiple readings that day.
An empty day keeps its date, empty message and “All days”. Tap again or use “All days” to restore the period.
Keep scale and field fixed during selection.

## B. How do labels fit? [Pebble §§3, 6, 8](pebble-spec.md#8-spacing-and-sizes)

Recommend full-bleed grid lines. Inset only enough to keep end marks and selection outlines intact.
Remove the right gutter in all four charts. Keep other categories’ 100 pt plots, zero baseline, keys, summaries and lists.
Put their scale between columns. Keep Growth units from Settings, including whole pounds with ounces.

Draw the 3 pt recorded path and hollow dots over three 1 pt `textSecondary` curves.
Label each curve directly, “25th”, “50th”, “75th”. Name “WHO growth standards” once above the plot when percentiles exist.
Keep “42nd percentile”, including “1st percentile” and “99th percentile” at the limits.
Keep [Growth B’s eligibility rules](growth-percentiles-addendum.md#b-how-do-the-lines-fit-3-8-10), including table boundaries and missing values.

Measure localized labels at the current text size. Exclude points, paths, bars, day outlines and placed labels plus 4 pt.
Break only the label’s own guide or reference stroke. Slide along it, then try the opposite end.
If curves bunch up, stagger their labels in open space with short leaders. Thin intermediate scale ticks first.
If no gap fits, pad the vertical domain for clear top and bottom labels. Keep both bounds.
Never cut a reading, compress units or hide a curve behind a scale value.

## C. How do percentiles appear? [Pebble §§10, 14](pebble-spec.md#14-copy)

Recommend one dismissible row below the dates, starting with the first measurement.
Read the current log’s optional details from [first run](first-run-addendum.md) or Settings. Skipping setup leaves saved details alone.

| Missing | Tap the text or chevron |
|---|---|
| Both | “Set birth date and sex to see growth percentiles.” Open Birth date. |
| Birth date | “Set birth date to see growth percentiles.” Open Birth date. |
| Sex | “Set sex to see growth percentiles.” Open Sex. |

Reuse the [Settings drawers](growth-percentiles-addendum.md#c-what-goes-in-settings-8-10-14), including the shared-log notice before choices.
Closing without a change writes nothing. After one change, update the hint to the remaining detail.
After both, remove the row and refresh eligible readings and curves immediately, including after sync. Keep the selection.
The separate × hides all three hints permanently on this phone for this log, across launches, edits and later removal.
Dismissal changes no shared data. Both Settings rows remain available. Setting both still shows percentiles.

No measurements anywhere: “No measurements” and “Tap + to add the first measurement.” Keep the picker and range.
No setup row. One reading gets one dot. Empty periods keep [Trends navigation](trends-addendum.md#reading-the-chart).

## D. What fits and what speaks? [Pebble §15](pebble-spec.md#15-accessibility)

Recommend sizing from the space above the timer or tabs. Budget for the first row before sizing the plot.
At 375 × 667 use the first-entry layout and about 142 pt for the plot. With less room, scroll rather than clip.
At AX5 stack controls, wrap fields and hints, thin dates to endpoints and let the list scroll with the chart.

Keep 44 pt targets. Voice Control uses visible text, “Hide percentile hint”, “Add measurement” and “All days”.
Keep one adjustable VoiceOver chart with previous and next day actions. Keep the date picker for precise selection.
Speak date, selection, field, full units and eligible percentile. Read the source and ordered lines once, never each segment.
Keep one stop per editable entry with all values. After dismissal return focus to the chart.
Check both palettes on device with AX5, Increase Contrast, VoiceOver, Voice Control and Switch Control.
Try an empty day, both drawers, dismissal, relaunch and a unit change with a selected day.
