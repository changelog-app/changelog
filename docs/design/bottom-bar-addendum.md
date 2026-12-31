# Pebble addendum: bottom bar

**Approved design: pending.** Round 1 draft for [#946](https://github.com/changelog-app/changelog/issues/946).
[Owner brief](https://github.com/changelog-app/changelog/issues/946#issuecomment-8255705766).
Recommendation: **2, fixed +**. Note takes two taps at any depth. The grid keeps its width.

| Today | Main | Fit and access |
|---|---|---|
| 1. More, then + | [Light](mockups/bottom-bar/r1/handoff-main-light.png) · [Dark](mockups/bottom-bar/r1/handoff-main-dark.png) | [Light](mockups/bottom-bar/r1/handoff-cases-light.png) · [Dark](mockups/bottom-bar/r1/handoff-cases-dark.png) |
| 2. Fixed + | [Light](mockups/bottom-bar/r1/fixed-main-light.png) · [Dark](mockups/bottom-bar/r1/fixed-main-dark.png) | [Light](mockups/bottom-bar/r1/fixed-cases-light.png) · [Dark](mockups/bottom-bar/r1/fixed-cases-dark.png) |
| 3. Shortcuts follow | [Light](mockups/bottom-bar/r1/carry-main-light.png) · [Dark](mockups/bottom-bar/r1/carry-main-dark.png) | [Light](mockups/bottom-bar/r1/carry-cases-light.png) · [Dark](mockups/bottom-bar/r1/carry-cases-dark.png) |

Read across, then down. [Main captures](https://github.com/changelog-app/changelog/actions/runs/52867055003), synthetic logs, independent clocks.
The boards join native bar, selection, gear and + crops. Use system glass in the app.

- Main, iPhone 18 Pro (402 × 874 pt): Today at rest and in history, nursing and Trends, Settings and five buttons.
- Fit: 375 × 667 pt at rest, with five buttons, then nursing. Back at Pro size: empty with Growth off,
  offline, Settings while nursing, AX5 offline while nursing, Log open. In 3 the picker opens from history.

## A. When does + appear? ([Pebble §§10–11](pebble-spec.md#10-screens))

Recommend 2. All three keep [Quick log §6](quick-log-addendum.md#6--to-log-anything-d10) and change D10's placement.
Today opens Log: Bottle, Diaper, Nursing, Pump, Growth and Note, regardless of which buttons show.
Keep past entries, draft notes and running-session rules. An empty log needs no scroll.

1. **More, then +.** Give More the trailing column of the strip. More opens Log, then choose Note or Growth.
   Anchor More to the last row so it leaves last. As soon as its target loses full clearance, + takes over.
   Reverse only when More fits again. This costs key width.
2. **Fixed +.** Keep + beside the tabs from launch through history. Tap + then Note or Growth.
   No handoff or second picker target. The bar takes more width at rest.
3. **Shortcuts follow.** Put Note and hidden Growth directly under the keys. With Growth on, leave Note alone.
   For other hidden kinds add More for the full picker. On the first upward scroll, show + immediately.
   Once the grid leaves, pin one compact row of configured keys above the bar. Keep their order and radial actions.
   Retire the row when the grid returns; retire + at rest. This costs a row of history.
   If labels, feedback or nursing controls need that room, drop the compact row and keep +.

For 1 and 3 use fixed + whenever the complete at-rest actions cannot fit, including AX sizes.
Keep one accessible route through transitions. Never move a pressed, focused or radial target under a finger.

## B. What replaces the toolbar? ([Pebble §§8–11](pebble-spec.md#8-spacing-and-sizes))

Recommend no title row on any root. The selected tab names the page. Keep Today/Tonight as the spoken heading.
Start the summary, Trends categories or Account and sharing at the safe area. Keep child navigation and sheet controls.

Use native tabs in order: Today, Trends, Settings. Place a separate round system + to their right with a gap.
No selection, tab role or search behavior for +. Trends always opens Add measurement, even on Feeding.
Settings has neither + nor Done. Keep tab selection independent of the presented sheet.

Preserve [one list](main-screen-addendum.md) and [Bands](flat-addendum.md).
Lay out the footer, log strip, estimate and summary first. Center [six hours](first-screen-addendum.md) in the remainder.
Five keys: show the small plot with 88 pt free, including 12 pt above and below. Otherwise omit it.
Keep the first day's line when the top plot is absent. Never squeeze type or add a scroll just for the plot.
Keep the keys against the 8 pt day edge above the footer. First drag reveals days without a jump.
Flash the indicator after one visible screen, hide it back at the top. Reselect Today to return to the top.

## C. What stays reachable? ([Pebble §§11, 15–16](pebble-spec.md#11-components))

Recommend one pinned nursing accessory on all three tabs, including Settings destinations.
Move Switch out of the summary and Stop out of the grid. Keep elapsed time, side and start in the summary.
Hide the estimate. Show each action once, even with Nursing hidden. Keep Stop at tap time, failure recovery and Undo.
Disable bar minimization. Reserve height above the bar; never overlay a row, + or the last scroll target.

Keep the [shared-log offline rule](pebble-spec.md#offline-button). Pin `icloud.slash` and Offline in Today's footer,
above nursing when present. Tap to open Settings › Caregivers. Clear after successful sync.
Keep feedback above pinned controls. Scroll content clear of the entire footer. Healthy sync takes no space.

## D. Where does a return land? ([Pebble §§10, 16](pebble-spec.md#16-behavior-rules-that-affect-the-design))

Recommend one retained navigation path per tab. Ordinary switches preserve Settings depth and scroll,
Trends category and period, and Today's anchor. Explicit links select their destination, not a stale child.
Route widget, Siri, message and introduction requests through the same Settings root, Account or Caregivers path.
Back returns through Settings. Keep existing Today, entry and timer links.

After #934, #937, #941 and #942 the roots look unchanged. Keep #938 sharing status and #939 recovery
inside the existing pages per [ADR 0028](../decisions/0028-encrypted-shared-logs.md).
Keep Scan a code and Show a code for a new iPhone there. Neither belongs in Log.

## E. Access checks ([Pebble §15](pebble-spec.md#15-accessibility))

Recommend native SwiftUI tabs and buttons with 44 pt minimum targets. Verify VoiceOver reads Today, Trends,
Settings, then Log or Add measurement when present. Only the active tab announces selection.
Keep “Offline, newer entries may be missing” and “Opens Caregivers”. Return focus to the opener on dismissal.
Keep visible names for Voice Control, plus “Plus” for +. Check Switch Control reaches each action once.

At AX5 stack Stop nursing and Switch to right or left. Wrap the full label. Keep both above the tabs without scrolling.
Let log rows scroll. Use Large Content Viewer for tabs and +. Test the smallest phone with offline, nursing and feedback
together, in both appearances. Check Increase Contrast, Reduce Transparency and Reduce Motion without relying on animation.
