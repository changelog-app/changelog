# Pebble addendum: Quick log widget

**Approved design:** [Round 1, variant 1](https://github.com/changelog-app/changelog/issues/573#issuecomment-7970808460), 2026-12-22.
Extends [Pebble §11](pebble-spec.md#11-components). The rules below supersede
conflicting guidance in [widgets §6](widgets-addendum.md#6-quick-log-360). Care times and Today stay unchanged.

[Owner choice A on #664](https://github.com/changelog-app/changelog/issues/664#issuecomment-8018608849)
approves one-tap bottle repeats in locked StandBy after first unlock and transient
confirmations under [ADR 0002](../decisions/0002-storage.md#widget-snapshot).
Open the Bottle sheet only when no usable bottle exists.

| Synthetic previews | Light | Dark |
|---|---|---|
| Edit Widget, both sizes | <img src="mockups/quick-log-widget/edit-light.png" width="200" alt="Small and medium editors in light mode"> | <img src="mockups/quick-log-widget/edit-dark.png" width="200" alt="Small and medium editors in dark mode"> |
| Historical faces (medium header superseded by [#687](https://github.com/changelog-app/changelog/issues/687)) | <img src="mockups/quick-log-widget/faces-light.png" width="200" alt="Quick log states in light mode"> | <img src="mockups/quick-log-widget/faces-dark.png" width="200" alt="Quick log states in dark mode"> |

## A. Which buttons?

Each widget has its own ordered slots. Long-press Quick log and choose Edit Widget.
iOS owns the sheet and pickers. The edit board stacks two separate App Intent configurations.
Small uses Top left, Top right, Bottom left and Bottom right. Unset positions keep earlier saved choices, including Off.
Medium uses Button 1 through Button 5.
Choose Bottle, Wet, Dirty, Mixed, Nursing or Pump. Today's Diaper supplies one Mixed button ([#799](https://github.com/changelog-app/changelog/issues/799)).
Default on both sizes: Bottle, Mixed, Nursing, Pump. Wet and Dirty show only when picked here.

- Start with every slot Empty. Follow Today's visible buttons and order in Settings, up to capacity.
- Reserve explicit choices first. Fill Empty slots in order with unused Settings actions. Skip duplicates after the first.
- Off excludes a slot. Compact gaps in reading order. If nothing remains, fall back to Settings.
  To show only Bottle and Nursing, choose those first and set the rest to Off.
- iOS 27.3 never shows the parameter summary in Edit Widget, only the widget's description (editor captures on
  [#714](https://github.com/changelog-app/changelog/pull/714)). So the description carries the guidance, on both sizes:
  “Empty slots follow Settings. Choose Off to show fewer buttons. On the small widget, a running nursing timer can replace the
  last button so you can stop it.”

## B. Where does Stop go?

Nursing only ([#807](https://github.com/changelog-app/changelog/issues/807)). Keep a selected Nursing in place. Start with Today's defaults. While running, show the session glyph and Stop.
For unselected Nursing, append Stop if space permits. Otherwise replace the last non-running action.
Pump never counts and never takes a place. Restore the displaced button when nursing ends. Never rewrite preferences.

Small uses two columns, 8 pt gaps, radius 18, glyph above caption; a 14 pt glyph
when height is tight ([decision on #671](https://github.com/changelog-app/changelog/issues/671#issuecomment-8109860263)). Two buttons fill the height.
Show elapsed minutes below Stop, “0min” in the first one ([Care times](care-times-addendum.md) does the same). Medium gives the buttons the full face inside the widget margins,
with 8 pt gaps and 20 pt corners. Use one row for one or two choices, 2+1 for three,
2+2 for four, 3+2 for five. Keep order across rows. Idle keys put the 20 pt glyph above
the title; use a 14 pt glyph and caption when height is tight. Stop keys put the glyph beside
“Stop” and elapsed time below. No day line or
last-feed row. Demo, Practice and Unavailable keep a label above the keys.

Small before/after #687 (source comparison): same slot and Stop ordering, mode row and
3 pt clearance, 8 pt key gaps, 62 pt ideal tile height, glyphs, and elapsed label stack.
Synthetic Small captures check the same idle, running, and selected-slot fixtures.

## C. What does a tap save?

Bottle repeats the newest visible bottle with a positive amount in the current log at tap time.
Reuse its amount and milk type together, like the radial middle slot. Never guess from a feed total or unit preset.
Without a usable bottle, open Changelog's Bottle sheet. Save only on submission.
Wet, Dirty and Mixed log their own kind immediately. Nursing starts or stops its timer.
Pump saves nothing: it opens the Pump sheet in Changelog, on both sizes. VoiceOver: “Log pump”, hint “Opens Changelog.”
A Pump key left from an older version logs nothing.

Confirm on the tapped tile ([Pebble §§14–16](pebble-spec.md#14-copy)).
Only after a verified save, keep the glyph and replace Bottle, Wet, Dirty or Mixed with “Logged”.
A second verified tap on that action reads “Logged 2”. Count separately per action, not daily totals.
The board combines independent examples. Keep buttons tappable. Restore labels on any other publication,
app foreground, erase or the first minute entry at least 60 seconds after the last tap.
Timer changes confirm themselves. No success on failure, cancellation or pending writes. Undo stays in Changelog.

## D. What stays private and accessible?

Keep confirmations transient per [ADR 0002](../decisions/0002-storage.md#widget-snapshot).
No milk type or confirmation fields in the widget file. No Logged text, counts or spoken confirmations under privacy redaction,
on the Lock Screen or in StandBy. Keep care data times-only on those last two surfaces.
While iOS hides details (privacy redaction on the Home Screen or in StandBy), Quick log shows the chosen idle keys in
their usual order whatever runs: no omitted timer added, no hidden key restored, no key displaced. A chosen timer key
draws idle (fill, one-line title, glyph), says only its kind to VoiceOver, and still starts or stops its own timer. No
`privacySensitive` on it then: iOS would draw gray boxes over the key and VoiceOver would find it twice. An
omitted timer stops in the app ([owner decision](https://github.com/changelog-app/changelog/issues/626#issuecomment-8007997333)).
Practice and unavailable states keep their existing open-app behavior.

Keep [Pebble §15](pebble-spec.md#15-accessibility) and the widget's `xxLarge` cap, single line and 0.65 minimum scale.
Use flat `surfaceRecessed` keys with gaps on a `surfaceRaised` face, on the Home Screen in [Clay](widget-background-addendum.md)
colors with a 1 pt edge on idle keys.
StandBy has no face; keep its raised key fill. Stop keeps `stopFill`. No shadows.
Increase Contrast uses `estimateOutline(for:)` for the 1 pt outline. Tinted mode keeps the 16% primary fill and accented Stop.
Use text and glyphs without relying on color.

Check VoiceOver in slot order. “Log bottle” hints “Repeats the last amount and milk type. If there’s no previous bottle, opens Changelog.”
Keep the action name and add the value “Logged” or “Logged twice”. Check “Log wet diaper”, “Log dirty diaper” and “Log mixed diaper” the same way.
Confirm Stop names the session and elapsed time. Quick log never reads the last feed.
Verify redaction clears spoken timer state too.

## Rejected

- None. The owner approved the only variant in round 1.
