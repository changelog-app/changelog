# Pebble addendum: saved message

**Approved design: pending.** [#969](https://github.com/changelog-app/changelog/issues/969), round 1. Placement only.

## A. Where can the message land? ([Pebble §§8, 10–11](pebble-spec.md#10-screens))

**Recommend 1. Top of page content.** Float below the status bar, below Back on child pages
and below the category and date controls on Trends. On Today the heading gives way briefly.
The time, six-hour line and next feed estimate stay readable. Undo is farther from the thumb.

| Placement | Trade-off | Light: sequence / cases | Dark: sequence / cases |
|---|---|---|---|
| 1. Top | Clears the next log tap | [Sequence](mockups/saved-message/r1/top-light.png) / [Cases](mockups/saved-message/r1/top-cases-light.png) | [Sequence](mockups/saved-message/r1/top-dark.png) / [Cases](mockups/saved-message/r1/top-cases-dark.png) |
| 2. Middle | Near the line, hides the last diaper time | [Sequence](mockups/saved-message/r1/middle-light.png) / [Cases](mockups/saved-message/r1/middle-cases-light.png) | [Sequence](mockups/saved-message/r1/middle-dark.png) / [Cases](mockups/saved-message/r1/middle-cases-dark.png) |
| 3. Above controls | Short reach, covers the estimate at rest | [Sequence](mockups/saved-message/r1/low-light.png) / [Cases](mockups/saved-message/r1/low-cases-light.png) | [Sequence](mockups/saved-message/r1/low-dark.png) / [Cases](mockups/saved-message/r1/low-cases-dark.png) |

The [fixed bar](bottom-bar-addendum.md) rules out replacing the tabs or +. Immediately above it sit
Nursing and Pump, Growth, or Stop and Switch. Option 3 clears that whole group.

Read across: before, saved, expired. Rows: Today, 375 × 667 pt QA frame, nursing.
The extra pump mark between 1 PM and now appears with the receipt and stays after expiry.
Cases, in pairs: five buttons and Trends; Log buttons behind Settings and AX5 nursing; removal and failure.
Synthetic [main captures](https://github.com/changelog-app/changelog/actions/runs/53072798601), independent clocks.
Settings shows a receipt carried from another page, not an Undo for changing preferences.

## B. What stays fixed? ([Pebble §§1, 10–12](pebble-spec.md#11-components))

**Recommend one overlay outside list measurement.** No inset, spacer, scroll reset or dimming.
Compare frames before, during, on replacement and after dismissal. Only changed data should affect layout.
Keep the summaries, line, estimate, buttons, entries and bar in place, including while nursing.

Apply [first screen §B](first-screen-addendum.md#b-what-fits) without success or failure messages.
Full and small lines keep their space. The small phone and AX5 already omit the line.
Offline still counts. On local commit, draw the saved data immediately. Undo and Edit redraw on commit too.
No wait for dismissal. Keep failure wording, Retry, Discard and pending entries. Never plot a failed write.

## C. Which actions stay live? ([Pebble §§3, 6, 8, 11](pebble-spec.md#11-components))

**Recommend one flat [Band](flat-addendum.md), no shadow.** `surfaceRaised`, 24 pt reading inset,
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

**Recommend swipe to dismiss, plus Dismiss as an accessibility action.** Keep 8 seconds with Undo,
4 without. Preserve longer VoiceOver and Switch Control access. Announce once without moving focus.
Check traversal through message, Undo, Edit and Dismiss. Dismissing never undoes the save.
Use opacity only, no transition with Reduce Motion.

At AX5, pin both actions beneath the text. The board shows 104 pt of scrollable text and 60 pt actions.
Only the text scrolls inside the band. Wrap without shrinking. Check the last line, both actions,
Stop and Switch with VoiceOver and Switch Control. Dismiss to reveal any covered content immediately.
