# Pebble addendum: nursing on both sides

**Approved design: One detail line, round 1, variant 1.**
[Factory judge’s pick](https://github.com/changelog-app/changelog/pull/777#issuecomment-8120282992)
for [#774](https://github.com/changelog-app/changelog/issues/774).
Keep [flat bands](flat-addendum.md) and [Pebble §§6, 8–11, 14–15](pebble-spec.md).

Each board reads across, then down: Timeline, Today’s last feed, Today’s
record tray after a newer bottle, Edit entry (before the [edit drawer](quick-log-addendum.md#61-edit-an-entry-882)). Synthetic examples use independent
clocks from [main run 52083493518](https://github.com/changelog-app/changelog/actions/runs/52083493518).
AX5 panels show the relevant scroll positions.

| Text size | Light | Dark |
|---|---|---|
| Default | <img src="mockups/nursing-split/line-light.png" width="320" alt="One detail line in light mode"> | <img src="mockups/nursing-split/line-dark.png" width="320" alt="One detail line in dark mode"> |
| AX5 | <img src="mockups/nursing-split/ax5-light.png" width="320" alt="Stacked side times at AX5 in light mode"> | <img src="mockups/nursing-split/ax5-dark.png" width="320" alt="Stacked side times at AX5 in dark mode"> |

## A. What stays visible? (Pebble §§9–11)

Keep “Nursing, both sides, 18min” together. Add “Left 10min,
right 8min” 4 pt below, before attribution. Use the existing subtitle style.
Keep the leading time, one filled circle and one tap target in the entries.
The Last feed banner keeps time since the feed largest, the split above the end time.
The record tray is gone ([one main screen](main-screen-addendum.md)).

## B. What counts? (Pebble §§10, 14)

Derive stretches from the saved start, switches and end on both
phones and after restore. Never rewrite old feeds. Count one feed and one
day-line mark. Keep the estimate unchanged. While running, show the current
side and keep Switch and Stop separate.

- Backfill an initially missing side from the first side chosen. A repeated
  choice of the same side starts no new stretch.
- Fold stretches shorter than 10 seconds into the preceding side, or the
  following side at the start. Join adjacent stretches on the same side.
  Keep the full elapsed time. A lone short feed stays one feed.
- Sum seconds per side before formatting. At 10 through 59 seconds show
  “under 1 min”; at 60 show “1min”. Format the total independently.
  The tray example lasts 6min 30s: 6min left, 30s right.
- Show the split only for known left and right times. Keep single-side and
  unspecified entries as they are. “Both” without switches gives no basis
  for dividing the time. Keep that label and total alone.

## C. What changes in Edit feed? (Pebble §§8, 10–11)

Show a read-only list right under the side tiles, in the [edit drawer](quick-log-addendum.md#61-edit-an-entry-882).
Use a tonal heading for total and split. List stretches oldest first:

| Start | End | Side | Duration |
|---|---|---|---|
| 9:10 AM | 9:16 AM | Left | 6min |
| 9:16 AM | 9:24 AM | Right | 8min |
| 9:24 AM | 9:28 AM | Left | 4min |

Use local times. Include seconds for sub-minute stretches and dates across
midnight. The two left stretches add to 10min. A single switch after 10min
gives the same summary but only two rows.

Keep interior switch times fixed. Moving Start to 9:09 AM adds one minute
to the first left stretch only. Changing End affects only the last stretch.
Preview totals. If a boundary would erase a qualifying stretch,
keep the split and say under that time what to change; closing then saves nothing.
Both is selected and means: keep the split. Left, Right or no side replaces it on close:
“The split will be replaced with one side.” Both brings it back. “Remove split, keep both sides”
below the list: “The split will be removed. Both sides stay.” Undo restores the split.

## D. How does the split read? (Pebble §§9, 14–15)

Use one VoiceOver stop per summary: “Nursing, both sides, 18 minutes
total. Left 10 minutes. Right 8 minutes.” Keep the screen’s time and caregiver
context. Read each stretch separately in order: “Left, 9:10 AM to 9:16 AM,
6 minutes.” Say “under 1 minute”. Siri’s last-feed answer keeps its time
and uses the same spoken summary.

Use `circle.fill` for both sides wherever Home widgets show the last nursing
side. Keep [ADR 0002](../decisions/0002-storage.md#widget-snapshot): no new
snapshot fields. Lock Screen and StandBy widgets show times only.

At accessibility sizes stack sides and move times below labels. Allow
wrapping and vertical scrolling. Keep controls at least 44 pt. Verify AX5
in both palettes and swipe through the summary and stretches with VoiceOver.
Check that switching back adds time without adding another feed.

## Rejected

- Round 1, variant 2 (Aligned sides): columns cost an extra line per feed.
- Round 1, variant 3 (Duration first): duration displaces the centered time since the last feed on Today.
