# Pebble addendum: next feed estimate

Approved design: **pending**. Round 2 draft for [#528](https://github.com/changelog-app/changelog/issues/528#issuecomment-7908928980).
No change to shipped behavior or estimate math. References: [Pebble](pebble-spec.md)
§§1, 10–11, 14–16 and [FeedEstimate.swift](../../Packages/Core/Sources/Core/FeedEstimate.swift).

## A. How much detail?

**Recommend 1.** Compare two typical gaps. The 15-minute difference explains
why the estimate moved earlier. No need to scan individual feeds.

<img src="mockups/feed-estimate/r2/compare-light.png" width="190" alt="Overall and daytime gaps, light"> <img src="mockups/feed-estimate/r2/compare-night.png" width="190" alt="Overall and daytime gaps, night">

1. Whole card opens the sheet. Trailing chevron in spare space. Two bars
   share a zero baseline and scale to the longer median. Label both with
   count and duration. Say shorter, longer or the same, as measured.
2. Whole card opens the sheet with “Details ›” beside the basis.
   Show each gap oldest first, with a duration above each bar. Underline
   and label each run matching the last start’s time of day. Scroll long
   strips horizontally, newest visible first. More evidence, more scanning.

<img src="mockups/feed-estimate/r2/history-light.png" width="190" alt="Seven gaps with three daytime starts marked, light"> <img src="mockups/feed-estimate/r2/history-night.png" width="190" alt="Seven gaps with three daytime starts marked, night">

Both open over the dimmed Last feed card. Keep the inline Today or Tonight
title between Settings and Log. Match entry sheets: content-height detent,
grabber, leading Close (×), centered inline title and night top edge.
On Today, keep the dashed
box, clock, position and line count (§10). If the cue would force a wrap,
replace the clock with a chevron. Never truncate the basis. One button,
44 pt minimum. No countdown, alert, color change or advice.

## B. Where do settings and running feeds go?

**Recommend keeping Off direct and nursing hidden** (§11). A detour adds
a tap to turn estimates on. A running feed has no estimate to explain.
For other states, replace §11’s noninteractive box with the sheet above.
“Estimate settings” dismisses it and opens Settings at Next feed estimate.
Close or swipe down returns to the card. Keep Today’s Settings gear.

Both charts share these fallback screens. Show what counted, why Automatic
couldn't use recent gaps and where the interval came from. Never imply that
six feeds guarantee a learned estimate. No progress target.

<img src="mockups/feed-estimate/r2/sparse-light.png" width="190" alt="Four feeds, last fixed interval of 2h 30min"> <img src="mockups/feed-estimate/r2/sparse-night.png" width="190" alt="Four feeds at night"> <img src="mockups/feed-estimate/r2/long-light.png" width="190" alt="Long gaps, default 3h"> <img src="mockups/feed-estimate/r2/long-night.png" width="190" alt="Long gaps at night">

| State | Today and sheet content |
|---|---|
| Learned, at least 3 matching gaps | Keep “Based on recent feeds.” Show both medians and the weighted interval as pictured. |
| Learned, fewer than 3 matching gaps | Show overall only. “Only 2 gaps started in the evening. We used the typical gap across all 7 feeds.” Use actual counts. Omit the band comparison and strip marks. |
| Learning, fewer than 6 groups | Show counted starts in order, with day labels across midnight. “Automatic needs at least 6 feeds in 48 hours to estimate a gap from recent feeds.” No median. |
| Learning, long gaps | Show count, typical gap and the threshold for extra checks. Explain the first failed check from C. No learned interval. |
| Fixed | “Your setting adds 2h 30min to the last feed start.” Show start, interval and result only. |
| No feed | Keep “Next feed estimate: after the first feed”. Sheet: “There’s no feed start to count from yet.” Show Automatic or the fixed interval. No example time or empty chart. |
| Off | “Next feed estimate is off. Turn it on in Settings.” Tap opens Settings directly, focus on the toggle. |
| Nursing running | Hide even when Off. No timer shortcut. Dismiss open details if nursing starts. Re-evaluate when it ends. |

## C. Which numbers?

**Recommend one shared result** (§16). Refresh card and sheet together on
edits, sync, settings or clock changes. Use local times and actual durations.
Keep full precision for calculation. Round only for display. Use “around”
even when the time has passed. Show the day when the date changes.
Use compact durations on the card and sheet: `30min`, `2h`, `2h 30min`.
Keep number and unit together. Speak hours and minutes in full.

- Automatic counts bottle and finished nursing starts through now. Group
  starts less than 30 minutes from the group’s first. Count groups within
  48 hours of the newest group’s first start, inclusive. Explain any merge:
  “Two starts less than 30 minutes apart counted as one feed.”
- Learning adds the fallback to the latest **raw** start. Use the actual
  Automatic interval. Say “your last fixed interval” when a prior choice
  is known, “the default 3h” for a fresh install, otherwise “the fallback
  interval”. Never infer the source from the duration alone.
  Fixed uses the latest feed start without grouping. Learned adds the
  interval to the newest group’s **first** start. Label that time “Group
  start” when the two differ.
- Measure between first starts. Median means the middle gap by length,
  averaging the middle pair for an even count. Match the newest group’s
  local band to each gap’s **start**: day 06:00–17:00, evening 17:00–21:00,
  overnight 21:00–06:00. End excluded. Name the band, even across midnight.
- If overall median exceeds 1.5 times fallback, learning continues unless
  all three checks pass. Show the first failure with actual counts or times:
  “We counted 8 feeds. Long gaps need 10 for an estimate from recent feeds.”
  Or “Only 2 gaps started outside overnight hours. We need 3.”
  Or “Even outside overnight hours, the typical gap was above 4h 30min.”
  Passing leaves all gaps in the calculation.

Synthetic example, gaps in minutes: 170, 160, 150, 140, 120, 125, 130.
Last three start at 6:55 AM, 8:55 AM and 11:00 AM.
Overall 140, daytime 125. `(140 + 2 × 125) / 3 = 130`.
1:10 PM plus 130 minutes gives around 3:20 PM.

## D. Reading and verification

**Recommend sentences instead of chart navigation** (§15). SwiftUI on iOS 27:
combine Today’s lines, hide decorative marks, hint “Shows estimate details”.
Focus the sheet heading, then read the result and reason once:
“Next feed estimate: around 3:20 PM. The last feed started at 1:10 PM.
Across 8 feeds the typical gap was 2 hours 20 minutes. For 3 daytime gaps
it was 2 hours 5 minutes. Daytime counts twice, giving 2 hours 10 minutes.”
For 2, offer the individual durations in order after the summary.
For learning, read the reason instead: “We counted 4 feeds in 48 hours.
Automatic needs at least 6. We used your last fixed interval of 2 hours
30 minutes.” Keep Close and Estimate settings separate. Restore focus on dismissal.

At accessibility sizes expand to a scrolling full sheet. Stack labels and
values; replace the strip with a list. Keep text independent of color.
Before shipping, check each state in light and night with synthetic data,
including VoiceOver order, AX5, Increase Contrast and a nursing start during review.
