# Pebble addendum: Growth in Trends

**Approved design: On the plot, round 2, variant 1.**
[Owner approval on #916](https://github.com/changelog-app/changelog/issues/916#issuecomment-8240821040) following
[round 1 feedback](https://github.com/changelog-app/changelog/issues/916#issuecomment-8240084250).
Change [Trends E–G](trends-addendum.md#decisions) for Growth only and [Growth A, B and E](growth-percentiles-addendum.md).
Keep the [flat bands](flat-addendum.md), Settings, consent and calculation rules.

| Round 2 | Light | Dark |
|---|---|---|
| Growth for #916 | <img src="mockups/growth-chart/growth-light.png" width="320" alt="Growth charts and setup hints in light mode"> | <img src="mockups/growth-chart/growth-dark.png" width="320" alt="Growth charts and setup hints in dark mode"> |
| Separate follow-up: weight only | <img src="mockups/growth-chart/preview-light.png" width="320" alt="Daily weight change and estimate shading in light mode"> | <img src="mockups/growth-chart/preview-dark.png" width="320" alt="Daily weight change and estimate shading in dark mode"> |

Read across each Growth board, then down. Synthetic readings, curves and ranks illustrate layout only.

- All time in kg, Month in cm, Week in pounds and ounces with Thursday selected.
- Both details missing, birth date missing, sex missing with a single head measurement in inches.
- 375 × 667 pt with percentiles, AX5 after dismissal, then an empty log.

Preview only, not part of the #916 build:

- All time and current Month with gain and shading, then a past Week with gain only.
- Loss in the first week, gain without either detail, then 375 × 667 pt scrolled to the picker.
- AX5 at two scroll positions, then the current Week with shading in pounds and ounces.

[Main run 52733153851](https://github.com/changelog-app/changelog/actions/runs/52733153851) supplies Trends chrome with nursing running.
The small frames fit that capture to the narrower width. Use native bars and safe areas on device.

## A. Where does the reading go? [Pebble §§6, 10–11](pebble-spec.md#trends-and-notes)

Give the plot 270 pt at standard size.
One left edge at 24 pt: scale values, reading, percentile, list rows.
Anchor the reading there, 6 pt below the top rule. Stack the percentile beneath it.
Before display, measure the widest readout across selectable days and pad the upper domain for that space.
Only if a curve or mark would touch it, use the lower left above the bottom scale value, same 24 pt edge, never the right.
Still touched: widen the scale. All before first paint.
A reading far smaller than the others, like 57 g typed instead of 5700 g: scale starts at zero, its mark rests on the bottom rule.
The scale always holds every value. Only the zero label may touch such a first mark or its path.
Freeze the position and scale while viewing that chart, including day changes. Never move a mark to fit text.

Repeat the latest measurement in its normal row. Every row starts with the date, then “Weight 5.7 kg” and “42nd percentile”.
Use one form for the whole list: percentile beside every reading, or below every one when the longest value of the current units has no room beside it.
Use the same type and disclosure throughout. Keep newest first. Preserve all fields and eligible percentiles.
If newer entries lack the plotted field, retain them. Never substitute another field.
Drop the count, repeated period band, second date, age sentence and key below the plot. Age stays in Settings.

Keep Week, Month and All time, range picker, arrows and calendar spacing per [Growth B](growth-percentiles-addendum.md#b-how-do-the-lines-fit-3-8-10).
Tap a day to outline it and filter entries. Use its latest plotted reading instead of a second summary.
Show the weekday beside “All days”. Keep dates in the rows. Keep times for multiple readings that day.
An empty day keeps its date, empty message and “All days”. Tap again or use “All days” to restore the period.
Keep scale and field fixed during selection.

## B. How do labels fit? [Pebble §§3, 6, 8](pebble-spec.md#8-spacing-and-sizes)

Run grid lines edge to edge. Inset only enough to keep end marks and selection outlines intact.
Remove the right gutter only in Growth. Feeding, Diapers and Pumping keep their existing right axes and layouts.
Set all three scale values 24 pt from the left, 3 pt above their rules. Keep units from Settings, including “12 lb 8 oz”.

Draw the 3 pt recorded path and hollow dots over three 1 pt `textSecondary` curves.
Label each curve directly, “25th”, “50th”, “75th”. Set “WHO growth standards” once in small secondary type
at bottom right inside the chart when percentiles exist. If crowded, move the credit below the chart.
Keep “42nd percentile”, including “1st percentile” and “99th percentile” at the limits.
Keep [Growth B’s eligibility rules](growth-percentiles-addendum.md#b-how-do-the-lines-fit-3-8-10), including table boundaries and missing values.

Measure localized labels at the current text size. Reserve the three left labels before placing marks.
Fit the domain outward until each label clears paths and points. Never drop the middle label or move one right.
Center each percentile label in its own curve. Cut only this curve, 3 pt wider than the label on each side, no patch behind.
Slide it along the curve to the free place nearest the right end, some curve showing on both sides.
Free: clear of points, recorded path, other curves, rules, shade, all other text and selection outlines.
No free place: leave the label out, never widen the scale for it. VoiceOver still names all three.
Never cut a reading, compress units or hide a curve behind a scale value.

## C. How do percentiles appear? [Pebble §§10, 14](pebble-spec.md#14-copy)

Show one dismissible row below the dates, starting with the first measurement.
Read the current log’s optional details from [first run](first-run-addendum.md) or Settings. Skipping setup leaves saved details alone.

| Missing | Tap the text or chevron |
|---|---|
| Both | “Set birth date and sex to see growth percentiles.” Open Birth date. |
| Birth date | “Set birth date to see growth percentiles.” Open Birth date. |
| Sex | “Set sex to see growth percentiles.” Open Sex. |

Reuse the [Settings drawers](growth-percentiles-addendum.md#c-what-goes-in-settings-8-10-14), including the shared-log notice before choices.
Closing without a change writes nothing. After one change, update the hint to the remaining detail.
After both, remove the row and refresh eligible readings and curves immediately, including after sync. Keep the selection.
The separate × hides all three hints permanently on this iPhone, across launches, edits, sharing and later removal.
One yes/no per iPhone, not per log. Only an erase clears it.
Dismissal changes no shared data. Both Settings rows remain available. Setting both still shows percentiles.

No measurements anywhere: “No measurements” and “Tap + to add the first measurement.” Keep the picker and range.
No setup row. One reading gets one dot. Empty periods keep [Trends navigation](trends-addendum.md#reading-the-chart).

## D. What fits and what speaks? [Pebble §15](pebble-spec.md#15-accessibility)

Use the space above the timer or tabs. Budget for the first row before sizing the plot.
Count the Stop bar even without a timer: starting one moves nothing.
At 375 × 667 keep the reading inside a plot of at least 164 pt. With less room, scroll rather than clip.
At AX5 stack controls, wrap fields and hints, thin dates to endpoints and let the list scroll with the chart.

Keep 44 pt targets. Voice Control uses visible text, “Hide percentile hint”, “Add measurement” and “All days”.
Keep one adjustable VoiceOver chart with previous and next day actions. Keep the date picker for precise selection.
Speak date, selection, field, full units and eligible percentile. Read the source and ordered lines once, never each segment.
Keep one stop per editable entry with all values. After dismissal return focus to the chart.
Check both palettes on device with AX5, Increase Contrast, VoiceOver, Voice Control and Switch Control.
Try an empty day, both drawers, dismissal, relaunch and a unit change with a selected day.

## E. What fits next? [Pebble §§10, 14–15](pebble-spec.md#14-copy)

Allow the readout to grow for these **separate follow-up** states. No blank placeholder in #916.
Weight only. Never show a rate or shading for Length or Head size.

Under the measured value and percentile, show the signed daily change between two actual weighings.
Use the earlier date. Keep the same secondary type and color for loss. Examples:

- “5.7 kg”, “42nd percentile”, “+28 g a day since Oct 26”
- “+1 oz a day since Oct 26”
- “−20 g a day since Jul 6”

Keep measured change without profile details. Omit it without two dated weights.
Shading needs a percentile. Start at the last weighing and stop at today, even mid-period.
Show it in All time and in Week or Month containing today, never in past periods.
The All time example spans 20 weeks from Jul 4 to Nov 21. The last weighing was Nov 6, 15 days earlier.
The soft fill widens to 5% above and below the continued percentile at today.
No outline, center stroke, endpoint mark, estimated number, selectable reading or list entry.

Only while shaded, show and speak this caption once below the dates. Let it wrap at the chosen text size:

> Shaded: where the weight may be today. An estimate, not a weighing.

[ADR 0027](../decisions/0027-weight-band.md) holds method and limits. Owner's fixes (2026-12-30, #921) win over the preview pictures:
gain compares with the newest weighing at least 7 days older, otherwise no line, so none in the first week.
Caption breaks after “today.” when it needs two lines. “25th”, “50th”, “75th” stand outside the shade. Its right end is soft too:
it fades over a quarter of the shade's width, at most 24 pt, so the shade still shows at today.

## Rejected

- Round 1, Latest first: the separate headline took space from the chart.
- Round 1, First entry: emphasizing the newest row broke the uniform list.
- Round 1, On the plot: the reading changed corners, scale labels switched sides and the WHO credit crowded the picker.
- Round 1, shared scales: labels squeezed between bars in Feeding, Diapers and Pumping.
