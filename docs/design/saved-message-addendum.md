# Pebble addendum: saved message

**Approved design: top of page content, round 1, variant 1.**
[Factory judge’s pick](https://github.com/changelog-app/changelog/pull/971#issuecomment-8278813437) for [#969](https://github.com/changelog-app/changelog/issues/969).

## A. Where can the message land? ([Pebble §§8, 10–11](pebble-spec.md#10-screens))

Float below the status bar, below Back on child pages and below the category and date controls on Trends.
On Today the band briefly covers the heading. Both times, the six-hour line and the estimate stay readable.
Keep Undo and Edit away from the log buttons and the [fixed bar](bottom-bar-addendum.md).

| Board | Light | Dark |
|---|---|---|
| Sequence | <img src="mockups/saved-message/top-light.png" width="300" alt="Today before, during and after Pump saved in light mode"> | <img src="mockups/saved-message/top-dark.png" width="300" alt="Today before, during and after Pump saved in dark mode"> |
| Cases | <img src="mockups/saved-message/top-cases-light.png" width="300" alt="Five buttons, Trends, Settings, AX5 nursing, removal and failure in light mode"> | <img src="mockups/saved-message/top-cases-dark.png" width="300" alt="Five buttons, Trends, Settings, AX5 nursing, removal and failure in dark mode"> |

Read across: before, saved, expired. Rows: Today, 375 × 667 pt QA frame, nursing.
The extra pump mark between 1 PM and now appears with the receipt and stays after expiry.
Cases, in pairs: five buttons and Trends; Log buttons behind Settings and AX5 nursing; removal and failure.
Synthetic [main captures](https://github.com/changelog-app/changelog/actions/runs/53072798601), independent clocks.
Settings shows a receipt carried from another page, not an Undo for changing preferences.

## B. What stays fixed? ([Pebble §§1, 10–12](pebble-spec.md#11-components))

Keep one overlay outside list measurement. No inset, spacer, scroll reset or dimming.
Compare frames before, during, on replacement and after dismissal. Only changed data should affect layout.
Keep the summaries, line, estimate, buttons, entries and bar in place, including while nursing.

Apply [first screen §B](first-screen-addendum.md#b-what-fits) without success or failure messages.
Full and small lines keep their space. The small phone and AX5 already omit the line.
Offline still counts. On local commit, draw the saved data immediately. Undo and Edit redraw on commit too.
No wait for dismissal. Keep failure wording, Retry, Discard and pending entries. Never plot a failed write.

## C. Which actions stay live? ([Pebble §§3, 6, 8, 11](pebble-spec.md#11-components))

Use one flat [Band](flat-addendum.md), no shadow. `surfaceRaised`, 24 pt reading inset,
16 pt trailing inset, 8 pt gaps. Default height 60 pt: 44 pt actions with 8 pt above and below.
Same height per text size, including one-line edits. Keep Undo first. Leave Edit's place empty after removal.

Extend [Quick log §3.8](quick-log-addendum.md#38-after-a-save-on-today-banner-with-undo-and-edit)
to every log or edit from a ring, drawer, + or entry, including notes, growth, pump and nursing starts and stops.
Undo reverses exactly that step. Edit opens that entry from any tab or child page.
Replace immediately on the next save. A gesture begun before replacement never activates the new receipt.

Keep hit testing local. Never put either action over log buttons, tabs, +, Back, Stop or Switch.
Check actual frames, including after scrolling. If a control crosses the band, use the nearest clear
strip inside the content area. Never move a target under a finger. No full-page gesture layer.

## D. How does it leave? ([Pebble §§6, 12, 14](pebble-spec.md#12-motion))

Support swipe to dismiss and a Dismiss accessibility action. Keep 8 seconds with Undo,
4 without. Preserve longer VoiceOver and Switch Control access. Announce once without moving focus.
Check traversal through message, Undo, Edit and Dismiss. Dismissing never undoes the save.
Use opacity only, no transition with Reduce Motion.

At AX5, pin both actions beneath the text. The board shows 104 pt of scrollable text and 60 pt actions.
Only the text scrolls inside the band. Wrap without shrinking. Check the last line, both actions,
Stop and Switch with VoiceOver and Switch Control. Dismiss to reveal any covered content immediately.

## Rejected

- Variant 2, middle: hides the last diaper time.
- Variant 3, above controls: covers the estimate and puts Undo and Edit near the next log tap.
