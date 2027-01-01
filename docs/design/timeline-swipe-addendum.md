# Pebble addendum: Timeline swipe to delete

**Approved design: Delete alone.** [Factory judge, round 1, variant 1](https://github.com/changelog-app/changelog/pull/783#issuecomment-8125575791), [owner direction](https://github.com/changelog-app/changelog/issues/770#issuecomment-8125296144).
Extends [Pebble](pebble-spec.md) and [Flat bands](flat-addendum.md). Entries on [Today](main-screen-addendum.md) only; boards show the former Timeline tab. Trends stays unchanged.

## A. Trailing action (§§3, 6, 8, 11)

Use iOS's own swipe button: plain text “Delete”, no icon, no custom drawing. iOS sets its size and shape at every text size.
Fill `#9A4C1C`, the light `stopFill`, in light and dark. iOS always writes white: 6.1:1 on this fill, 1.8:1 on the dark `stopFill`.
No change to closed rows. Keep the 58 pt row minimum; rows grow with text. Keep a 44 × 44 pt minimum target.
The pictures below predate this: the button's shape, its word and its dark color now come from iOS and the fill above
([decided by factory on #770](https://github.com/changelog-app/changelog/issues/770)).

| State | Light | Dark, AX5 |
|---|---|---|
| Short swipe | <img src="mockups/timeline-swipe/word-light.png" alt="Delete beside the note below a running feed" width="220"> | <img src="mockups/timeline-swipe/word-ax5-dark.png" alt="Delete beside the short note with time below" width="220"> |
| After removal | <img src="mockups/timeline-swipe/undo-light.png" alt="Undo removal above the timer controls" width="220"> | <img src="mockups/timeline-swipe/undo-ax5-dark.png" alt="Undo removal below the wrapped status" width="220"> |

## B. Gesture (§§10, 12–13)

Short swipe left reveals Delete. Tap it to remove.
Full swipe commits on release with the system haptic. No swipe confirmation or new notice.
Swipe back, tap elsewhere or scroll to close. Opening another row closes the first.
Mostly vertical movement only scrolls. Tap a closed row to edit.

Never expose Delete on a running timer; its [edit drawer](quick-log-addendum.md#61-edit-an-entry-882) has one.
Delete in the edit drawer works the same: at once, with Undo, no question.

**No retention notice:** quick deletes (swipe, long swipe, VoiceOver Delete) may skip telling caregivers that the journal and backups retain entries
([owner choice A on #770](https://github.com/changelog-app/changelog/issues/770), amends [ADR 0002](../decisions/0002-storage.md#timeline-corrections)). Neither does the edit drawer ([owner on #882](https://github.com/changelog-app/changelog/issues/882)).

## C. Recovery (§§10, 14–15)

Reuse the existing Undo.
After save, close the gap. Show “Entry removed from Timeline” with “Undo” in the [saved message](saved-message-addendum.md) for 8 seconds.
It floats over the rows; any timer controls keep the last row clear. A new removal restarts the window.
Same correction and retry rules as the edit drawer. Undo restores the exact entry.
Both changes update day totals, widgets, the next feed estimate and the other phone’s shared log.

## D. Access (§15)

Offer one VoiceOver Delete action per eligible row; iOS adds it for its swipe button. Keep edit as default.
After removal, announce the result. Focus the next row, then the previous if last, or Undo if empty.
With VoiceOver or Switch Control, keep Undo until another removal, a new log entry or leaving the page.
At AX5, wrap details and stack time below the title. Keep Undo readable without shrinking; iOS sizes Delete.

## Rejected

- Round 1, variant 2: Trash beside Delete forced the short note onto two lines at AX5.
- Round 1, variant 3: Trash above Delete needed a smaller label.
