# Pebble addendum: growth percentiles

**Approved design: pending.** Round 1 for [#884](https://github.com/changelog-app/changelog/issues/884).
[Owner direction](https://github.com/changelog-app/changelog/issues/884#issuecomment-8203264419): percentiles yes, judgments no.
All quoted copy awaits owner review. This draft proposes an exception to [Pebble §10](pebble-spec.md#trends-and-notes)
and [Trends](trends-addendum.md#reading-the-chart) for Growth only.

**Before build:** a person must check the exact WHO tables, redistribution terms for a free public app and required attribution.
If unclear or disallowed, stop and ask the owner. No tables included. Dates, readings, curves and percentiles are synthetic layout examples, never reference values.

[Main run 52388083307](https://github.com/changelog-app/changelog/actions/runs/52388083307) still shows the old Growth tab.
Build with the approved Trends bar. Keep the [#859 estimate](around-now-addendum.md) unchanged.
Read across, then down: Month in kg, Week in pounds and ounces with Monday selected, scrolled entries, AX5.

| Direction | Light | Dark |
|---|---|---|
| 1. Pairs | <img src="mockups/growth-percentiles/r1/pairs-light.png" width="320" alt="Percentiles beside readings"> | <img src="mockups/growth-percentiles/r1/pairs-dark.png" width="320" alt="Pairs in dark mode"> |
| 2. Ledger | <img src="mockups/growth-percentiles/r1/ledger-light.png" width="320" alt="Percentiles under readings and a changing chart key"> | <img src="mockups/growth-percentiles/r1/ledger-dark.png" width="320" alt="Ledger in dark mode"> |
| 3. Columns | <img src="mockups/growth-percentiles/r1/column-light.png" width="320" alt="Split headline and dates above wide rows"> | <img src="mockups/growth-percentiles/r1/column-dark.png" width="320" alt="Columns in dark mode"> |
| Settings: empty, one, both shared. Change, remove, Create. Add, existing details, missing sex. | <img src="mockups/growth-percentiles/r1/setup-light.png" width="320" alt="Optional details and sharing choices"> | <img src="mockups/growth-percentiles/r1/setup-dark.png" width="320" alt="Settings and sharing in dark mode"> |
| Supplemental: before birth, past two years, edit date, export | <img src="mockups/growth-percentiles/r1/limits-light.png" width="320" alt="Measurements without percentiles, date picker and backup notice"> | <img src="mockups/growth-percentiles/r1/limits-dark.png" width="320" alt="Table limits and backup in dark mode"> |

## A. Where does the number go? (§§6, 10, 11, 14)

Recommend **Pairs**. Keep the date column and one disclosure per entry. Each measurement gets its own line.
Put “42nd percentile” beside “Weight 5.7 kg” in secondary text. Keep Weight, Length, Head size in that order.
Skip missing fields. End each entry with percentiles with “WHO growth standards” once.
Tap anywhere in the entry to edit the measurement. No percentile in the editor, Timeline, widgets or Siri.

Keep the latest reading for the plotted field above the chart, even with a day selected.
Under “Latest weight · Nov 6” show “42nd percentile · WHO growth standards”.
Below the chart keep the period and measurement count. On selection show the day, its latest plotted value, percentile, source and “All days”.
Keep every reading in the filtered list. Never average percentiles. Ledger moves the percentile to the chart key, which follows selection.
Columns splits the headline and gives long readings the width of the row.

Once after the entries:

> A single percentile tells you little on its own, so ask your baby’s doctor if you have questions.
>
> Age starts at birth, even for babies born early.

## B. How do the lines fit? (§§3, 8, 10)

Recommend widening only the vertical scale. Keep Week, Month, the field picker and plot height.
For each visible date in range, use age in calendar days from birth on that date, never age today.
Fit the recorded values and all three curves together, then pad both ends and round ticks outward.
Keep that scale when selecting a day. Reserve 86 pt on the right for “12 lb 8 oz”.
Convert ticks and readings for display only. Changing units in Settings never changes a percentile.

Draw 1 pt `textSecondary` lines behind the 3 pt recorded path and hollow points.
Label from bottom to top: “WHO growth standards · 25th, 50th, 75th”.
Keep the day outline. No zones, grades, targets, alerts or advice.

Either setting missing: keep Growth exactly as today, including its close scale. No setup prompt.
Before birth, beyond the first two years, outside a table or for an impossible value like 590 cm:
keep the editable reading and omit its percentile, even in the headline and speech. Never clamp or substitute an older reading.
Other valid fields keep theirs. Stop curves at table boundaries. With no eligible readings for the field, omit curves and key.
Without any percentiles, omit source and explanatory copy too.

## C. What goes in Settings? (§§8, 10, 14)

Recommend a [flat band](flat-addendum.md) “Growth percentiles” after Account and sharing.
Two independent rows: “Birth date” and “Sex”. Each starts at “Not set”.

> Both are optional. Trends uses both to show growth percentiles for the first two years.
>
> Age starts at birth, even for babies born early.

Shared logs also show this before any change:

> Everyone in this log can see and change birth date and sex. The server stores both with the log.

Tap a row for a date-only picker through today or a checked choice of “Female” or “Male”.
No inferred value. “Save” commits an explicit choice. Close discards edits.
On a shared log use “Save for everyone”. Refresh Trends after local or synced changes.

Offer removal only for a saved field. Confirm with the matching action and “Cancel”:

- “Remove birth date?” “This removes the birth date for everyone in this log. Measurements and sex stay. Trends won’t show percentiles without both details.” “Remove birth date”
- “Remove sex?” “This removes sex for everyone in this log. Measurements and birth date stay. Trends won’t show percentiles without both details.” “Remove sex”

On a local log replace “for everyone in this log” with “from this log on this iPhone”.

## D. What leaves this iPhone? (§§10, 14)

Recommend an explicit choice before upload. Keep [sharing](sharing-addendum.md) disclosures for entries, earlier logs, notes and removed entries.
Show “Include birth date and sex?”, the saved values and the shared-log notice from C.
No default. Cancel or close sends nothing.

| Step | Include | Skip |
|---|---|---|
| Create a shared log | “Create and include both” | “Create without either” |
| Add to the log | “Add entries and both details” | “Add entries only” |

One saved detail: show both rows, one “Not set”. Ask “Include birth date?” or “Include sex?”.
Use “Create with birth date”, “Create without birth date” or “Add entries and birth date”, “Add entries only”.
For sex use “Create with sex”, “Create without sex” or “Add entries and sex”, “Add entries only”.
Neither saved: keep the existing flow. Archive never uploads either field.
Skipped details stay with the local source and never queue for the shared log.

If the destination already has both, show the shared notice and:

> This log already has a birth date and sex. It will keep both. This iPhone won’t send its birth date or sex.

Only “Add entries only” or close. For one existing field say “This log already has a birth date.” or “This log already has sex recorded.”
Then “This iPhone won’t send either detail. You can change them in Settings.”
Never silently combine two logs’ details. Recheck before sending. Changed destination or values invalidate consent.

Export, above “Share backup”:

> Anyone with this file can read your journal, including notes, entries you removed, and any birth date and sex you saved.

Restore preview: “This backup includes birth date and sex. Restoring won’t bring back details you removed.”
Name only fields present. Omit this line if absent. Restore the saved set together or skip it.

Carry into planning: one record per log outside journal entries, independent change stamps, removal wins over older offline writes.
Bind pending writes to their log. Keep older phones working without losing either field.
Use both only for percentiles. Calculate on device. Delete with the log.
Name both in privacy copy, threat model and App Store answers.

## E. How does it read aloud? (§§6, 8, 15)

Recommend one VoiceOver stop per editable row, one adjustable chart and one static reference description.
Read full localized units. Omit absent clauses. Examples:

- Row: “November 6. Weight 5.7 kilograms, 42nd percentile. Length 59 centimeters, 41st percentile. Head size 39 centimeters, 35th percentile. WHO growth standards.”
- Day: “Monday, November 2. Selected. Weight 12 pounds 2 ounces, 40th percentile. Length 23 inches, 39th percentile. WHO growth standards.”
- Lines: “WHO growth standards for weight by age. Reference lines from bottom to top: 25th, 50th and 75th percentiles.”

Keep previous and next day actions, range picker and “All days”. Never focus individual line segments.
At AX5 stack date, each reading and its percentile, then source. Stack switches and actions, wrap labels and scroll above the timer.
Thin ticks before they collide. Keep 44 pt targets and visible labels for Voice Control.
Check both palettes with Increase Contrast, VoiceOver, Switch Control and AX5 on device, including removal and a day without readings.
