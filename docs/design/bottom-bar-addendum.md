# Pebble addendum: bottom bar

**Approved design: fixed +, round 1, variant 2.**
[Owner approval on #946](https://github.com/changelog-app/changelog/issues/946#issuecomment-8264131114).
[Owner corrections](https://github.com/changelog-app/changelog/issues/946#issuecomment-8264141491) override the boards:
keep the tabs fixed on Settings, keep the six-hour line the same size while nursing and fade scrolling entries below the status bar.

| Board | Light | Dark |
|---|---|---|
| Main | <img src="mockups/bottom-bar/fixed-main-light.png" width="300" alt="Today, Trends and Settings in light mode"> | <img src="mockups/bottom-bar/fixed-main-dark.png" width="300" alt="Today, Trends and Settings in dark mode"> |
| Fit and access | <img src="mockups/bottom-bar/fixed-cases-light.png" width="300" alt="Small phone, empty log, offline, nursing, AX5 and Log in light mode"> | <img src="mockups/bottom-bar/fixed-cases-dark.png" width="300" alt="Small phone, empty log, offline, nursing, AX5 and Log in dark mode"> |

**Built ([#986](https://github.com/changelog-app/changelog/issues/986)):** Apple's tab bar, + as its prominent tab. Replaces the own bar from #946. Size, glass,
selection and large text come from the system; only the tint is ours. The boards show the old bar. No bottom accessory: it changes the bar's width.
UIKit's `UITabBarController`, not SwiftUI's `Tab`: that one drops the names of + after each update. Code: `App/MainTabs.swift`.

Read across, then down. [Main captures](https://github.com/changelog-app/changelog/actions/runs/52867055003), synthetic logs, independent clocks.
The boards join native bar, selection, gear and + crops. Use system glass in the app.

- Main, iPhone 18 Pro (402 × 874 pt): Today at rest and in history, nursing and Trends, Settings and five buttons.
- Fit: 375 × 667 pt at rest, with five buttons, then nursing. Back at Pro size: empty with Growth off,
  offline, Settings while nursing, AX5 offline while nursing, Log open.

## A. When does + appear? ([Pebble §§10–11](pebble-spec.md#10-screens))

Keep + beside the tabs at every scroll depth on all three tabs, also behind Settings. This replaces D10's toolbar placement
in [Quick log §6](quick-log-addendum.md#6--to-log-anything-d10).
On Today and Settings, + opens Log: Bottle, Diaper, Nursing, Pump, Growth and Note, regardless of which buttons show.
Keep past entries, draft notes and running-session rules. An empty log needs no scroll.
Tap + then Note or Growth. Never move a pressed, focused or radial target under a finger.

## B. What replaces the toolbar? ([Pebble §§8–11](pebble-spec.md#8-spacing-and-sizes))

Remove the title row and toolbar buttons from all three roots. The selected tab names the page.
Start the summary, Trends categories or Account and sharing at the safe area. Keep child navigation and sheet controls.
In light and dark, fade scrolling entries out softly before they reach the status bar clock.

Use native tabs in order: Today, Trends, Settings. The system sets + apart to their right.
+ is a button: never selected, no page, no search. Trends always opens Add measurement, even on Feeding.
Settings has no Done. Its + opens Log and leaves the open page alone. A link may change the page under Log; Log and its input stay.
All three tabs stay in the same positions on every page. Presenting a sheet never changes the selected tab.

Preserve [one list](main-screen-addendum.md) and [Bands](flat-addendum.md).
Lay out the footer, log strip, estimate and summary first. Center [six hours](first-screen-addendum.md) in the remainder.
Starting or stopping nursing never changes the line or icon sizes. Use the configured button rows for sizing.
Five keys: show the small plot with 88 pt free, including 12 pt above and below. Otherwise omit it.
Keep the first day's line when the top plot is absent. Never squeeze type or add a scroll just for the plot.
Keep the keys against the 8 pt day edge above the footer. First drag reveals days without a jump.
Flash the indicator after one visible screen, hide it back at the top. Reselect Today to return to the top.

## C. What stays reachable? ([Pebble §§11, 15–16](pebble-spec.md#11-components))

Pin Stop nursing and Switch together just above the bar on all three tabs, including Today at rest and Settings destinations.
Move Switch out of the summary and Stop out of the grid. Keep elapsed time, side and start in the summary.
Hide the estimate. Show each action once, even with Nursing hidden. Keep Stop at tap time, failure recovery and Undo.
Disable bar minimization. Reserve height above the bar; never overlay a row, + or the last scroll target.

Keep the [shared-log offline rule](pebble-spec.md#offline-button). Pin `icloud.slash` and Offline in Today's footer,
above nursing when present. Tap to open Settings › Caregivers. Clear after successful sync.
Keep feedback above pinned controls. Scroll content clear of the entire footer. Healthy sync takes no space.
Settings and pages behind it: failed saves with Retry and Discard stand there too, at every text size.
In large text they take at most three quarters of the free height and scroll inside.

## D. Where does a return land? ([Pebble §§10, 16](pebble-spec.md#16-behavior-rules-that-affect-the-design))

Retain one navigation path per tab. Ordinary switches preserve Settings depth and scroll,
Trends category and period, and Today's anchor. Explicit links select their destination, not a stale child.
Route widget, Siri, message and introduction requests through the same Settings root, Account or Caregivers path.
Back returns through Settings. Keep existing Today, entry and timer links.

After #934, #937, #941 and #942 the roots look unchanged. Keep #938 sharing status and #939 recovery
inside the existing pages per [ADR 0028](../decisions/0028-encrypted-shared-logs.md).
Keep Scan a code and Show a code for a new iPhone there. Neither belongs in Log.

## E. Access checks ([Pebble §15](pebble-spec.md#15-accessibility))

Use native tabs and buttons with 44 pt minimum targets. VoiceOver names each page when it opens,
including Today/Tonight, Trends and Settings without visible titles. Verify VoiceOver reads the tabs in order: Today, Trends,
Settings, then Log or Add measurement. Only the active tab announces selection.
Keep “Offline, newer entries may be missing” and “Opens Caregivers”. Return focus to the opener on dismissal.
Keep visible names for Voice Control, plus “Plus” for +. Check Switch Control reaches each action once.

At AX5 stack Stop nursing and Switch to right or left. Wrap the full label. Keep both above the tabs without scrolling.
Let log rows scroll. Use Large Content Viewer for tabs and +. Test the smallest phone with offline, nursing and feedback
together, in both appearances. Check Increase Contrast, Reduce Transparency and Reduce Motion without relying on animation.

## Rejected

- Round 1, variant 1: More narrowed the grid and changed the route to Note after scrolling.
- Round 1, variant 3: pinned shortcuts took a row from history and left + hidden at rest.
