# Pebble addendum: Pump, concurrent timers and bottle milk type

Extends [`pebble-spec.md`](pebble-spec.md). Section numbers (§) refer to that file. Values not listed here are unchanged. Mockups are in `mockups/pump/`. All data shown is synthetic.

<img src="mockups/pump/quicklog-light-both.png" width="170"> <img src="mockups/pump/quicklog-night-both.png" width="170"> <img src="mockups/pump/timeline-night-both.png" width="170"> <img src="mockups/pump/pump-sheet-light.png" width="170">

## 1. Decisions (owner)

- **Pump** is a first-class Quick log action and a timed session, like nursing. It can also be logged after the fact.
- **Nursing and pumping can run at the same time**, for example nursing one side while pumping the other. At most one of each runs at once.
- **A pump entry** has a total amount (optional), a duration (optional) and an end time. No side.
- **A bottle** gets an optional milk type, Breast milk or Formula, remembered per device. There is no "Mixed".
- **Pumps are not feeds.** They don't count toward "feeds", don't feed the next-feed estimate and don't appear in widgets. Bottles of either milk type are feeds.
- **Out of scope:** diaper size, color and consistency.
- **Layout B:** a 2 × 2 grid of capsules, with Stop in the running session's own slot.

## 2. Today log buttons

Replaces "Log buttons" in §10 and §11, and the "log buttons are not capsules" rule in §7. Single-line, capsule buttons follow the §7 capsule rule.

| Item | Value |
|---|---|
| Grid | 2 columns × 2 rows, column gap 12, row gap 12, 16 side margins. Column width = (screen − 32 − 12) / 2, which is 179 on a 402 pt screen |
| Button | `Capsule()`, height 60, `.pebbleRaised` (§4). Leading glyph 26, gap 10, label `logButtonLabel` |
| Row 1 | Bottle, Diaper by default. Order and visibility follow Settings › Log buttons ([settings addendum](settings-addendum.md) §2, §7); hidden buttons: [quick-log addendum](quick-log-addendum.md) §5.1 |
| Row 2 (lowest) | **Nursing** left, **Pump** right by default. Slots follow the user's order (settings addendum §2, §7). A Stop replaces its own session's button in place; nothing moves while a session runs |
| Stop | A running session's slot becomes its Stop: `stopFill`, then the **session glyph** (nursing or pump, 24, in `stopLabel`) and "Stop nursing" or "Stop pumping" (`logButtonLabel` size, `stopLabel` color). The glyph shows which timer; `stop.fill` is not used here, because two identical squares side by side don't say which is which. At night, a 2 pt `nightStopOutline` (section 11) |
| Block height | 132 (was 106). Pinned 24 above the tab bar |
| Pinning | Reserve the measured dock height plus `Pebble.Spacing.sectionGapToday`. Use `.safeAreaInset(edge: .bottom)` with `.scrollEdgeEffectStyle(.soft, for: .bottom)` (§10). At AX sizes, give the pinned timer controls their own space below the scroll view. Every row must scroll fully clear of the dock |

Row 2 states (default order):

| Running | Left slot | Right slot |
|---|---|---|
| Nothing | Nursing | Pump |
| Nursing | **Stop nursing** | Pump |
| Pumping | Nursing | **Stop pumping** |
| Both | **Stop nursing** | **Stop pumping** |

Behavior:
- **Nursing** keeps its menu (Left, Right, Both, No side).
- **Pump** opens a `Menu` with two items:
  - "Start pumping" (`play.fill`): saves a pump start at the tap time.
  - "Log a past pump" (`plus`): opens the Pump sheet in log mode (section 7).
- **Each Stop** ends only its own session at the tap time (§16 rule, unchanged). There is no "stop both" button in the app.
- **Slot swap:** in light and dark, `.animation(.spring(response: 0.35, dampingFraction: 0.9), value: runningSet)` with an opacity transition per slot. At night or with Reduce Motion, swap without animation.
- **VoiceOver order:** slot order, row by row (Bottle, Diaper, then the left and right slots by default). After a start is saved, move focus to that session's Stop with `@AccessibilityFocusState`. The Stops are labelled "Stop nursing" and "Stop pumping", never just "Stop".
- **AX sizes** (§15): pin running Stops in slot order and the nursing Switch above the tab bar. Stack them when they do not fit side by side. The other shown buttons and available starts stay in the scroll view, in slot order.
- **Glyphs:** the table gives base sizes. Scale Today glyphs up to the caps in Pebble spec §8.
- **Large non-AX sizes** (xLarge to xxxLarge): labels may wrap to 2 lines. The height grows from 60 to fit, and both slots in a row share the height.

## 3. Today running cards and tray

- **Running cards:** one per running session, in a **fixed order: Nursing, then Pumping**, regardless of which started first. This matches the slots (Nursing left, Pump right) and the tray order, so each timer always sits in the same place. When a session starts, its card is inserted at its place (light and dark: `.transition(.opacity.combined(with: .move(edge: .top)))`; night and Reduce Motion: no motion). 12 pt between cards.
- **Pump card:** same component as the running-feed card (§11).
  - Header: chip with the pump glyph and "Pumping".
  - Timer: "14m 10s" plus "elapsed".
  - Status line: "Started 2:58 AM by you. Synced."
  - No Switch pill.
  - VoiceOver: "Pumping, 14 minutes 10 seconds elapsed. Started 2:58 AM by you. Synced."
- **Nursing card:** unchanged, including its Switch pill.
- **Idle:** the "Last feed" card is unchanged. It shows nursing or bottle, never pump.
- **Tray:** the latest Nursing, Bottle, Pump and Diaper entries in that order, minus any kind shown in a card above:
  - 3 rows with one session running or idle.
  - 2 rows (Bottle, Diaper) with both running.
  - Fewer if a kind has no entries yet.
  - Pump row title: "Pump, 110 mL, 15 min". Subtitle: "1 h 6 min ago, by you", measured from the end time.
- **With both running,** the record rows can start below the fold. Scroll to read them above the dock. Don't shrink the timer cards to fit.
- **Estimate:** hidden while nursing runs. Pumping alone leaves it visible. Scroll to read the full estimate above the dock.

## 4. Stopping, in the app

- **Stop nursing:** unchanged (§16), plus Undo (below).
- **Stop pumping:**
  1. The tap writes the stop (duration = stop − start).
  2. Only after the write commits, present the Pump sheet in after-Stop mode (section 7) and fire `.sensoryFeedback(.success)`. A running nursing session keeps running underneath, with its card and Stop unchanged.
  3. If the write fails, don't open the sheet. Show "Couldn't save the pump" with Retry and Discard. Keep the stop time for Retry. Discard cancels the retry; if the stop never landed, the pump keeps running.
- **Undo stop:** a mistaken Stop must be reversible.
  - After Stop nursing, the saved banner gets a trailing raised capsule "Undo" (`arrow.uturn.backward`, 44 tall). With Undo present, the banner stays 8 s instead of 4.
  - After Stop pumping, the after-Stop sheet's note row carries the same "Undo" capsule.
  - Undo reopens the same session (same start ID, timer continues from the original start), closes the banner or sheet, and fires `.success` after the commit. VoiceOver announces "Nursing resumed" or "Pumping resumed".
  - After the banner or sheet is gone, fix mistakes in the Timeline editor.
- **Stale or duplicate stops are harmless:** every Stop carries the start ID it was shown for. It acts only if that session is still open; otherwise it changes nothing. If the other phone stopped it first, show the banner "Already stopped by Partner at 3:10 AM" with no success haptic.
- **VoiceOver:** after one session stops while the other runs, announce once: "Pumping stopped. Nursing continues." or "Nursing stopped. Pumping continues." Never announce elapsed seconds on a timer.

## 5. Timeline

- **Running rows:** one per running session, in the same fixed order as Today. Each row is the §10 running row: chip, title, "14m 10s elapsed", status.
- **Switch** always lives in the nursing running row on Timeline, as a full-width raised capsule, 44 tall, under the status line, inset 46 from the leading edge to align with the text. It is no longer in the Timeline accessory (change to §11 "Bottom accessory"). Today keeps Switch in the nursing card except at AX sizes, where it stays pinned with Stop.
- **Bottom accessory** (`.tabViewBottomAccessory`, 60 tall, inner padding 7, gap 8) mirrors Today's low row: the left half is the nursing slot and the right half is the pump slot, whatever is running. A second session starting never moves a Stop under the thumb.

| Running | Left half | Right half |
|---|---|---|
| Nursing | **Stop nursing** | Pump (outlined, opens the Pump menu) |
| Pumping | Nursing (outlined, opens the Nursing menu) | **Stop pumping** |
| Both | **Stop nursing** | **Stop pumping** |

- **Capsules:** 46 tall. Stop is `stopFill` plus the session glyph (17) and label in `stopLabel`; at night it adds the 2 pt `nightStopOutline`. Start is outlined with a 1.5 pt `estimateOutline`, no fill, session glyph in `logButtonGlyph`, label in `textPrimary`.
- **AX sizes:** the accessory shows only Stops, stacked if they don't fit side by side; starts stay on Today.
- **Day summary:** "3 feeds, 2 pumps, 2 diapers, 1 in progress." or "2 in progress". Use "1 pump" for one, and omit the pumps part when there are none.

## 6. Siri, Action button, Control Center

Rule: **never stop a session by guessing.** Every reply comes after the save commits. Each stop acts on the session IDs observed when the intent resolved; a session closed in the meantime is skipped.

| Intent (App Intents) | 0 running | 1 running | Both running |
|---|---|---|---|
| `StopNursingIntent` "Stop nursing" | "Nursing isn't running." | Stops it if it is nursing; otherwise "Nursing isn't running." | Stops nursing only |
| `StopPumpingIntent` "Stop pumping" | "Pumping isn't running." | Same pattern | Stops pumping only |
| `StopTimerIntent` "Stop timer" | "Nothing is running." | Stops that one | `requestChoice(between: [Nursing, Pumping, Both], dialog: "Stop nursing, pumping, or both?")`. Cancel stops nothing. "Both" stops the two observed IDs in one write |
| `StartPumpingIntent` "Start pumping" | Starts | Starts if pumping isn't running; nursing may keep running | "Pumping is already running." |

- **Replies** (`IntentDialog`):
  - "Nursing stopped. 14 min, saved on this iPhone."
  - "Pumping stopped. 18 min, saved on this iPhone. Add the amount in Changelog."
  - "Both stopped and saved on this iPhone."
  - On failure: "Couldn't save. Open Changelog to try again."
- **Action button:** the user assigns one intent in Settings. Recommend the named intents. If the generic intent runs where a choice can't be shown, open the app to Today (`OpensIntent`) and stop nothing. If the app can't come to the foreground either, stop nothing and reply "Open Changelog to choose which timer to stop."
- **Control Center:** two controls, "Nursing" and "Pumping", each a `ControlWidgetToggle` whose on state means running. There is no generic Stop control.
  - Each toggle's action is a `SetValueIntent`. Act on the requested `value` (false means stop, true means start), never by inverting cached state. Stop only if that kind is open; start only if it isn't.
  - After any start or stop, in the app or by intent, call `ControlCenter.shared.reloadControls(ofKind:)` so both controls show the shared state.
  - Starting from a control keeps the existing start behavior; Pumping mirrors Nursing.
- **App Shortcuts phrases:** "Stop nursing in \(.applicationName)", "Stop pumping in \(.applicationName)", "Start pumping in \(.applicationName)", "Stop timer in \(.applicationName)".

## 7. Pump sheet

Shared: `.presentationDetents([.large])`, `.presentationDragIndicator(.visible)`, `.presentationBackground(palette.sheetBackground)` with grain in light mode, 16 side margins. The primary button is pinned 40 above the bottom safe area.

**Log mode** ("Log a past pump"), title "Log a past pump":
- **Close:** a leading 44 pt glass circle with `xmark` (label "Cancel").
- **Amount control:** see section 9. It starts **empty** ("Not set").
  - Suggestion chip "Last: 110": the last pump's amount. Tapping fills the value; nothing is prefilled.
  - Presets follow the selected unit (section 9).
  - Caption: "Total from both sides."
- **Section label** "DURATION AND TIME", then:
  - Row "Duration", recessed, radius 30, min height 68.
    - Value starts at "Not set" with a −/+ pair (44 pt circles).
    - The first + sets 10 min. Step 1 min, range 1 to 90. `.buttonRepeatBehavior(.enabled)`.
  - Row "Ended", same style, with a raised 44 pt capsule "Now".
    - Tapping opens `DatePicker(selection:in:displayedComponents: .hourAndMinute)` limited to the last 24 hours, not in the future.
    - The start time is the end time minus the duration.
- **Primary:** "Log pump" (`stopFill` capsule, height 60, label `logButtonLabel` in `stopLabel`). It's enabled with or without an amount.
- **On commit:** dismiss, show the saved banner "Pump saved on this iPhone", and fire `.success`.
- Available while nursing runs.

**After-Stop mode**, title "Pump":
- **No close button.** The entry is already saved. Swipe down equals "Not now".
- **Note** (recessed, radius 26): a check chip, "Pump saved, 14 min", "2:58 to 3:12 AM. Add the amount now or later.", and a trailing raised "Undo" capsule (section 4).
- **Amount control:** empty, with the suggestion chip "Last: 100".
- **Primary:** "Add amount". It's disabled (opacity 0.42) until a value is set.
- **Secondary:** a text button "Not now", 48 tall, `textSecondary`. It leaves the amount unknown (nil), never 0.
- **"Add amount"** attaches the amount to the same pump by ID. After the commit: `.success` and the banner "Pump amount saved on this iPhone".

## 8. Bottle sheet

Extends the existing `BottleEntrySheet`. Title "Bottle", same sheet shell as section 7. The primary stays "Log bottle" (`saveBottle`).

- **Section label** "MILK", then a two-option control "Breast milk" / "Formula":
  - Recessed capsule, height 56, inner padding 4, gap 4.
  - The selected option is a raised capsule with `checkmark` 18 and `textPrimary`. Unselected options are `textSecondary`.
  - Build it custom. Wrap it in `.accessibilityRepresentation { Picker("Milk", selection: $milk) { ... }.pickerStyle(.segmented) }`.
  - Selection is optional: none on first use. Read the last bottle's milk type from the protected journal ([owner choice B](https://github.com/changelog-app/changelog/issues/243#issuecomment-7734191079)). Do not copy it to `UserDefaults`.
- **Amount control** (section 9):
  - Prefill with the last bottle amount only if valid in the selected unit. Otherwise leave the amount blank and omit its suggestion chip.
  - Caption "Same as the last bottle" when either value came from memory.
  - Chips 60, 90, 120, 150, with the matching chip selected.
- Disable "Log bottle" for malformed, nonpositive or over-limit input. Show the matching inline hint from section 10. Blank is valid.
- **Saved banner:** "Bottle saved on this iPhone", unchanged.

## 9. Amount control (Bottle and Pump)

| Part | Spec |
|---|---|
| Label row | "AMOUNT" (`sectionHeader` style, 13 pt) leading. Unit toggle mL / fl oz trailing: recessed capsule, 36 visual height, each option `.frame(minHeight: 44)` with `.contentShape(Rectangle())` so the hit area is 44. Bound to the existing `@AppStorage("bottleVolumeUnit")`; Pump uses the same setting |
| Stepper | Recessed, radius 34, height 84, padding 14. Raised 56 pt circles with `minus` / `plus` (`.buttonRepeatBehavior(.enabled)`). Step 10 mL or 0.5 fl oz. Range 0 to 500 mL / 0 to 16 fl oz. Minus is disabled (opacity 0.38) when empty |
| Value | `amountValue`: `.system(size: amountSize, weight: .bold)` with `.monospacedDigit()`, `@ScaledMetric(relativeTo: .largeTitle) var amountSize = 44`. Unit at 20 pt Semibold in `textSecondary`. Empty: "Not set" at 26 pt Semibold in `textSecondary`. Tapping the value opens a decimal-pad `TextField` (repo parsing) |
| Caption | `rowSubtitle` in `textSecondary`, 8 below the stepper |
| Chips | Raised capsules, 44 tall, gap 10, `pillLabel` at 16. The suggestion chip is 1.8× wider. Selected: fill `chipFill`, text `chipGlyph`, 1.5 pt `chipGlyph` stroke. Show the pump unit once next to the preset row. mL: bottle 60, 90, 120, 150; pump 60, 90, 120. fl oz: bottle 2, 3, 4, 5; pump 2, 3, 4 |
| Clear | Text button "Clear amount", 44 tall, `textSecondary`. Hidden when empty |
| VoiceOver | Stepper and value form one adjustable element: label "Amount", value "120 milliliters" or "Not set", with `.accessibilityAdjustableAction` stepping by one step. Chips read "120 milliliters", and the suggestion "Last pump, 110 milliliters" |

Typed amounts must be positive and at most 500 mL or 16 fl oz, depending on the selected unit. Apply this limit in bottle and pump sheets and the entry editor. If a unit change puts the amount over the limit, show the hint and disable saving; do not clamp.

The editor accepts an unchanged legacy amount, even above the limit, so other fields remain editable. This limit applies only in the app. Siri and Shortcuts stay unchanged ([owner choice A](https://github.com/changelog-app/changelog/issues/303#issuecomment-7805921939)).

## 10. Copy

| Where | String |
|---|---|
| Log buttons | "Bottle", "Diaper", "Nursing", "Pump", "Stop nursing", "Stop pumping" |
| Pump menu | "Start pumping", "Log a past pump" |
| Running card | "Pumping"; "14m 10s" + "elapsed"; "Started 2:58 AM by you. Synced." |
| Bottle title | "Bottle, 120 mL formula" / "Bottle, 90 mL breast milk" / "Bottle, formula" (no amount) / "Bottle, 120 mL" (no type) / "Bottle" |
| Pump title | "Pump, 110 mL, 15 min" / "Pump, 110 mL" / "Pump, 15 min" / "Pump" |
| Timeline row time | Start time, as for nursing |
| Summary and sync | "Sunday, 14 December. 3 feeds, 2 pumps, 2 diapers, 1 in progress." / "Since 8 PM: 3 feeds, 1 pump, 3 diapers, 2 in progress." / "1 entry waiting to sync: the pump in progress" / "2 entries waiting to sync: the feed and the pump in progress" |
| Bottle sheet | "Bottle", "MILK", "Breast milk", "Formula", "AMOUNT", "Same as the last bottle", "Clear amount", "Log bottle" |
| Malformed or nonpositive amount | "Enter an amount greater than zero, or leave it blank." |
| Over-limit amount, selected unit | "Enter up to 500 mL, or leave it blank." / "Enter up to 16 fl oz, or leave it blank." |
| Pump sheet, log | "Log a past pump", "Total from both sides.", "Last: 110", "DURATION AND TIME", "Duration", "Not set", "Ended", "Now", "Log pump" |
| Pump sheet, after Stop | "Pump", "Pump saved, 14 min", "2:58 to 3:12 AM. Add the amount now or later.", "Add amount", "Not now" |
| Banners | "Pump saved on this iPhone", "Pump amount saved on this iPhone", "Already stopped by Partner at 3:10 AM", "Undo", "Couldn't save the pump" / "Your entry is kept on this screen." / "Retry" / "Discard" |
| Announcements | "Pumping stopped. Nursing continues." / "Nursing stopped. Pumping continues." / "Nursing resumed" / "Pumping resumed" |
| Siri and Shortcuts | Section 6 |
| VoiceOver | Pump button: label "Pump", hint "Start pumping or log a past pump". Stop pumping: hint "Ends and saves the pump. Nursing keeps running." while nursing runs, otherwise "Ends and saves the pump". Rows: "Bottle, 120 milliliters, formula"; "Pump, 110 milliliters, 15 minutes" |

## 11. Tokens (add to `pebble-tokens.json`)

```json
{
  "color": {
    "sheetBackground": { "light": "#F6EBD9", "dark": "#211B14", "night": "#000000" },
    "sheetTopEdge":    { "light": null, "dark": null, "night": "#7F5227" },
    "nightStopOutline": { "night": "#F0AC68" }
  },
  "size": {
    "logButtonGrid": { "height": 60, "columnGap": 12, "rowGap": 12, "glyph": 26, "glyphGap": 10, "stopGlyph": 24, "aboveTabBar": 24 },
    "runningCardGap": 12,
    "timelineSwitchInRow": { "height": 44, "leadingInset": 46 },
    "amountStepper": { "height": 84, "radius": 34, "padding": 14, "stepButton": 56, "value": 44, "unit": 20, "empty": 26 },
    "amountChip": { "height": 44, "gap": 10, "suggestionWidthFactor": 1.8, "selectedStroke": 1.5 },
    "milkToggle": { "height": 56, "padding": 4, "gap": 4, "check": 18 },
    "unitToggle": { "visualHeight": 36, "hitHeight": 44, "padding": 3, "minOptionWidth": 54 },
    "sheetRow": { "minHeight": 68, "radius": 30, "stepButton": 44 },
    "sheetPrimary": { "height": 60, "aboveSafeArea": 40, "disabledOpacity": 0.42 },
    "sheetSecondary": { "height": 48 },
    "sheetNote": { "radius": 26 }
  }
}
```

- **`nightStopOutline` is a change to §4.** At night, every Stop (Today slots, accessory) and the sheet primary use a 2 pt `stopLabel` stroke instead of the 1.5 pt `controlOutline`. Night `stopFill` against black is 1.27:1, and every night button shares `controlOutline`, so the stroke is what tells Stop apart. The new stroke is 10.8:1 on black.
- **`sheetTopEdge`:** a 1 pt line inside the sheet's top edge at night, so a black sheet separates from the dimmed black screen. It is 3.1:1 on black.

## 12. Glyph

- `assets/glyph-pump.svg`: a flange angled up-left, a short neck, and a bottle with a fill line. 24 × 24, 1.8 stroke, round caps and joins, like the other custom glyphs (§9).
- Sizes: 21 in Today chips, 18 in Timeline chips, 26 on log buttons.
- Check it against Bottle and Nursing at minimum brightness on device.
- The menu uses SF Symbols `play.fill` and `plus`. Sheets use `xmark`, `minus`, `plus` and `checkmark`. Undo uses `arrow.uturn.backward`.
- Stops in layout B and in the accessory use the session glyph (`glyph-nurse` or `glyph-pump`), not `stop.fill` (change to §9 "Stop").

## 13. Contrast (new pairs)

| Pair | Target | Light | Dark | Night |
|---|---|---|---|---|
| Primary text on sheet background | 7:1 | 12.9 | 14.4 | 9.7 |
| Secondary text on sheet background | 4.5:1 | 6.4 | 8.2 | 5.9 |
| Selected milk option text on raised | 7:1 | 14.4 | 13.5 | 9.7 |
| Unselected option text on recessed | 4.5:1 | 5.8 | 9.3 | 5.4 |
| Selected chip text on `chipFill` | 4.5:1 | 6.6 | 7.5 | 8.3 |
| Night Stop stroke on black | 3:1 | n/a | n/a | 10.8 |
| Night sheet top edge on black | 3:1 | n/a | n/a | 3.1 |

- **Menus:** Nursing, Diaper and Pump menus are system menus. With `.preferredColorScheme(.dark)` at night (§2) they render dark with near-white labels, not amber. This is a known limit, as the night mockup shows.

## 14. Notes for Core (suggestion, implementer's call)

```swift
public enum MilkType: String, Codable, CaseIterable, Sendable { case breastMilk, formula }

case bottle(amount: Volume?, milk: MilkType?)        // old backups decode with milk = nil; add a JSONBackup test
case pumpStart
case pumpStop(startID: UUID)                          // acts only if startID is still open; first stop wins
case stopUndone(stopID: UUID)                         // "Undo": reopens the session that stop closed
case pumpAmount(stopID: UUID, amount: Volume)         // "Add amount"; append-only like nursingSwitch; latest wins
case pump(amount: Volume?, duration: TimeInterval?)   // "Log a past pump"; event date = end time
```

- **Open sessions:** derive them per kind (an open nursing start, an open pump start), not as one "current session". At most one open session per kind; starting a kind that is already open is refused. A "Both" stop writes both stops in one transaction.
- **Amounts** attach to the saved pump's ID, never to "the latest pump".
- **Huckleberry import:** use the pump amount from Start Condition in its original unit. End Condition can repeat that amount; do not add it twice. Keep duration when End is present. Bottle rows map to Breast milk or Formula only when the CSV says so; otherwise there is no milk type.
- **Local journal version:** omit caregiver attribution and sync status. Today and Timeline share the same open sessions. Show the next-feed estimate on Today when enabled.

## Files

- `mockups/pump/quicklog-{light,night}-{idle,nursing,pumping,both}.png`
- `mockups/pump/timeline-{light,night}.png`, `mockups/pump/timeline-night-both.png`
- `mockups/pump/{bottle-sheet,pump-sheet,pump-menu}-{light,night}.png`
- `assets/glyph-pump.svg`
