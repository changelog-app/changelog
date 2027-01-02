# Pebble addendum: around now

**Approved design: inline sentence and dashed ring.** [Factory judge, round 1, variant 1](https://github.com/changelog-app/changelog/pull/862#issuecomment-8185909441) for [#859](https://github.com/changelog-app/changelog/issues/859).
[Owner direction](https://github.com/changelog-app/changelog/issues/859#issuecomment-8184208590)
with the [72-hour correction](https://github.com/changelog-app/changelog/issues/859#issuecomment-8184215882).
Real controls and widget faces: [main run 52388083307](https://github.com/changelog-app/changelog/actions/runs/52388083307).
Synthetic journal times are independent of the simulator status bar.

## A. Where does the estimate go?

Keep the [flat row](flat-addendum.md) and the existing sentence.
Only the bold clock becomes **now**. Keep the clock glyph, disclosure and single tap to details.
On the day line, centre the estimate dashes around the solid now dot. Remove the old marker and stem.
The dot stays distinct from a logged feed. Neither lane loses space.

| Screen | Light | Dark |
|---|---|---|
| Today and day line | <img src="mockups/around-now/ring-light.png" width="220" alt="Next feed estimate: around now, with the last start below"> | <img src="mockups/around-now/ring-dark.png" width="220" alt="Dark Today with a ring on the axis"> |
| Care times and Next feed | <img src="mockups/around-now/ring-widgets-light.png" width="220" alt="Five faces with a ring or around now"> | <img src="mockups/around-now/ring-widgets-dark.png" width="220" alt="Dark widget faces with a ring or around now"> |

## B. When does each line change?

Use the estimated minute and the gap that produced it.
Example: last feed at 11:10 AM, gap 3h. Same rule for learned, fallback and fixed intervals.

| Local clock | Today | Second line |
|---|---|---|
| Through 2:09 PM | Next feed estimate: around **2:10 PM** | Existing source |
| 2:10 PM through 3:39 PM | Next feed estimate: around **now** | Existing source |
| From 3:40 PM | Next feed estimate: around **now** | No feed logged since 11:10 AM |
| Next day | Next feed estimate: around **now** | No feed logged since Jan 4 at 11:10 AM |

Use the first minute at or beyond half a gap after the estimate. Never add another gap.
Use the latest actual feed start for “since”, even if the calculation used an earlier group start.
[Name the feed](https://github.com/changelog-app/changelog/issues/859#issuecomment-8185379165): a diaper or pump may be newer.
Replace the source once. Don't add a third line. Use local clock format and add month and day outside today.

Refresh from the same result on existing minute ticks and widget timeline entries, including with the app closed.
Re-evaluate on resume, midnight and time zone changes. Recompute immediately on save, edit, deletion, Undo, sync or setting change.
Use whichever state the result warrants, even after deleting the newest feed. Keep Off, no feed and running nursing unchanged.
With the [pump reminder](pump-reminder-addendum.md#a-what-does-the-row-show) on, the feed's half shows “now” at the same minute and has no second line.
No background job, countdown, notification, advice, urgency colour or assertion about the baby ([Pebble §§1, 14, 16](pebble-spec.md)).

## C. What stays on the sheet?

Keep the original estimate and add “That time has passed.” directly underneath, even if the sheet is already open.
Keep the start, gap, evidence, source and Estimate settings link in [their existing order](feed-estimate-addendum.md).
The original clock belongs only here after the switch.

For [Pebble §16](pebble-spec.md#16-behavior-rules-that-affect-the-design), use **72 elapsed hours** back from the newest group’s first start, inclusive.
Use the whole journal, independent of [#840’s loaded days](https://github.com/changelog-app/changelog/issues/840#issuecomment-8177778952).
Keep grouping under 30 minutes, local bands and weighting from three matching gaps.
Learn from three groups a day, at least six ([owner, 2026-12-29](feed-estimate-addendum.md#c-which-numbers)).
Keep the long-gap checks: five groups a day, at least ten, and three day/evening gaps with combined median at or below the existing cutoff.
Keep fallback and fixed anchors. Publish the same estimate to widgets.

Use “72 hours” everywhere the period appears, including spoken copy, chart keys, counts,
[fallback reasons](estimate-fallbacks-addendum.md) and Settings: “Estimates the next feed from the last 72 hours of feed logs.”

## D. What fits on widgets?

Keep the elapsed time since the last feed. No extra “since” row.
Before the estimate keep [Home](widgets-addendum.md) and [Lock Screen §4](lock-screen-addendum.md#4-next-feed-estimate) unchanged.
After the switch replace their past-clock and fixed-marker rules:

- Today’s line only, [Care times](care-times-addendum.md) Small, Medium, Large and rectangular: follow now, even after the original time leaves the window.
  Keep the existing estimate stroke and now dot. Use outer ring diameters of 20, 12, 17, 21 and 10 pt respectively.
  At a day edge reserve the radius inside the plot. Keep nearby event marks, grouping and tap targets intact.
- Medium and Large foot: “Next feed estimate: around now”. Small and rectangular Care times use the marker alone.
  Speak “Next feed estimate: around now” even on marker-only faces.
- Rectangular Next feed: keep elapsed time first and the dashed glyph second. Before the switch show and speak the clock without “around”.
  Then use the 16 pt status “around now” in the same slot. Speak “Estimated feed around now.”
- Keep system tint, contrast, redaction, Practice and unavailable states. No new snapshot fields.
  Keep Lock Screen and StandBy times-only ([ADR 0002](../decisions/0002-storage.md#widget-snapshot)).

## E. Fit and access

Follow [Today §E](main-screen-addendum.md#e-fit-and-access) and [Pebble §§6, 8, 15](pebble-spec.md).
At 375 × 667 pt, default text, reserve 70 pt between the mini banner and strip for the 16/21 title and 13/17 detail.
Use 84 pt for the diaper and two 66 pt action rows. Leave history below the fold. Keep 44 pt targets.
Growth stays off by default; when enabled, let the [fifth action](https://github.com/changelog-app/changelog/issues/839#issuecomment-8177692404) scroll.
Keep [amount correction](timeline-amount-addendum.md) in history.

At AX5 put full-width actions before Last feed, Last diaper and the estimate.
Give the copy the full reading width below the glyphs. Wrap without shrinking. Keep the clock and suffix together.
VoiceOver reads title then visible detail as one button, with full dates and units. Keep “Shows estimate details”.
Preserve focus and reading position. No automatic announcement or motion at either boundary.

## Rejected

- Variant 2: right-aligning “around now” splits the sentence and puts the marker in the feed lane.
- Variant 3: leading with “Around now” changes the reading order, and brackets lose the familiar dashed circle.
