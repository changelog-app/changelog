# Pebble addendum: saved message

**Approved design: low, just above the controls, round 1, variant 3.**
[Owner's pick](https://github.com/changelog-app/changelog/issues/969#issuecomment-8279431431) for [#969](https://github.com/changelog-app/changelog/issues/969), 2027-01-01, from chat: "above buttons for the float". Replaces the factory's pick of variant 1.

## A. Where can the message land? ([Pebble §§8, 10–11](pebble-spec.md#10-screens))

Float right above the topmost control:

- **Today at rest:** right above the log buttons, over the estimate, or over the free space or the [next pump](pump-reminder-addendum.md) while nursing.
- **Trends, Settings and the pages behind it:** right above the [fixed bar](bottom-bar-addendum.md), or above Stop and Switch while nursing.
- **Today, scrolled:** right above the bar or Stop, as there, once no log button is in that strip. Until then right above the log buttons.

Both times and the six-hour line stay readable. The estimate returns when the message goes.
Decided by factory: take the place when the message appears and hold it while it shows, also while someone scrolls.
Measure again only for a new message, on another page, or when Stop and Switch appear.

| Board | Light | Dark |
|---|---|---|
| Sequence | <img src="mockups/saved-message/low-light.png" width="300" alt="Today before, during and after Pump saved in light mode"> | <img src="mockups/saved-message/low-dark.png" width="300" alt="Today before, during and after Pump saved in dark mode"> |
| Cases | <img src="mockups/saved-message/low-cases-light.png" width="300" alt="Five buttons, Trends, Settings, AX5 nursing, removal and failure in light mode"> | <img src="mockups/saved-message/low-cases-dark.png" width="300" alt="Five buttons, Trends, Settings, AX5 nursing, removal and failure in dark mode"> |

Read across: before, saved, expired. Rows: Today, 375 × 667 pt QA frame, nursing.
Boards still say "Ended" for a pump. Since #985 it says "Started 2:11 PM" ([quick log §11](quick-log-addendum.md#11-copy)).
The extra pump mark between 1 PM and now appears with the receipt and stays after expiry.
Cases, in pairs: five buttons and Trends; Log buttons behind Settings and AX5 nursing; removal and failure.
Synthetic [main captures](https://github.com/changelog-app/changelog/actions/runs/53072798601), independent clocks.
Settings shows a receipt carried from another page, not an Undo for changing preferences.
The failed save stands at the top of Today: it waits for Retry or Discard, so it leaves this strip to the next message.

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

Undo and Edit sit close to the log buttons. Decided by factory:

- Keep the gaps of the boards: at least 16 pt above the log buttons, at least 11 pt above Stop or the bar.
- Place by actual frames. No action overlaps a log button, tab, +, Back, Stop or Switch.
  If someone then scrolls a log button under the message, the visible Undo or Edit gets the touch.
- A touch that began before the message appeared or was replaced never triggers Undo or Edit.
- The next save replaces the message at once.
- Keep hit testing local. Never move a target under a finger. No full-page gesture layer.

## D. How does it leave? ([Pebble §§6, 12, 14](pebble-spec.md#12-motion))

Support swipe to dismiss and a Dismiss accessibility action. Keep 8 seconds with Undo,
4 without. Preserve longer VoiceOver and Switch Control access. Announce once without moving focus.
Check traversal through message, Undo, Edit and Dismiss. Dismissing never undoes the save.
Use opacity only, no transition with Reduce Motion.

At AX5, pin both actions beneath the text. The board shows 104 pt of scrollable text and 60 pt actions.
Only the text scrolls inside the band. Wrap without shrinking. Check the last line, both actions,
Stop and Switch with VoiceOver and Switch Control. Dismiss to reveal any covered content immediately.
Today starts with the log buttons there. Only exception to §C: if they leave no clear strip, as with five buttons,
float right above the bar or Stop anyway. Touches that began earlier still never trigger Undo or Edit, and + logs everything.

## Rejected

- Variant 1, top: far from the thumb, covers the heading. The owner picked variant 3.
- Variant 2, middle: hides the last diaper time.
