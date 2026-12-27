# Pebble addendum: Timeline swipe to delete

**Approved design: Delete alone.** [Factory judge, round 1, variant 1](https://github.com/changelog-app/changelog/pull/783#issuecomment-8125575791), [owner direction](https://github.com/changelog-app/changelog/issues/770#issuecomment-8125296144).
Extends [Pebble](pebble-spec.md) and [Flat bands](flat-addendum.md). Timeline only. Growth stays unchanged.

## A. Trailing action (§§3, 6, 8, 11)

Use the standard iOS action with “Delete” and no icon. Use `stopLabel` on `stopFill` in both modes.
No change to closed rows. Keep the 58 pt row minimum and a 44 × 44 pt minimum target.

| State | Light | Dark, AX5 |
|---|---|---|
| Short swipe | <img src="mockups/timeline-swipe/word-light.png" alt="Delete beside the note below a running feed" width="220"> | <img src="mockups/timeline-swipe/word-ax5-dark.png" alt="Delete beside the short note with time below" width="220"> |
| After removal | <img src="mockups/timeline-swipe/undo-light.png" alt="Undo removal above the timer controls" width="220"> | <img src="mockups/timeline-swipe/undo-ax5-dark.png" alt="Undo removal below the wrapped status" width="220"> |

## B. Gesture (§§10, 12–13)

Short swipe left reveals Delete. Tap it to remove.
Full swipe commits on release with the system haptic. No swipe confirmation or new notice.
Swipe back, tap elsewhere or scroll to close. Opening another row closes the first.
Mostly vertical movement only scrolls. Tap a closed row to edit.

Match editor eligibility exactly. Never expose Delete on a running timer.
Keep the editor’s “Delete entry” and its confirmation.

**Implementation blocker:** [ADR 0002](../decisions/0002-storage.md#timeline-corrections) requires telling caregivers before deletion that the journal and backups retain entries.
This visual pick cannot waive that requirement. Resolve it on [#770](https://github.com/changelog-app/changelog/issues/770) before shipping.

## C. Recovery (§§10, 14–15)

Reuse the existing Undo.
After save, close the gap. Show “Entry removed from Timeline” above “Undo removal” for 8 seconds.
Keep the last row scrollable above feedback and any timer controls. A new removal restarts the window.
Use the editor’s correction and retry rules. Undo restores the exact entry.
Both changes update day totals, widgets, the next feed estimate and the other phone’s shared log.

## D. Access (§15)

Offer one VoiceOver Delete action per eligible row. Keep edit as default.
After removal, announce the result. Focus the next row, then the previous if last, or Undo if empty.
With VoiceOver or Switch Control, keep Undo until another removal, a new log entry or leaving the tab.
At AX5, wrap details and stack time below the title. Keep Delete and Undo readable without shrinking.

## Rejected

- Round 1, variant 2: Trash beside Delete forced the short note onto two lines at AX5.
- Round 1, variant 3: Trash above Delete needed a smaller label.
