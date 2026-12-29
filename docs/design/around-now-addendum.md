# Pebble addendum: around now

**Approved design: pending.** [#859](https://github.com/changelog-app/changelog/issues/859), round 1 draft.
[Owner direction](https://github.com/changelog-app/changelog/issues/859#issuecomment-8184208590)
with the [72-hour correction](https://github.com/changelog-app/changelog/issues/859#issuecomment-8184215882).
Real controls, sheet and widget faces: [main run 52388083307](https://github.com/changelog-app/changelog/actions/runs/52388083307).
Synthetic journal times are independent of the simulator status bar.

## A. Where does the estimate go?

Recommend 1. Keep the [flat row](flat-addendum.md) and the sentence people already read.
Only the bold clock becomes **now**. Keep the clock glyph, disclosure and single tap to details.
On the day line, centre the estimate dashes around the solid now dot. Remove the old marker and stem.
The dot stays distinct from a logged feed. Neither lane loses space.

| Direction | Today and day line | Care times and Next feed |
|---|---|---|
| 1. Inline sentence, dashed ring | <img src="mockups/around-now/r1/ring-light.png" width="160" alt="Next feed estimate: around now, with the last start below"> <img src="mockups/around-now/r1/ring-dark.png" width="160" alt="Dark Today with a ring on the axis"> | <img src="mockups/around-now/r1/ring-widgets-light.png" width="160" alt="Five faces with a ring or around now"> <img src="mockups/around-now/r1/ring-widgets-dark.png" width="160" alt="Dark widget faces with a ring or around now"> |
| 2. Trailing value, marker above the dot | <img src="mockups/around-now/r1/stem-light.png" width="160" alt="Value aligned with the disclosure"> <img src="mockups/around-now/r1/stem-dark.png" width="160" alt="Dark Today with a dashed stem"> | <img src="mockups/around-now/r1/stem-widgets-light.png" width="160" alt="Marker in the feed lane"> <img src="mockups/around-now/r1/stem-widgets-dark.png" width="160" alt="Dark faces with the marker above now"> |
| 3. Value first, dashed brackets | <img src="mockups/around-now/r1/lead-light.png" width="160" alt="Around now before the label"> <img src="mockups/around-now/r1/lead-dark.png" width="160" alt="Dark Today with brackets at now"> | <img src="mockups/around-now/r1/lead-widgets-light.png" width="160" alt="Open arcs beside the dot"> <img src="mockups/around-now/r1/lead-widgets-dark.png" width="160" alt="Dark faces with brackets"> |

## B. When does each line change?

Recommend two minute boundaries, using the existing estimate and the gap that produced it.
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
No background job, countdown, notification, advice, urgency colour or assertion about the baby ([Pebble §§1, 14, 16](pebble-spec.md)).

| At the estimate | Earlier date, newer diaper |
|---|---|
| <img src="mockups/around-now/r1/now-light.png" width="185" alt="Noon, three-hour fallback still visible"> <img src="mockups/around-now/r1/now-dark.png" width="185" alt="Dark noon state"> | <img src="mockups/around-now/r1/yesterday-light.png" width="185" alt="No feed logged since Jan 4 at 9:00 PM"> <img src="mockups/around-now/r1/yesterday-dark.png" width="185" alt="Dark earlier-date state"> |

## C. What stays on the sheet?

Recommend keeping the original hero and adding “That time has passed.” directly underneath, including on an open sheet.
Keep the start, gap, evidence, source and Estimate settings link in [their existing order](feed-estimate-addendum.md).
The original clock belongs only here after the switch.

<img src="mockups/around-now/r1/details-light.png" width="220" alt="Around 3:20 PM. That time has passed. Start: 1:10 PM + 2h 10min."> <img src="mockups/around-now/r1/details-dark.png" width="220" alt="Seven gaps over 72 hours in dark mode">

For [Pebble §16](pebble-spec.md#16-behavior-rules-that-affect-the-design), use **72 elapsed hours** back from the newest group’s first start, inclusive.
Use the whole journal, independent of [#840’s loaded days](https://github.com/changelog-app/changelog/issues/840#issuecomment-8177778952).
Keep grouping under 30 minutes, six groups minimum, local bands and weighting from three matching gaps.
Keep the long-gap checks: ten groups and three day/evening gaps with combined median at or below the existing cutoff.
Keep fallback and fixed anchors. Publish the same estimate to widgets.

Use “72 hours” everywhere the period appears, including spoken copy, chart keys, counts,
[fallback reasons](estimate-fallbacks-addendum.md) and Settings: “Estimates the next feed from the last 72 hours of feed logs.”

## D. What fits on widgets?

Recommend using the existing elapsed time as the widget’s last-feed context. No extra “since” row.
Before the estimate keep [Home](widgets-addendum.md) and [Lock Screen §4](lock-screen-addendum.md#4-next-feed-estimate) unchanged.
After the switch replace their past-clock and fixed-marker rules:

- Today’s line only, [Care times](care-times-addendum.md) Small, Medium, Large and rectangular: follow now, even after the original time leaves the window.
  Keep the existing estimate stroke and now dot. For direction 1 use outer diameters 20, 12, 17, 21 and 10 pt respectively.
  At a day edge reserve the radius inside the plot. Keep nearby event marks, grouping and tap targets intact.
- Medium and Large foot: “Next feed estimate: around now”. Small and rectangular Care times use the marker alone.
  Speak “Next feed estimate: around now” even on marker-only faces.
- Rectangular Next feed: keep elapsed time first and the dashed glyph second. Before the switch show and speak the clock without “around”.
  Then use the 16 pt status “around now” in the same slot. Speak “Estimated feed around now.”
- Keep system tint, contrast, redaction, Practice and unavailable states. No new snapshot fields.
  Keep Lock Screen and StandBy times-only ([ADR 0002](../decisions/0002-storage.md#widget-snapshot)).

## E. Fit and access

Recommend preserving [Today §E](main-screen-addendum.md#e-fit-and-access) and [Pebble §§6, 8, 15](pebble-spec.md).
At 375 × 667 pt, default text, reserve 70 pt between the mini banner and strip for the 16/21 title and 13/17 detail.
Use 84 pt for the diaper and two 66 pt action rows. Leave history below the fold. Keep 44 pt targets.
Growth stays off by default; when enabled, let the [fifth action](https://github.com/changelog-app/changelog/issues/839#issuecomment-8177692404) scroll.
Keep [amount correction](timeline-amount-addendum.md) in history.

At AX5 the full-width actions come first. These views scroll past them and Last feed.
Give the copy the full reading width below the glyphs. Wrap without shrinking. Keep the clock and suffix together.
VoiceOver reads title then visible detail as one button, with full dates and units. Keep “Shows estimate details”.
Preserve focus and reading position. No automatic announcement or motion at either boundary.

| AX5 at the estimate | AX5 with date |
|---|---|
| <img src="mockups/around-now/r1/now-ax5-light.png" width="185" alt="Large text with fallback source"> <img src="mockups/around-now/r1/now-ax5-dark.png" width="185" alt="Dark large text with fallback"> | <img src="mockups/around-now/r1/since-ax5-light.png" width="185" alt="Large text with January 4 and time"> <img src="mockups/around-now/r1/since-ax5-dark.png" width="185" alt="Dark large text with earlier date"> |
