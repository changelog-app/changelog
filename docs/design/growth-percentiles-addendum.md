# Pebble addendum: growth percentiles

**Approved design: Pairs with All time, round 2, variant 1.** [Factory judge’s pick](https://github.com/changelog-app/changelog/pull/890#issuecomment-8204607022) following the [owner’s revision on #884](https://github.com/changelog-app/changelog/issues/884#issuecomment-8204256689).
[Owner direction](https://github.com/changelog-app/changelog/issues/884#issuecomment-8203264419): percentiles yes, judgments no.
For Growth only, these rules supersede the percentile and period rules in [Pebble §10](pebble-spec.md#trends-and-notes)
and [Trends](trends-addendum.md#reading-the-chart).
[Growth in Trends](growth-chart-addendum.md) (#916) replaces the headline, key, right axis and setup rule of A, B and E.
Mockups below still show the old layout.

Dates, readings, curves and percentiles are synthetic layout examples, never reference values. See F for the data source.

[Main run 52388083307](https://github.com/changelog-app/changelog/actions/runs/52388083307) still shows the old Growth tab.
Build with the approved Trends bar. Keep the [#859 estimate](around-now-addendum.md) unchanged.
Read Growth across, then down: All time with one, three and thirteen readings; Month, Week with Monday selected, scrolled entries;
All time without a birth date, then two scroll positions at AX5.

| Screen | Light | Dark |
|---|---|---|
| Growth | <img src="mockups/growth-percentiles/pairs-light.png" width="320" alt="All time, Month, Week and largest text"> | <img src="mockups/growth-percentiles/pairs-dark.png" width="320" alt="Pairs in dark mode"> |
| Settings: empty, one, both shared. Edit sex, remove, Create. Add, existing details, edit birth date. | <img src="mockups/growth-percentiles/setup-light.png" width="320" alt="Optional details and sharing choices"> | <img src="mockups/growth-percentiles/setup-dark.png" width="320" alt="Settings and sharing in dark mode"> |

## A. Where does the number go? (§§6, 10, 11, 14)

Keep the date column and one disclosure per entry. Each measurement gets its own line.
Put “42nd percentile” beside “Weight 5.7 kg” in secondary text. Keep Weight, Length, Head size in that order.
Skip missing fields. Name the source only once, in the chart.
Tap anywhere in the entry to edit the measurement. No percentile in the editor, Timeline, widgets or Siri.

Latest reading of the plotted field stands in the chart, percentile below it; with a day selected, that day's latest.
Below the chart only a selected day has a band: weekday and “All days”.
Keep every reading in the filtered list. Never average percentiles.
The age sentence stays in Settings only.

## B. How do the lines fit? (§§3, 8, 10)

Growth alone gets “Week”, “Month” and “All time” beside the period name.
Keep arrows for Week and Month. All time shows a start date through “Today” without arrows. Tap the range to select a day.
Show every measurement from birth through today, including readings after 24 months. A measurement dated before
birth moves the start back to it.
Without a birth date start at the first measurement across all fields. With no measurements keep the empty state and period choices.
Use calendar spacing. One reading gets one dot. Connect multiple readings in time order. Never thin the list.
Switching to another category restores the last Week or Month. Keep the field picker and plot height.

For each visible date in range, use age in calendar days from birth on that date, never age today.
Fit the recorded values and all three curves together, then pad both ends and round ticks outward.
Keep that scale when selecting a day. Scale values stand inside the chart, no right axis.
Convert ticks and readings for display only. Changing units in Settings never changes a percentile.

Draw 1 pt `textSecondary` lines behind the 3 pt recorded path and hollow points.
Label each line “25th”, “50th”, “75th”. “WHO growth standards” stands once, bottom right in the chart.
Keep the day outline. No zones, grades, targets, alerts or advice.

Either setting missing: keep all three periods, the close scale and recorded values only. One [dismissible hint](growth-chart-addendum.md#c-how-do-percentiles-appear-pebble-10-14) names what is missing.
First weeks: a number from the day of birth on, by whole days. Both ends: “1st percentile” and “99th percentile”,
also for a value further out ([owner on #884](https://github.com/changelog-app/changelog/issues/884)).
Before birth, beyond the first two years (day 730) or for an impossible value like 590 cm:
keep the editable reading and omit its percentile, even in the chart and speech. Never substitute an older reading.
Other valid fields keep theirs. Stop curves at table boundaries, even in All time.
With no eligible readings for the plotted field, omit curves and leave only the source if other fields have percentiles.
Without any percentiles, omit the source too.

## C. What goes in Settings? (§§8, 10, 14)

Put a [flat band](flat-addendum.md) “Growth percentiles” after Account and sharing.
Two independent rows: “Birth date” and “Sex”. Each starts at “Not set”.

> Both are optional. Trends uses both to show growth percentiles for the first two years.
>
> Age starts at birth, even for babies born early.

Shared logs show this in Settings and inside each drawer above the picker, before any choice:

> Everyone in this log can see and change birth date and sex. Both are encrypted before they leave your iPhone.

Tap a row for a date-only picker through today or a checked choice of “Female” or “Male”.
Follow [#881](https://github.com/changelog-app/changelog/issues/881) and [#882](https://github.com/changelog-app/changelog/issues/882).
Show only the title at the top. “Done” at the bottom, swiping down or tapping outside all close the drawer and keep the change.
No Save button or separate confirmation. Opening and closing without a change writes nothing.
Never infer a birth date from the initial wheel position. Refresh Trends after local or synced changes.

Offer removal below “Done” only for a saved field. Ask once with the matching action and “Cancel”.
Cancel returns to the drawer. Confirm removes the field and closes without reapplying the picker value.

- “Remove birth date?” “This removes the birth date for everyone in this log. Measurements and sex stay. Trends won’t show percentiles without both details.” “Remove birth date”
- “Remove sex?” “This removes sex for everyone in this log. Measurements and birth date stay. Trends won’t show percentiles without both details.” “Remove sex”

On a local log replace “for everyone in this log” with “from this log on this iPhone”.

## D. What leaves this iPhone? (§§10, 14)

Ask before upload. Keep [sharing](sharing-addendum.md) disclosures for entries, earlier logs, notes and removed entries.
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
Use both only for percentiles and the [weight band](../decisions/0027-weight-band.md) carried on from them. Calculate on device. Delete with the log.
Name both in privacy copy, threat model and App Store answers.

## E. How does it read aloud? (§§6, 8, 15)

Use one VoiceOver stop per editable row, one adjustable chart and one static source. Only the source speaks its name and the lines, once.
Read full localized units. Omit absent clauses. Examples:

- Row: “November 6. Weight 5.7 kilograms, 42nd percentile. Length 59 centimeters, 41st percentile. Head size 39 centimeters, 35th percentile.”
- Day: “Monday, November 2. Selected. Weight 12 pounds 2 ounces, 40th percentile. Length 23 inches, 39th percentile.”
- Lines: “WHO growth standards for weight by age. Reference lines from bottom to top: 25th, 50th and 75th percentiles.”

Keep previous and next day actions and “All days” in every period. Never focus individual line segments.
At AX5 stack the three choices below the date range. Stack each reading and its percentile beneath the entry date.
The source moves below the chart if it finds no room inside. Scroll above the timer. Read the shared-log notice before either picker.
Thin ticks before they collide. Keep 44 pt targets and visible labels for Voice Control.
Check both palettes with Increase Contrast, VoiceOver, Switch Control and AX5 on device, including removal and a day without readings.

## F. Which files and credit? (§§10, 14)

[Factory decision on #884](https://github.com/changelog-app/changelog/issues/884#issuecomment-8204256689):
use the [CDC data files](https://www.cdc.gov/growthcharts/who-data-files.htm) under the [CDC terms](https://www.cdc.gov/other/agencymaterials.html).
Ship one file, [`who-by-day.csv`](../growth-tables/README.md), one row per day, values unchanged. Put this notice in About,
in body size, and beside the file in the repository:

> Growth percentiles use the WHO growth standards for weight, length and head circumference by age, birth to 24 months. Source: Centers for Disease Control and Prevention (CDC).
> The values appear here unchanged. The [original file](https://www.cdc.gov/growth-chart-training/hcp/computer-programs/sas-who.html) is available free of charge on the CDC website.
> Using it here does not imply endorsement by CDC, ATSDR, HHS or the United States Government.

## Rejected

- Pairs (round 1, variant 1): the owner requested All time, one source key, only the age sentence and drawers that save on close.
- Ledger (round 1, variant 2): putting percentiles below readings made three-measurement rows taller.
- Columns (round 1, variant 3): the split headline broke alignment with the other Trends categories.
