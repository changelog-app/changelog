# Pebble addendum: Timeline swipe to delete

**Approved design: pending.** [Round 1](mockups/timeline-swipe/r1/), [owner direction](https://github.com/changelog-app/changelog/issues/770#issuecomment-8125296144).
Extends [Pebble](pebble-spec.md) and [Flat bands](flat-addendum.md). Timeline only. Growth stays unchanged.

## A. Trailing action (§§3, 6, 8, 11)

**Recommend 1: Delete alone.** Keep the standard iOS action, `stopLabel` on `stopFill` in both modes.
No change to closed rows. Keep the 58 pt row minimum and a 44 × 44 pt minimum target.

| Treatment | Light | Dark, AX5 | Tradeoff |
|---|---|---|---|
| 1. Text | [Open](mockups/timeline-swipe/r1/word-light.png) | [Open](mockups/timeline-swipe/r1/word-ax5-dark.png) | Full label, short note fits one line. |
| 2. Trash beside text | [Open](mockups/timeline-swipe/r1/inline-light.png) | [Open](mockups/timeline-swipe/r1/inline-ax5-dark.png) | Adds a cue but wraps the note. |
| 3. Trash above text | [Open](mockups/timeline-swipe/r1/stack-light.png) | [Open](mockups/timeline-swipe/r1/stack-ax5-dark.png) | Saves width but needs smaller type. |

## B. Gesture (§§10, 12–13)

**Recommend native swipe behavior.** Short swipe left reveals Delete. Tap it to remove.
Full swipe commits on release with the system haptic. No swipe confirmation or new notice in this proposal.
Swipe back, tap elsewhere or scroll to close. Opening another row closes the first.
Mostly vertical movement only scrolls. Tap a closed row to edit.

Match editor eligibility exactly. Never expose Delete on a running timer.
Keep the editor’s “Delete entry” and its confirmation.

**Implementation blocker:** [ADR 0002](../decisions/0002-storage.md#timeline-corrections) requires telling caregivers before deletion that the journal and backups retain entries.
This visual pick cannot waive that requirement. Resolve it on [#770](https://github.com/changelog-app/changelog/issues/770) before shipping.

## C. Recovery (§§10, 14–15)

**Recommend existing Undo** ([light](mockups/timeline-swipe/r1/undo-light.png), [dark at AX5](mockups/timeline-swipe/r1/undo-ax5-dark.png)).
After save, close the gap. Show “Entry removed from Timeline” above “Undo removal” for 8 seconds.
Keep the last row scrollable above feedback and any timer controls. A new removal restarts the window.
Use the editor’s correction and retry rules. Undo restores the exact entry.
Both changes update day totals, widgets, the next feed estimate and the other phone’s shared log.

## D. Access (§15)

**Recommend one VoiceOver Delete action per eligible row.** Keep edit as default.
After removal, announce the result. Focus the next row, then the previous if last, or Undo if empty.
With VoiceOver or Switch Control, keep Undo until another removal, a new log entry or leaving the tab.
At AX5, wrap details and stack time below the title. Keep Delete and Undo readable without shrinking.
