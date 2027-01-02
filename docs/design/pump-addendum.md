# Pebble addendum: Pump and bottle milk type

Extends [`pebble-spec.md`](pebble-spec.md). Section numbers (§) refer to that file. Values not listed here are unchanged. Mockups are in `mockups/pump/`. All data shown is synthetic.

**No pumping timer since [#807](https://github.com/changelog-app/changelog/issues/807)**: Pump works like Bottle. Tap, enter, save.
Mockups showing "Pumping", "Stop pumping" or the Pump menu are history.

**A pump's time is its start since #985** ([owner](https://github.com/changelog-app/changelog/issues/985#issuecomment-8299289237), choice B in chat 2027-01-01). Nothing is saved that nobody entered:
without a length only the start. Storage keeps end + length (§14).

<img src="mockups/pump/quicklog-light-idle.png" width="170"> <img src="mockups/pump/quicklog-night-idle.png" width="170"> <img src="mockups/pump/quicklog-light-nursing.png" width="170">

## 1. Decisions (owner)

- **Pump** is a first-class Quick log action, logged once finished. It never starts, stops or counts a timer.
- **Only nursing runs a timer.** A pump can be logged while nursing runs.
- **Older entries stay.** Pumps timed by older versions keep time, duration and amount. One still running at the update becomes a finished pump at its start, without amount or duration, editable. Its Lock Screen card ends when the app next runs.
- **A pump entry** has a total amount (optional), a duration (optional) and a start time. No side.
- **A bottle** gets an optional milk type, Breast milk or Formula, remembered per device. There is no "Mixed".
- **Pumps are not feeds.** They don't count toward "feeds", don't feed the next-feed estimate and don't appear in Care times. Bottles of either milk type are feeds.
- **Reminder:** optional, one local notification a set time after the last pump started, and the next pump on Today ([pump reminder](pump-reminder-addendum.md), owner 2027-01-01, not built yet).
- **Out of scope:** diaper size, color and consistency.
- **Layout B:** a 2 × 2 grid of capsules, with Stop nursing in Nursing's own slot.

## 2. Today log buttons

Replaces "Log buttons" in §10 and §11, and the "log buttons are not capsules" rule in §7. Single-line, capsule buttons follow the §7 capsule rule.

| Item | Value |
|---|---|
| Grid | Up to 2 columns × 2 rows, a third full-width row once Growth is on (#839), 12 pt gaps, 16 pt side margins. A hidden button's partner spans its row. Two or fewer shown share one row |
| Button | `Capsule()`, height 60, `.pebbleRaised` (§4). Leading glyph 26, gap 10, label `logButtonLabel` |
| Row 1 | Bottle, Diaper by default. Order and visibility follow Settings › Log buttons ([settings addendum](settings-addendum.md) §2, §7); hidden buttons: [quick-log addendum](quick-log-addendum.md) §5.1 |
| Row 2 (lowest without Growth) | **Nursing** left, **Pump** right by default. Slots follow the user's order (settings addendum §2, §7). While nursing runs, Nursing leaves the grid; three left form one row |
| Stop | Above the tabs on every page, with Switch ([bottom bar §C](bottom-bar-addendum.md#c-what-stays-reachable-pebble-11-1516)), also when Nursing is hidden: `stopFill`, then the **nursing glyph** (24, in `stopLabel`) and "Stop nursing" (`logButtonLabel` size, `stopLabel` color). `stop.fill` is not used here. |
| Block height | 204 pt for three rows, 132 pt for two, 60 pt for one. Ends 8 pt above the footer |
| Pinning | Reserve the measured dock height plus `Pebble.Spacing.sectionGapToday`. Use `.safeAreaInset(edge: .bottom)` with `.scrollEdgeEffectStyle(.soft, for: .bottom)` (§10). At AX sizes, give the pinned timer controls their own space below the scroll view. Every row must scroll fully clear of the dock |

Default order: idle Bottle, Diaper / Nursing, Pump. Nursing runs: Bottle, Diaper, Pump in one row.

Behavior:
- **Nursing** opens the Nursing sheet ([quick log §4.4](quick-log-addendum.md#44-taps-d19)).
- **Pump** opens the Pump sheet at once (section 7). Long press opens its [ring](quick-log-addendum.md#32-rings-per-kind).
- **Stop** ends nursing at the tap time (§16 rule, unchanged).
- **Slot swap:** in light and dark, use a spring (0.35 s, damping 0.9) with an opacity transition per slot. Swap without animation with Reduce Motion, VoiceOver or Switch Control.
- **VoiceOver order:** slot order, row by row (Bottle, Diaper, then the left and right slots by default). After a non-radial start saves, post `.layoutChanged` for the visible Stop once it joins a window. Label: "Stop nursing", never just "Stop".
- **AX sizes** (§15): pin Stop nursing and Switch above the tab bar. Stack them when they do not fit side by side. The other shown buttons and available starts stay in the scroll view, in slot order.
- **Glyphs:** the table gives base sizes. Scale Today glyphs up to the caps in Pebble spec §8.
- **Large non-AX sizes** (xLarge to xxxLarge): labels may wrap to 2 lines. The height grows from 60 to fit, and both slots in a row share the height.

## 3. Today running cards and tray

- **Nursing card:** unchanged, including its Switch pill.
- **Idle:** the "Last feed" card is unchanged. It shows nursing or bottle, never pump.
- **Tray:** gone since the [one main screen](main-screen-addendum.md), which shows only the last diaper. Before: the latest Nursing, Bottle, Pump and Diaper entries in that order, minus any kind shown in a card above:
  - 3 rows, nursing or idle.
  - Fewer if a kind has no entries yet.
  - Pump row title: "Pump, 110 mL, 15min". Subtitle: "1h 6min ago, by you", measured from the end time (owner chat, 2026-12-21; before #985).
- **With nursing running,** the record rows can start below the fold. Scroll to read them above the dock. Don't shrink the timer card to fit.
- **Estimate:** hidden while nursing runs. Scroll to read the full estimate above the dock.

## 4. Stopping, in the app

- **Stop nursing:** unchanged (§16), plus Undo (below).
- **Undo stop:** a mistaken Stop must be reversible.
  - After Stop nursing, the [saved message](saved-message-addendum.md) has "Undo" and "Edit" for 8 s.
  - Undo reopens the same session (same start ID, timer continues from the original start), closes the message, and fires `.success` after the commit. VoiceOver announces "Nursing resumed".
  - After the banner is gone, fix mistakes in the entry's [edit drawer](quick-log-addendum.md#61-edit-an-entry-882).
- **Stale or duplicate stops are harmless:** each Stop carries its start ID and acts only while that session is open.
  For a known prior stop, keep the existing feedback and skip the success haptic.
  Running timers stay on the device that started them.
- **VoiceOver:** never announce elapsed seconds on a timer.

## 5. Timeline

[Main screen](main-screen-addendum.md) and [bottom bar](bottom-bar-addendum.md) replace this section's running row, Switch and accessory:
one nursing band at the top of Today, Stop nursing and Switch above the tabs, no Pump beside them.
The rest is history.

- **Running row:** nursing only. Show chip, title, elapsed time and start time.
  No sync icon or text on it. Running timers never count as unsent.
  For finished pumps, use the [unsent Timeline row rule](pebble-spec.md#timeline-row).
- **Switch** always lives in the nursing running row on Timeline, as a full-width raised capsule, 44 tall, under the start time, inset 46 from the leading edge to align with the text. It is no longer in the Timeline accessory (change to §11 "Bottom accessory"). Today keeps Switch in the nursing card except at AX sizes, where it stays pinned with Stop.
- **Bottom accessory** (`.tabViewBottomAccessory`, 60 tall, inner padding 7, gap 8) mirrors Today's low row: while nursing runs, Stop nursing left, Pump right.

| Running | Left half | Right half |
|---|---|---|
| Nursing | **Stop nursing** | Pump (outlined, opens the Pump sheet) |

- **Capsules:** 46 tall. Stop is `stopFill` plus the nursing glyph (17) and label in `stopLabel`. Start is outlined with a 1.5 pt `estimateOutline`, no fill, session glyph in `logButtonGlyph`, label in `textPrimary`.
- **AX sizes:** the accessory shows only Stop nursing; Pump stays on Today.
- **Day summary:** "3 feeds, 2 pumps, 2 diapers, 1 in progress.". Use "1 pump" for one, and omit the pumps part when there are none.

## 6. Siri and Action button

Rule: **never stop a session by guessing.** Every reply comes after the save commits. Each stop acts on the session IDs observed when the intent resolved; a session closed in the meantime is skipped.

| Intent (App Intents) | Nursing off | Nursing runs |
|---|---|---|
| `StopNursingIntent` "Stop nursing" | "Nursing isn't running." | Stops it |
| `StopTimerIntent` "Stop timer" | "Nothing is running." | Stops it, no question |

**"Log a pump"** (`LogPumpIntent`) takes optional Amount, Duration, Ended, Started. Reply stays "Pump saved."

| Given | Saved |
|---|---|
| Duration, with Ended or nothing | Ended, or now, with that length |
| Started + Duration | Start, with that length. End in the future: refused |
| Started, no Duration | Only the start |
| Ended or nothing, no Duration | Only the start: last length counted back, as in §7 |
| Started + Ended | Refused: "Give either Started or Ended." |

Time overlaps another pump → refused with the reason, also a counted-back one. Never shortened or moved.

"Start pumping" and "Stop pumping" are gone (#807).

- **Replies** (`IntentDialog`):
  - "Nursing stopped. 14 min."
  - On failure: "Couldn't save. Open Changelog to try again."
- **Action button:** the user assigns one intent in Settings. Recommend the named intents.
- **App Shortcuts phrases:** "Stop nursing in \(.applicationName)", "Stop timer in \(.applicationName)".

## 7. Pump sheet

Shared: [quick-log §4.3](quick-log-addendum.md#43-sized-to-content-d13) governs detents and primary placement. Keep the drag indicator, sheet background with light-mode grain, and 16 pt side margins.

**Log mode**, title "Pump". Same sheet from Today, "+" and widget:
- **Close:** a leading 44 pt glass circle with `xmark` (label "Cancel").
- **Amount control:** see section 9. Starts at last pumped amount, shown in the selected unit. None yet, or over the unit's limit: "Not set".
  - Fill once, when the journal is ready. Refresh, sync, or unit switch never refills a changed or emptied amount.
- **DURATION:** Recessed row, radius 30, min height 68. Starts at "Not set", also when an older pump has a length. The first + sets 10 min. − at 1 min → "Not set". Step 1 min, range 1 to 90, with repeating 44 pt buttons.
- **STARTED:** Use the [time stepper and inline wheel](quick-log-addendum.md#41-when-stepper-d8).
  - Begins at now minus the last entered length: newest pump by start with one, whole minutes, 1 to 90 (`Summary.lastPumpLength`).
    None: 15 minutes.
  - Start untouched + length → pump ends now, start moves. Length cleared → counted-back start again.
  - Start set by hand → stays.
  - Can't end in the future. Prefilled start can overlap the last pump: −, + and wheel stay usable, "Log pump" is off until it fits.
- **Primary:** "Log pump" (`stopFill` capsule, height 60, label `logButtonLabel` in `stopLabel`). It's enabled with or without an amount.
- **On commit:** dismiss, show "Pump saved, 90 mL" with Undo and Edit on Today ([quick log §3.8](quick-log-addendum.md#38-after-a-save-on-today-banner-with-undo-and-edit)), "Pump saved" elsewhere, and fire `.success`.
- Available while nursing runs.

**Missing amount:** no sheet of its own since the [one main screen](main-screen-addendum.md) dropped the last-pump row.
Tap the pump's entry on Today and add the amount in the [edit drawer](quick-log-addendum.md#61-edit-an-entry-882). It attaches to the same pump by ID.

## 8. Bottle sheet

Extends the existing `BottleEntrySheet`. Title "Bottle", same sheet shell as section 7. The primary stays "Log bottle" (`saveBottle`).

- **Section label** "MILK", then a two-option control "Breast milk" / "Formula":
  - Recessed capsule, height 56, inner padding 4, gap 4.
  - The selected option is a raised capsule with `checkmark` 18 and `textPrimary`. Unselected options are `textSecondary`.
  - Build it custom: two buttons with `.isSelected` in a container labeled "Milk".
  - Selection is optional: none on first use. Second tap on the selected option removes it. Read the last bottle's milk type from the protected journal ([owner choice B](https://github.com/changelog-app/changelog/issues/243#issuecomment-7734191079)). Do not copy it to `UserDefaults`.
- **Amount control** (section 9):
  - Prefill with the last bottle amount only if valid in the selected unit. Otherwise leave the amount blank.
- Disable "Log bottle" for malformed, nonpositive or over-limit input. Show the matching inline hint from section 10. Blank is valid.
- **Saved banner:** "Bottle saved".

## 9. Amount control (Bottle and Pump)

| Part | Spec |
|---|---|
| Label row | "AMOUNT" (`sectionHeader` style, 13 pt) leading. Unit toggle mL / fl oz trailing: recessed capsule, 36 visual height, each option `.frame(minHeight: 44)` with `.contentShape(Rectangle())` so the hit area is 44. Bound to the existing `@AppStorage("bottleVolumeUnit")`; Pump uses the same setting |
| Stepper | Recessed, radius 34, height 84, padding 14. Raised 56 pt circles with `minus` / `plus` (`.buttonRepeatBehavior(.enabled)`). Step 10 mL or 0.5 fl oz. Range 0 to 500 mL / 0 to 16 fl oz. Minus is disabled (opacity 0.38) when empty |
| Value | `amountValue`: `.system(size: amountSize, weight: .bold)` with `.monospacedDigit()`, `@ScaledMetric(relativeTo: .largeTitle) var amountSize = 44`. Unit at 20 pt Semibold in `textSecondary`. Empty: "Not set" at 26 pt Semibold in `textSecondary`. Tapping number or unit types in place: decimal pad (repo parsing), number selected, 3 pt `runBar` underline. Size, color, unit, − and + stay put |
| Typing | No Done, no Clear. Value counts while typed. Tap on empty space, scroll or any control ends typing; that control acts at once, Log included. Emptied and left: "Not set" |
| Reason | `rowSubtitle` with `exclamationmark.circle`, 8 below the stepper, at most accessibility2 so number and reason both fit above the keyboard. Shows at once; lone "0" waits until left |
| VoiceOver | Number is one adjustable element: label "Amount", value "120 milliliters" or "Not set", with `.accessibilityAdjustableAction` stepping by one step. Activating starts typing in field "Amount", reason as hint. Escape ends typing, drawer stays |

Typed amounts must be positive and at most 500 mL or 16 fl oz, depending on the selected unit. Apply this limit when logging and editing. If a unit change puts the amount over the limit, show the hint; do not clamp. Logging is off then; an edit isn't saved.

The edit drawer accepts an unchanged legacy amount, even above the limit, so other fields remain editable. This limit applies only in the app. Siri and Shortcuts stay unchanged ([owner choice A](https://github.com/changelog-app/changelog/issues/303#issuecomment-7805921939)).

## 10. Copy

| Where | String |
|---|---|
| Log buttons | "Bottle", "Diaper", "Nursing", "Pump", "Growth", "Stop nursing" |
| Bottle title | "Bottle, 120 mL formula" / "Bottle, 90 mL breast milk" / "Bottle, formula" (no amount) / "Bottle, 120 mL" (no type) / "Bottle" |
| Pump title | "Pump, 110 mL, 15min" / "Pump, 110 mL" / "Pump, 15min" / "Pump" |
| Timeline row time | Start time, as for nursing |
| Summary | "Sunday, 14 December. 3 feeds, 2 pumps, 2 diapers, 1 in progress." / "Since 8 PM: 3 feeds, 1 pump, 3 diapers, 2 in progress." |
| Bottle sheet | "Bottle", "MILK", "Breast milk", "Formula", "AMOUNT", "WHEN", "Log bottle" |
| Malformed or nonpositive amount | "Enter an amount greater than zero, or leave it blank." |
| Over-limit amount, selected unit | "Enter up to 500 mL, or leave it blank." / "Enter up to 16 fl oz, or leave it blank." |
| Pump sheet, log | "Pump", "DURATION", "Duration", "Not set", "STARTED", "15min ago", "Log pump" |
| Pump doesn't fit | "A pump can't end in the future. Start earlier or shorten the duration." / "Overlaps the pump that started 2:11 PM." |
| Pump sheet, add amount | "Pump", "Add amount" |
| Banners | "Pump saved", "Pump amount saved", "Already stopped by Partner at 3:10 AM", "Undo", "Couldn't save the pump" / "Your entry is kept on this screen." / "Retry" / "Discard" |
| Announcements | "Nursing resumed" |
| Siri and Shortcuts | Section 6 |
| VoiceOver | Pump button: label "Log pump". Rows: "Bottle, 120 milliliters, formula"; "Pump, 110 milliliters, 15 minutes" |

## 11. Tokens (add to `pebble-tokens.json`)

```json
{
  "color": {
    "sheetBackground": { "light": "#F6EBD9", "dark": "#211B14" }
  },
  "size": {
    "logButtonGrid": { "height": 60, "columnGap": 12, "rowGap": 12, "glyph": 26, "glyphGap": 10, "stopGlyph": 24, "aboveTabBar": 24 },
    "runningCardGap": 12,
    "timelineSwitchInRow": { "height": 44, "leadingInset": 46 },
    "amountStepper": { "height": 84, "radius": 34, "padding": 14, "stepButton": 56, "value": 44, "unit": 20, "empty": 26 },
    "milkToggle": { "height": 56, "padding": 4, "gap": 4, "check": 18 },
    "unitToggle": { "visualHeight": 36, "hitHeight": 44, "padding": 3, "minOptionWidth": 54 },
    "sheetRow": { "minHeight": 68, "radius": 30, "stepButton": 44 },
    "sheetPrimary": { "height": 60, "disabledOpacity": 0.42 },
    "sheetSecondary": { "height": 48 },
    "sheetNote": { "radius": 26 }
  }
}
```


## 12. Glyph

- `assets/glyph-pump.svg`: a flange angled up-left, a short neck, and a bottle with a fill line. 24 × 24, 1.8 stroke, round caps and joins, like the other custom glyphs (§9).
- Sizes: 21 in Today chips, 18 in Timeline chips, 26 on log buttons.
- Check it against Bottle and Nursing at minimum brightness on device.
- Sheets use `xmark`, `minus`, `plus` and `checkmark`. Undo uses `arrow.uturn.backward`.
- Stop uses `glyph-nurse`, not `stop.fill` (change to §9 "Stop").

## 13. Contrast (new pairs)

| Pair | Target | Light | Dark |
|---|---|---|---|
| Primary text on sheet background | 7:1 | 12.9 | 14.4 |
| Secondary text on sheet background | 4.5:1 | 6.4 | 8.2 |
| Selected milk option text on raised | 7:1 | 14.4 | 13.5 |
| Unselected option text on recessed | 4.5:1 | 5.8 | 9.3 |
| Selected chip text on `chipFill` | 4.5:1 | 6.6 | 7.5 |

## 14. Notes for Core (suggestion, implementer's call)

```swift
public enum MilkType: String, Codable, CaseIterable, Sendable { case breastMilk, formula }

case bottle(amount: Volume?, milk: MilkType?)        // old backups decode with milk = nil; add a JSONBackup test
case pumpStart                                        // older versions only; still decoded
case pumpStop(startID: UUID)                          // older versions; written only when a conversion line is too long
case stopUndone(stopID: UUID)                         // "Undo": reopens the session that stop closed
case pumpAmount(stopID: UUID, amount: Volume)         // "Add amount"; append-only like nursingSwitch; latest wins
case pump(amount: Volume?, duration: TimeInterval?)   // event date = end time; without a duration, the start people see
```

- **Open sessions:** nursing only on screen. An open pump start of this phone converts before load ([ARCHITECTURE](../ARCHITECTURE.md)); starting nursing while it runs is refused.
- **Amounts** attach to the saved pump's ID, never to "the latest pump".
- **Huckleberry import:** use the pump amount from Start Condition in its original unit. End Condition can repeat that amount; do not add it twice. Keep duration when End is present. Bottle rows map to Breast milk or Formula only when the CSV says so; otherwise there is no milk type.
- **Local journal version:** omit caregiver attribution and sync status. Show the next-feed estimate on Today when enabled.

## Files

- `mockups/pump/quicklog-{light,night}-{idle,nursing,pumping,both}.png`
- `mockups/pump/timeline-{light,night}.png`, `mockups/pump/timeline-night-both.png`
- `mockups/pump/pump-menu-{light,night}.png`
- `assets/glyph-pump.svg`
