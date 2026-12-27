# Pebble addendum: Timer Live Activity

**Approved design: round 1, variant 1.** [Owner approval on #568, 2026-12-22](https://github.com/changelog-app/changelog/issues/568#issuecomment-7965931680).
Extends [Pebble §11](pebble-spec.md#timer-live-activity), [§14](pebble-spec.md#14-copy)
and [Settings §3](settings-addendum.md#3-layout). No change to Lock Screen widgets or StandBy.

## Separate timer cards with a fixed Stop button

| States | Light | Dark |
|---|---|---|
| Switch on and off, concurrent Lock Screen cards, unknown kind | <img src="mockups/live-activity/display-lock-light.png" width="320" alt="Settings and Lock Screen in light mode"> | <img src="mockups/live-activity/display-lock-dark.png" width="320" alt="Settings and Lock Screen in dark mode"> |
| Expanded, compact and minimal Island, switch confirmation, Lock Screen AX5 | <img src="mockups/live-activity/island-ax-light.png" width="320" alt="Island and large text in light mode"> | <img src="mockups/live-activity/island-ax-dark.png" width="320" alt="Island and large text in dark mode"> |

Each board compares independent states at phone scale. Headings outside the trays and cards are annotations.
Round 1 shows the former Display tray. [Bands](flat-addendum.md#decisions) supersedes its placement and styling.

## A. Settings

Put one “Live Activity” switch per device after Time shortcuts in Customize, before Units.
Use the flat `SettingsRow`, `platter.filled.top.iphone` and `PebbleSwitchStyle` (Settings §§4–5).
Keep the switch on for new and existing installs. Respect the system Live Activities setting.
Off dismisses every running timer activity and prevents new ones. Timers stay on the phone that started them.
It never stops a feed or pump. On allows the next start. Follow iPhone appearance.

## B. Lock Screen

Show one card per session. The same card works alone or alongside the other kind.
Use system light or dark, `surfaceRaised`, a 36 pt `chipFill` circle and a 24 pt `chipGlyph` template.
Pair the rounded headline with bold tabular `timer` digits. Keep Stop trailing on both cards.

- Nursing: fixed `glyph-nurse`, “Nursing”, elapsed. Below, “Switch side” on `chipFill` and “Stop” on `stopFill` with `stopLabel`.
- Pumping: `glyph-pump`, “Pumping” above elapsed, Stop alongside. No empty Switch slot.
- Unknown kind: elapsed alone until the local cache confirms kind. No guessed glyph or actions.

[ADR 0002, choice B](../decisions/0002-storage.md#widget-snapshot) permits only session ID and nursing or pumping in the timer cache.
Bottle logs have no running timer. Reserve `glyph-bottle` for bottle logs; never substitute it on a cache miss.
No side-specific glyph, caregiver, side value, amount, milk type or notes, including spoken content.
Keep care values `.privacySensitive()`. No new activity payload or snapshot fields.

## C. Time and Island

Show elapsed time in whole minutes: “under 1min”, “14min”, “2h” or “2h 30min”.
For live system ticks, [choice A](https://github.com/changelog-app/changelog/issues/568#issuecomment-7968431728)
allows the built-in short form: “0m”, “14m”, “2h” or “2h 30m”.
Use the system time source, without waking the app to tick. Freeze at the recorded end.
Verify minute rollover with the app suspended. Today and Timeline keep their own timer format.

Expanded Island uses the same actions and hierarchy below the sensor area. Use dark Pebble ink on system black in either appearance.
Compact: glyph leading, elapsed trailing. Shrink elapsed only to fit its slot, never below 9 pt ([#671 sizing decision](https://github.com/changelog-app/changelog/issues/671#issuecomment-8109059322)).
Minimal: glyph with spoken elapsed. Unknown: elapsed only in every presentation.
Both running: the Island shows Nursing (relevance 100 over Pumping's 50); the Lock Screen shows both cards.
Never combine sessions or transfer an action to the other timer.
Tap the background for Today. Expand for buttons.

## D. Actions

Use App Intent buttons. Resolve the tapped session in the app and verify each save before confirming.
Ignore repeat taps while saving. A stale action must never affect a newer session.

- Stop follows the in-app Stop path, including the receipt. Dismiss only that activity after success.
  Keep receipt details in the app. On failure keep the timer and offer retry through the same button.
- Switch side follows `FeedText.sideAction`: left becomes right, right or both becomes left.
  With no side, open Today to set it. Never name a side on the locked surface.
  On success briefly replace the button label with a checkmark and “Switched”, then restore “Switch side”.
  Keep elapsed running. No confirmation on cancellation or failure.

## E. Large text and speech

Give the timer and each action separate focus targets ([Pebble §15](pebble-spec.md#15-accessibility)).
Read “Nursing, 2 hours 30 minutes”, then “Switch side”, then “Stop nursing”. Use “Stop pumping” for the other card.
Announce “Switched” once without moving focus. Hide decorative glyphs from speech.
Scale SwiftUI text styles, trim padding first and keep targets at least 44 × 44 pt.
If space runs out, drop the decorative chip before shortening action labels.
Check both cards together at AX5 with VoiceOver. Verify each Stop targets its own session and no side is spoken.

## Rejected

None. The owner approved the only variant in the first round.
