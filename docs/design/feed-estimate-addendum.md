# Pebble addendum: next feed estimate

[Owner approval, 2026-12-21: round 2, variant 2](https://github.com/changelog-app/changelog/issues/528#issuecomment-7910063179).
Today shows these details. The estimate math stays in [Pebble](pebble-spec.md)
§§1, 10–11, 14–16 and [FeedEstimate.swift](../../Packages/Core/Sources/Core/FeedEstimate.swift).

With the [pump reminder](pump-reminder-addendum.md) on (not built yet), the feed takes the left half of the row, without source line or
chevron, and the Off state leaves the row to the pump. Sheet, math and the rest stay as below.

## A. See each gap in order

On Today, show “Details ›” beside the basis. Tap anywhere on the card
to open the sheet. The cue belongs only on the closed card:

> Next feed estimate: around **3:20 PM**<br>
> Based on recent feeds. **Details ›**

For learned estimates, show gaps oldest first, with a duration
above each bar. Underline and label each run matching the last start’s time
of day when that band affects the estimate. Scroll long strips horizontally,
with the newest gap initially visible.

The open sheet shows seven gaps between eight feeds. The last three
form one continuous run, so one “Daytime” underline spans all three.
The two medians explain the weighting in words, not as a second chart.

<img src="mockups/feed-estimate/history-light.png" width="190" alt="Seven gaps with three daytime starts marked, light"> <img src="mockups/feed-estimate/history-night.png" width="190" alt="Seven gaps with three daytime starts marked, night">

Open over the dimmed Last feed card. Keep the inline Today or Tonight
title between Settings and Log. Match entry sheets: content-height detent,
grabber, leading Close (×) and centered inline title.
On Today, keep the dashed box, clock, position and line count (§10).
If the cue would force a wrap, replace the clock with a chevron.
Never truncate the basis. One button,
44 pt minimum. No countdown, alert, color change or advice.

## B. Where do settings and running feeds go?

Keep Off linked directly to Settings and hide the card during nursing (§11).
For other states, replace §11’s noninteractive box with the sheet above.
“Estimate settings” dismisses it and opens the Settings tab at Next feed estimate, focus on the switch.
Close or swipe down returns to the card.
Keep the sheet open and its content shown when text size changes or the app
goes inactive.
Close it when nursing starts, the estimate turns off, or the journal is erased.

For fallback estimates, show what counted, why Automatic
couldn't use recent gaps and where the interval came from. Never imply that
six feeds guarantee a learned estimate. No progress target.

<img src="mockups/feed-estimate/long-light.png" width="190" alt="Long gaps, default 3h, light"> <img src="mockups/feed-estimate/long-night.png" width="190" alt="Long gaps, default 3h, night">

The approved [Pebble](mockups/pebble.css) light and night mockups show the
learned and long-gap sheets. The table specifies all other states in text.

| State | Today and sheet content |
|---|---|
| Learned, at least 3 matching gaps | Keep “Based on recent feeds.” First paragraph: “The typical gap was 2h 20min overall and 2h 5min for daytime starts.” Second: “The last feed started in the daytime, so we count the daytime median twice and the overall median once.” |
| Learned, fewer than 3 matching gaps | First paragraph: “Only 2 gaps started in the evening.” Second: “We used the typical gap of 2h 20min across all 7 feeds.” Use actual counts and gaps. Omit the band comparison and strip marks. |
| Learning, too few groups | Show counted starts in order, with day labels across midnight. “Automatic needs at least 6 feeds in 72 hours to estimate a gap from recent feeds.” Name the number that applies (C). No median. |
| Learning, long gaps | Show count, typical gap and the threshold for extra checks. Explain the first failed check from C. No learned interval. |
| Time passed | Card: “around **now**”; half a gap later the second line is “No feed logged since 3:20 AM”. Sheet keeps the original time and adds “That time has passed.” Rules: [around-now addendum](around-now-addendum.md). |
| Fixed | “Your setting adds 2h 30min to the last feed start.” Show start, interval and result only. |
| No feed | Keep “Next feed estimate: after the first feed”. Sheet: “There’s no feed start to count from yet.” Show Automatic or the fixed interval. No example time or empty chart. |
| Off | “Next feed estimate is off. Turn it on in Settings.” Tap opens Settings directly, focus on the toggle. |
| Nursing running | Hide even when Off. No timer shortcut. Dismiss open details if nursing starts. Re-evaluate when it ends. |

## C. Which numbers?

Use one shared result (§16). Refresh card and sheet together on
edits, sync, settings or clock changes. Use local times and actual durations.
Keep full precision for calculation. Round only for display. Use “around”
even when the time has passed: “around now” on the card, original time in the hero.
Card and hero: no date.
Counted starts and start lines: show a date only outside today, without a year.
Use “Dec 14 at 11:30 PM” on the start line. Speak “December 14 at 11:30 PM.”
Use compact durations on the card and sheet: `30min`, `2h`, `2h 30min`.
Keep number and unit together. Speak hours and minutes in full.

- Automatic counts bottle and finished nursing starts through now. Group
  starts less than 30 minutes from the group’s first. Count groups within
  72 hours of the newest group’s first start, inclusive. Add any merge
  explanation to paragraph one: “Two starts less than 30 minutes apart
  counted as one feed.”
- Automatic needs three groups a day, at least 6: `max(6, ceil(3 × days))`, `days` from the
  first counted group to the newest. Three full days need 9. Owner, 2026-12-29: a longer look-back
  must not learn from a log with many missing feeds.
- Learning adds the fallback to the latest **raw** start. Use the actual
  Automatic interval. Use the reason in paragraph one and the source in
  paragraph two. Say “your last fixed interval” only after an explicit pick.
  Track the pick on this device only. Say “the default 3h” before any
  setting change; otherwise say “the fallback interval” if no pick is known.
  Record the interval when leaving Fixed. Preserve older Automatic intervals for the math
  without treating them as picks.
  Fixed uses the latest feed start without grouping. Learned adds the
  interval to the newest group’s **first** start. Label that time “Group
  start” when the two differ.
- Measure between first starts. Median means the middle gap by length,
  averaging the middle pair for an even count. Match the newest group’s
  local band to each gap’s **start**: day 06:00–17:00, evening 17:00–21:00,
  overnight 21:00–06:00. End excluded. Name the band, even across midnight.
- If overall median exceeds 1.5 times fallback, learning continues unless
  all three checks pass. The first needs `max(10, ceil(5 × days))` groups.
  Show the first failure with actual counts or times:
  “We counted 8 feeds. Long gaps need 10 for an estimate from recent feeds.”
  Or “Only 2 gaps started outside overnight hours. We need 3.”
  Or “Even outside overnight hours, the typical gap was above 4h 30min.”
  Passing leaves all gaps in the calculation.

Synthetic example, oldest first. Labels above the bars read `2:50`, `2:40`,
`2:30`, `2:20`, `2:00`, `2:05`, `2:10` (hours:minutes).
In minutes: 170, 160, 150, 140, 120, 125, 130.
Last three start at 6:55 AM, 8:55 AM and 11:00 AM.
Overall 140, daytime 125. `(140 + 2 × 125) / 3 = 130`.
1:10 PM plus 130 minutes gives around 3:20 PM.

## D. Reading and verification

Use sentences for VoiceOver (§15). Combine Today’s lines and hide decorative
marks. Hint “Shows estimate details” for the sheet and “Opens Settings” for Off.
Focus the sheet heading, then read the result and reason once:
“Around 3:20 PM. The last feed started at 1:10 PM.
The typical gap was 2 hours 20 minutes overall and 2 hours 5 minutes for
daytime starts. The last feed started in the daytime, so we count the
daytime median twice and the overall median once.”
Offer individual durations in order after the learned summary.
For learning, read the two explanation paragraphs:
“Automatic needs at least 6 feeds in 72 hours to estimate a gap from recent feeds.
For now, it adds your last fixed interval of 2 hours 30 minutes to the latest feed start.”
Keep Close and Estimate settings separate. Restore focus on dismissal.

At accessibility sizes expand to a scrolling full sheet. Stack labels and
values; replace the strip with a list. Keep text independent of color.
Before shipping, check each state in light and dark with synthetic data,
including VoiceOver order, AX5, Increase Contrast and a nursing start during review.
With details open, switch from standard to accessibility text size, then
leave and return to the app. Check that details stay open and read as two
paragraphs in Automatic.

## Rejected

- Round 1: the toolbar and sheet differed from Today, durations used spaced units and neither preview explained fallback.
- Round 2, variant 1: two median bars hid the individual gaps and their order.
