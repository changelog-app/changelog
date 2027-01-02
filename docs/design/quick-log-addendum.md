# Pebble addendum: Quick log shortcuts

Extends [`pebble-spec.md`](pebble-spec.md), [`pump-addendum.md`](pump-addendum.md) and [`settings-addendum.md`](settings-addendum.md). Section numbers (§) refer to `pebble-spec.md`; "pump §" and "settings §" to those addenda.
- **Adds:** radial quick log on Today's log buttons (section 3), a WHEN stepper in log sheets (section 4), sheets sized to content (section 4.3), hidden log buttons (section 5), and a "+" log-anything picker (section 6).
- **Unchanged:** Stop semantics (§16, pump §4), Timeline rows, widgets except section 5.4.
- **Taps:** every log button opens its sheet ([#831](https://github.com/changelog-app/changelog/issues/831), section 4.4).
- **Not here:** the Settings pages (Log buttons, Time shortcuts) are in settings §7 and §8. Section 9 lists the values this design reads.

**Status: confirmed by the owner 2026-12-19.** Ring T2 "Slim band", WHEN stepper, rows keep their place when a button is hidden, "+" beside the tabs since the [bottom bar](bottom-bar-addendum.md). Decisions are in section 1.

**Mockups:** in `mockups/quick-log/`.
- Phone frames: iPhone 17, 402 × 874 pt at 3x. Boards: 1.25x.
- **Synthetic data only.** Light: 2:41 PM; last feed nursing left, ended 1:21 PM; bottle 120 mL formula 2 h 5 min ago by Partner; pump 90 mL, 15 min; diaper wet 45 min ago. Night: 3:12 AM; last feed nursing right, 2:50 to 3:04 AM.
- Today shows no storage wording ([#446](https://github.com/changelog-app/changelog/issues/446)): "At 1:21 PM.", banner "Wet diaper saved".

<img src="mockups/quick-log/radial-diaper-ring2-light.png" width="170"> <img src="mockups/quick-log/radial-bottle-ring2-night.png" width="170"> <img src="mockups/quick-log/sheet-diaper-light.png" width="170"> <img src="mockups/quick-log/plus-picker-night.png" width="170">

## 1. Decisions

| # | Decision | Source |
|---|---|---|
| D1 | "Ago" times on diaper, bottle, nursing (finished feed), pumping, and the nursing timer start. Notes keep their date picker. Growth: [Earlier date](growth-entry-addendum.md#d-earlier-date-1112-16) | owner, chat 2026-12-19 |
| D2 | Radial time ring values 5, 15 and 30 min by default, from Settings › Time shortcuts (settings §8) | owner, chat 2026-12-19 |
| D3 | Bottle and Pump ring: amount first, then time | owner, chat 2026-12-19 |
| D4 | Bottle milk type: last used; fix with Edit from the banner. Not chosen: a milk-type ring | owner, chat 2026-12-19 |
| D5 | Nursing ring: release on a side starts that side's timer; the time ring backdates the start | owner, chat 2026-12-19 |
| D6 | Diaper ring: the three `DiaperKind` cases | owner, chat 2026-12-19 |
| D7 | Time ring on by default, with a switch in Settings (settings §8) | owner, chat 2026-12-19 |
| D8 | Sheets: a WHEN **stepper**. Not chosen: a pill row, a segmented control | owner, chat 2026-12-19 |
| D9 | Hidden buttons: rows keep their place; a hidden button's row partner spans the row, so a Stop never moves. Not chosen: refill in order, one row of tiles | owner, chat 2026-12-19 |
| D10 | "+" at every scroll depth; first in Today's toolbar, now in the tab bar, also on Settings ([bottom bar §A](bottom-bar-addendum.md#a-when-does--appear-pebble-1011)). Not chosen: a slot among the log buttons, a floating button | owner, chat 2026-12-19 |
| D11 | Hiding a button removes it from Today's log buttons and the Quick log widget's Settings defaults. "+" and Siri log every kind | owner, chat 2026-12-19; widget slots in [§5.4](#54-quick-log-widget-widgets-addendum-6) |
| D12 | Rings, not floating circles: a band with notches; ring 2 concentric outside ring 1 | owner, chat 2026-12-19 |
| D13 | Log sheets sized to content; Log sits right under the content | owner, chat 2026-12-19 |
| D14 | Settings › Time shortcuts feed the radial time ring only. The sheet stepper steps 5 min | derived from owner's P3 pick, chat 2026-12-19 |
| D15 | The widget reads hidden buttons from an App Group `UserDefaults` key, not `WidgetSnapshot` | coordinator call under owner delegation (#79, 2026-12-15) |
| D16 | Long-press on a running Stop: the time ring only | coordinator call under owner delegation (#79, 2026-12-15) |
| D17 | At least one log button stays shown (settings §7) | coordinator call under owner delegation (#79, 2026-12-15) |
| D18 | Undo of an open start and the past-feed write are implementer checks (section 12, Q6 and Q7) | owner, chat 2026-12-19 |
| D19 | Diaper and Nursing taps open the sheet, no menu. Replaces menus ending with "Earlier…" (owner, chat 2026-12-19) | [#831](https://github.com/changelog-app/changelog/issues/831) |
| D20 | Ring style **T2 "Slim band"**: 10 pt notched band, text-only segments ("Wet", "120", "15min"), the choice filled, no circles. Not chosen: T1 hairline, T3 text on arc. Comparison: `mockups/quick-log/radial-compare.png`. #655 aligns time labels with the readout. | owner, chat 2026-12-19 |
| D21 | WHEN stepper: − moves earlier; + moves later. Replaces the original §4.1 mapping | owner, chat 2026-12-20 ([#493](https://github.com/changelog-app/changelog/issues/493)) |

**Order and D9.** Settings §7 lets people order the buttons. Slots are pairs in that order (1–2, 3–4); D9 applies within those rows (section 5.1).

## 3. Radial quick log

<img src="mockups/quick-log/radial-diaper-light.png" width="600"><br><img src="mockups/quick-log/radial-diaper-night.png" width="600">

One motion: press a log button on Today, hold, drag onto a segment of ring 1, optionally keep dragging out onto ring 2, release.

### 3.1 Trigger and thresholds

| Value | Spec |
|---|---|
| Hold | `UILongPressGestureRecognizer` on each `UIButton`: 0.35 s, 10 pt allowable movement before recognition |
| Tap | Under 0.35 s: opens the sheet; Stop stops |
| Origin | The touch-down point, not the button centre |
| Cancel (hub) | `d` < 34 |
| Ring 1 zone | 34 ≤ `d` < 110 (labels at 66, band drawn 88–98) |
| Ring 2 zone | `d` ≥ 110, no outer limit (labels at 120, band drawn 142–152). Hysteresis ±4: enter at 114, leave at 106 |
| Angular hysteresis | 4° at each segment boundary |
| Outside the fan | More than 10° past the outer segments: nothing active |
| Commit | On release. The readout (section 3.7) says exactly what release does |
| Off when | VoiceOver or Switch Control runs; the journal isn't `.ready`; the button is disabled |

**Tap.** All slots use the shared `UIButton` hold control. Its primary action
opens the sheet or stops the timer. A recognized hold cancels the tap. Button identifiers stay unchanged.

### 3.2 Rings per kind

| Button | Ring 1, left to right | Ring 2 | Release on ring 1 | Release on ring 2 |
|---|---|---|---|---|
| Diaper | Wet, Dirty, Mixed | 5min, 15min, 30min | Diaper now | Diaper at now − Δ |
| Bottle | Last amount with a smaller and larger choice, or three [custom shortcuts](bottle-step-addendum.md) | 5min, 15min, 30min | Bottle, chosen amount, last milk type, now | Same at now − Δ |
| Nursing | Left, Both, Right | 5min, 15min, 30min | Timer starts now | Timer starts at now − Δ |
| Pump | Last pumped amount with one step less and more, like Bottle ([#807](https://github.com/changelog-app/changelog/issues/807)). None yet: 60, 90, 120 mL (2.5, 3, 3.5 fl oz). No custom shortcuts | 5min, 15min, 30min | Finished pump, chosen amount, ended now. Saves only its start: last length counted back ([pump §7](pump-addendum.md#7-pump-sheet)) | Same, ended now − Δ |
| Stop nursing | 5min, 15min, 30min | none | Stop with end at now − Δ | n/a |

- **Left sits left, Right sits right** on the nursing ring.
- **Last-used marker:** the choice equal to the last bottle (or pump) amount gets a 5 pt dot. No exact match, no dot.
- **Ring 2 values** come from Settings › Time shortcuts: three values, default 5, 15, 30, sorted shortest first (settings §8).
- **Time ring off:** ring 2 never shows; release on ring 1 logs now. Long-press on Stop acts as a tap.
- **Pump amounts** belong to the ring (`RadialSlot`). Pump sheet has no amount row.
- **Pump tap** opens its sheet; its ring logs a finished pump. No timer (#807).
- **Bottle milk type (D4):** `store.lastMilkType`, nil if none. The readout names it before release ("120 mL formula · 15 min ago"); the banner names it after ("Bottle saved, formula"). Wrong type: Edit, then Milk, then Save.

### 3.3 Geometry

<img src="mockups/quick-log/radial-more-light.png" width="600">

| Part | Default | AX sizes (× 1.42) |
|---|---|---|
| Hub (cancel) | radius 34; dashed ring drawn at 28 | 48 / 40 |
| Ring 1 | labels centred at r 66; band 88–98 (10 thick) | labels 94; band 125–139 |
| Ring 2 | labels centred at r 120; band 142–152 | labels 170; band 202–216 |
| Ring 1 segment | 46° (2–3 choices), 38° (4); minimum 34° | Same |
| Ring 2 segment | 32° | Same |
| Notch | 3.5 pt parallel gap between band segments; 3 pt segment corners | 5 / 4.3 |
| Labels | Text only: "Wet", "Dirty", "Mixed", "Left", "Both", "Right", "120", "15min". Ring 1 16 Semibold; ring 2 and stop labels 15 Semibold. Upright, `textPrimary`. Hours and minutes wrap between units. Selected stop labels change weight, not size. | 23 / 21, capped there |
| Last-used marker | 5 pt dot under the matching amount label | 7 pt |
| Target | Hit areas are angular wedges across the whole zone. Arc at the band: ring 1 ≥ 61 pt (38°), ring 2 ≥ 61 pt; at the labels ring 1 ≥ 44 pt (38° at r 66) | Larger |
| Reach | Rings end at r 152 | 216 |
| Safe frame | Screen inset 8; below the status bar; above the bottom bar | Same |

**Placement** (deterministic, once when the ring opens):
1. Preferred centre: 90° (up) if the origin is below the screen's middle, else −90° (down). Log button origins open up; AX rows near the top open down.
2. Ring 1: rotate the centre from the preferred angle in 0.5° steps, alternating sides, until the band's outer edge (r 98, or the label extent if larger) fits the safe frame. If none fits, shrink segments by 2° (minimum 34°) and retry.
3. Ring 2: per ring 1 segment, its own arc centred on that segment's angle. Rotate until the arc and labels fit without label overlap. Near a side, ring 2 turns inward.
4. List segments left to right by screen x. Labels stay upright.
5. **Full ring** only if every segment of both rings fits around the origin at 360°/n. Never true for Today's docked log buttons on iPhone.

```swift
// angle 0° = +x, counter-clockwise; screen y grows down
func point(_ o: CGPoint, _ r: CGFloat, _ deg: Double) -> CGPoint {
  CGPoint(x: o.x + r * cos(deg * .pi / 180), y: o.y - r * sin(deg * .pi / 180))
}
```

### 3.4 Hit testing

1. `d` = distance from the origin, `θ` = angle.
2. `d` < 34: **cancel**. Ring 1 dims to 35 %; a raised 44 pt hub with "✕" replaces the dashed ring.
3. Ring 1 zone: the active segment is the one whose span contains `θ`, extended 10° past the outer ends. Otherwise nothing.
4. Ring 2 zone: ring 1 **locks** on its last active segment (if none, the nearest). The active ring 2 segment is the one containing `θ`, plus 10° at the ends. None: release logs ring 1 at now; the readout says "now".
5. Back below 106: ring 1 unlocks.
6. **Disabled segments** (section 3.10) never become active. Hovering one shows the reason in the readout; release there cancels.

### 3.5 Motion and haptics

| What | Light, dark | Reduce Motion |
|---|---|---|
| Ring opens | Arcs sweep out from the hub, radius from 0.6 ×, `.spring(response: 0.28, dampingFraction: 0.82)` | Fade in place, 0.12 s |
| Segment becomes active | Fill and weight change, 0.12 s | No duration |
| Ring 2 preview to live | Dashed outline to filled band, 0.12 s | Same |
| Release or cancel | Fade 0.18 s | 0.12 s |

| Event | SwiftUI |
|---|---|
| Ring opens (hold recognised) | `.sensoryFeedback(.impact(weight: .medium), trigger: ringOpened)` |
| Active segment changes, including into the hub | `.sensoryFeedback(.selection, trigger: activeSegment)` |
| Hover a disabled segment | None |
| Release on a segment | None until the write commits, then `.success` (§13) |
| Release in the hub or outside | None |
| Save failed | `.warning` (§13) |

### 3.6 Ring style (D20)

<img src="mockups/quick-log/radial-compare.png" width="560">

- Each ring is a 10 pt band split into segments by 3.5 pt notches. Labels sit upright just inside the band.
- Text only. Time labels use the readout's compact duration without “ago”. “1h 30min” wraps to two lines. Volume units stay in the readout.
- The selection is the filled segment and a heavier label. Nothing is circled.
- Sequences: `mockups/quick-log/radial-{diaper,bottle,nursing,pump}-{light,night}.png`.

### 3.7 States and colours

| State | Band segment | Label |
|---|---|---|
| Idle | `radialChipOutline` at 45 % (decorative) | `textPrimary`, Semibold |
| Active | `runBar`, solid | `runBar`, Heavy, +2 pt |
| Locked (ring 1 while ring 2 is in use) | `radialScrim` fill, 1.8 pt `textPrimary` outline | `textPrimary`, Bold |
| Preview (ring 2 before the finger reaches it) | `radialScrim` fill, 1.4 pt dashed [3, 3] `estimateOutline` | `textSecondary`, Medium, 85 % |
| Disabled | As preview | `textSecondary` at 60 %, struck through |
| Hub | Dashed [3, 4] `textSecondary` circle at r 28, 50 % (90 % in cancel) | n/a |

- **Selection without circles:** the filled segment plus a heavier, larger label.
- **Scrim:** full screen, `radialScrim`. Content under it reads at about 1.1:1.
- **Held button:** pressed face above the scrim (§4). Content moves to the
  wider lane beside the hub. Try glyph and label, then label alone, then two
  lines, then glyph alone. No truncation or text shrinking. Hub stays at
  touch-down. Spoken button label stays unchanged.
- **No shadows** on the arcs, in any palette.
- **Readout:** raised capsule, min 44 tall, centred, 14 above the top of the visible rings. Text only: `headline` "Wet diaper" + `textSecondary` " · 15min ago". AX sizes wrap, capped at AX3, and the readout goes under the rings when they open down.
- **No finger marker** in the shipped UI; the finger covers the touch point.

### 3.8 After a save on Today: banner with Undo and Edit

- One [saved message](saved-message-addendum.md) for bottle, diaper, nursing start, stop and side switch, past feed, pump, growth, note: from ring, drawer, sheet or Stop, on every page.
- Title + detail (§11), 44 pt capsules "Undo" and "Edit", 8 s. Edits and amount slides the same; removals "Undo" only.
- No storage wording (#446): "Wet diaper saved", "At 2:26 PM, 15min ago". "Ago" is fixed when the save confirms. Note text never shows.
- **Undo:** removes the new entry by its ID (section 7). Stops keep `stopUndone`: the feed runs again. A past feed goes as a whole. A switch goes back to the side before it, only while it is the feed's newest change.
- **Edit:** opens the [edit drawer](#61-edit-an-entry-882) for the entry on every page; after a stop or switch, its feed.
- Announce once: "Wet diaper saved, 15 minutes ago." Don't move VoiceOver focus.
- AX sizes: text scrolls inside, both capsules pinned under it.

### 3.9 While that kind's timer runs

- The slot is Stop (pump §2). Tap stops now (unchanged).
- Long-press opens ring 1 only, with the three Time shortcuts even when Time ring is off. Release stops with the end backdated (D16).
- Another kind's ring works as normal while nursing runs.

### 3.10 Validation (disabled segments)

Run `CorrectionValidator` rules before showing a ring:
- **Nursing start** at now − Δ must not overlap another nursing session (`.overlapsNursing`). Night mockup: the last feed ended 3:04 AM, so 15min (2:57) and 30min (2:42) are disabled.
- **Stop** at now − Δ must be after the session start and its last side switch (`.endBeforeStart`).
- **Pump** ended at now − Δ: its counted-back start must not lie in another pump (`.overlapsPump`).
- Readout for a disabled segment: "Overlaps the 3:04 AM feed" / "Overlaps the 2:11 PM pump session" (its start) / "Before the 2:33 PM start".

## 4. Log sheets

<img src="mockups/quick-log/sheets-light.png" width="600"><br><img src="mockups/quick-log/sheets-stepper-states.png" width="420">

### 4.1 WHEN stepper (D8)

Same shell as the amount stepper (pump §9). Sheet mockups predate D21 and still show the removed amount row; simulator screenshots show the current sheets.

| Part | Spec |
|---|---|
| Section label | `sectionHeader` 13: "WHEN" (instant kinds), "STARTED" (timer start, pump), "ENDED" (finished feed) |
| Row | Recessed, radius 34, height 84, padding 14 |
| Buttons | Raised 56 pt circles, `minus` / `plus` 22 with a "5" (10 Bold) under the glyph. Left − moves 5 min earlier; right + moves 5 min later. `.buttonRepeatBehavior(.enabled)` |
| Value | "15min ago", 28 Bold rounded, `textPrimary`, `.monospacedDigit()`. "Now" at 0. Above an hour: "1h 5min ago" |
| Detail | Under the value, `subheadline.weight(.semibold)`, `textSecondary`: "2:26 PM" / "Timer from 2:36 PM" / "2:11 to 2:26 PM" (pump or past feed with a length; pump without: its start). Refresh each minute (`TimelineView(.everyMinute)`) |
| Default | Now. Pump: counted back by the last length ([pump §7](pump-addendum.md#7-pump-sheet)). + is off (opacity 0.38) at Now |
| Any time | Tap the value: inline wheel `DatePicker(.hourAndMinute)` under the row, last 24 hours, not in the future. The value gets the selected-chip style (`chipFill`, 1.5 pt `chipGlyph`) while the wheel shows. Wheel times off the 5-minute grid are fine. Tap on value or empty space closes it |
| Limits | − turns off when the next step would pass 24 h or a validation limit (section 3.10). The wheel stops before an overlap. Shown time doesn't fit itself: both stay usable within 24 h. Show the reason below the row with `exclamationmark.circle`: "Earlier overlaps the feed that ended 3:04 AM." |
| Δ base | Stepper offsets use save time − Δ. Wheel picks keep the chosen clock time |
| Step | Fixed 5 min (D14) |

### 4.2 Where it goes

| Sheet | Content, top to bottom |
|---|---|
| Diaper (new) | KIND tiles (Wet, Dirty, Mixed; raised, 96 tall, radius 26, glyph 30), WHEN. Starts on Mixed |
| Bottle (pump §8) | MILK, AMOUNT stepper, WHEN |
| Nursing (new) | Segmented "Start timer" / "Past feed". Start: SIDE tiles (Left, Right, Both; none = no side), STARTED. Starts on "Start timer" with the next side: opposite of the last one used, none after Both, no side or no feed. Past: SIDE, DURATION row (pump §7), ENDED |
| Pump (pump §7; button, "+" and widget) | AMOUNT, DURATION row, STARTED |
| Growth ([addendum](growth-entry-addendum.md)) | Metric / Imperial, WEIGHT, LENGTH, HEAD CIRCUMFERENCE, WHEN with Earlier date |
| Note | Unchanged date picker (D1) |

### 4.3 Sized to content (D13)

- Detent: the measured content height. `.presentationDetents([.height(contentHeight)])`, measured with `onGeometryChange(for: CGFloat.self)` on the sheet's stack.
- Layout: 76 header (close, title), sections, then the primary **20 below the last section**, then 16 above the bottom safe area. Replaces "pinned 40 above the safe area" (pump §7) for these sheets.
- Sheet heights on iPhone 17 (default size, from the mockups): Diaper 478; Nursing start 518 (546 with a limit line). The wheel adds 194. From simulator pictures, sheet top to screen bottom: Bottle about 556, Pump about 568, with or without an amount.
- **Grows:** the wheel opens (+194) or the content is taller than the screen allows (AX sizes): animate to the new height; at the cap use `.large`, scroll the content and pin the primary.
- Motion: detent change `.spring(response: 0.35, dampingFraction: 0.9)`; Reduce Motion jump.

### 4.4 Taps (D19)

- Tap a log button: its sheet opens, same one as from "+". No menus.
- Running nursing: tap stops at once.
- VoiceOver hint per button: "Opens the bottle drawer", "Opens the diaper drawer", "Opens the nursing drawer", "Opens the pump drawer".
- Diaper tile glyphs: Wet has a drop; Dirty has a dot; Mixed has a left dot and a right drop.
- Nursing tile glyphs: Left and Right fill their half; Both fills the circle; no side leaves it hollow.

## 5. Hidden log buttons

<img src="mockups/quick-log/drawer-light.png" width="600"><br><img src="mockups/quick-log/drawer-widget-light.png" width="500">

### 5.1 Rule (D9)

1. **Order:** the user's order from Settings › Log buttons (settings §7). Default: Bottle, Diaper, Nursing, Pump, then Growth, off (#839).
2. **Slots:** pairs in that order: 1 and 2 the top row, 3 and 4 the next (pump §2 geometry), 5 the last, full width. Hidden Growth takes no slot, wherever it sits in the order.
3. **Shown set:** buttons not hidden, **plus any kind with a running session** (5.2).
4. **Hidden button:** its row partner spans the row. A row with neither shown goes. Other buttons never change rows, so a Stop stays where it was.
5. **Two or fewer shown:** one row, in the user's order.
6. Each row splits evenly: width = (screen − 32 − 12 × (n − 1)) / n. Height 60, gaps 12 (pump §2).
7. Dock height and the banner slot follow the row count. One row frees 72 pt.
8. At least one stays shown (D17).
9. **Growth:** tap opens the drawer that + and Growth open. No ring: hold acts like a tap, logs nothing. VoiceOver: "Log growth", hint "Opens the growth form".
10. **Saved order without Growth** (before #839): Growth goes last, hidden. Order and hidden buttons stay.

| Shown (default order) | Top row | Bottom row |
|---|---|---|
| All four, Growth off | Bottle, Diaper | Nursing, Pump |
| No Pump | Bottle, Diaper | Nursing (full) |
| No Nursing | Bottle, Diaper | Pump (full) |
| No Bottle | Diaper (full) | Nursing, Pump |
| No Diaper | Bottle (full) | Nursing, Pump |
| Two | n/a | Both, in order |
| One | n/a | It, full width |

With Growth: Bottle, Diaper / Nursing, Pump / Growth (full).

Custom order example (`drawer-light.png` frame 6): Nursing, Bottle, Pump, Diaper with Pump hidden gives Nursing, Bottle / Diaper (full).

### 5.2 Running session, hidden kind

Partner or Siri can start a hidden kind. Its slot returns as Stop until the session ends (`drawer-light.png` frame 7).

### 5.3 AX sizes

The stacked rows (§15) drop hidden kinds; order unchanged. Pinned Stops follow 5.2.

### 5.4 Quick log widget (widgets addendum §6)

- Unlike Today's Bottle button, the widget repeats the latest usable bottle in one tap,
  even in locked StandBy after first unlock ([#664 choice A](https://github.com/changelog-app/changelog/issues/664#issuecomment-8018608849)).
  Without one, open the Bottle sheet. See [widget actions and confirmations](quick-log-widget-addendum.md#c-what-does-a-tap-save).
- Edit Widget sets four slots on small and five on medium. Empty follows Today's visible
  buttons in Settings order. Off omits a slot. Explicit picks take priority; skip duplicates.
- Default order on both sizes: Bottle, Mixed, Nursing, Pump.
  Hiding Diaper in Settings removes Mixed from the fallback, not explicit picks.
- Growth is never a tile or a choice (#839). Only Growth shown: the four default buttons, never blank.
- Running timers keep their Stop. If needed, a Stop replaces the last non-running action.
  Displaced buttons return after the timer ends.
- WidgetKit stores explicit slots per widget. Settings still supplies defaults through
  the App Group (D15) and reloads the timelines. `WidgetSnapshot` does not change.
  See [Quick log widget §A–B](quick-log-widget-addendum.md#a-which-buttons).

## 6. "+" to log anything (D10)

<img src="mockups/quick-log/plus-toolbar-light.png" width="170"> <img src="mockups/quick-log/plus-picker-light.png" width="170"> <img src="mockups/quick-log/plus-picker-night.png" width="170">

- The tab bar's prominent tab on Today and Settings ([bottom bar](bottom-bar-addendum.md); first picture shows the old place), `plus`, label "Log", identifier `logAnything`. Replaces Add note (`addNote`); Note moves into the picker.
- **Picker:** a sheet sized to content (412), title "Log", leading close (`xmark`, "Cancel").
  - 3 × 2 raised tiles, 104 tall, radius 28, gap 12: Bottle, Diaper, Nursing / Pump, Growth, Note. Glyph 32 `logButtonGlyph` above `headline`.
  - Every kind, hidden or not (D11).
  - Bottle → Bottle sheet; Diaper, Nursing, Pump → their sheets (4.2); Growth → `GrowthEntrySheet`; Note → `NoteEntrySheet`: text, WHEN, "Add note" at the bottom. Text not added is there again on the next new note, from Today or Settings, until the app quits or the phone is erased; its time is not kept.
- VoiceOver: "Log", hint "Choose what to log". Tiles read "Bottle", "Diaper", and so on.

### 6.1 Edit an entry (#882)

Same drawer and controls as logging. Titles: Edit bottle, Edit diaper, Edit feed, Edit pump, Edit measurement, Edit note. No X.

- **Closing saves:** Done, swipe down, tap outside, VoiceOver escape. One write, "Changes saved" with Undo for 8 s. Unchanged, or only mL ↔ fl oz switched: no write, no message.
- **Wrong value:** reason under its control. Closing saves nothing and says "Change not saved." plus the reason. Done stays on.
- **Bottom:** Done like the Log button. 8 below it Delete, same size, neutral fill, `destructiveText`. Delete drops unsaved changes, removes at once, offers "Undo".
- **Times:** date control of [Earlier date](growth-entry-addendum.md#d-earlier-date-1112-16), any day: time big, day small below. Untouched times keep their seconds. VoiceOver value: time, then day in full words, “9:06 PM, Yesterday” or “9:06 PM, Thursday, December 31”.
- **Feed:** STARTED, SIDE, "Still running" / "Ended", ENDED. "Ended" first picks now, or the recorded end.
- **Pump:** amount, DURATION, STARTED. Moving the start keeps the duration; a new duration moves only the end. − at 1 min → "Not set". A stored duration over 90 min stays; + stops there.
- Kind can't be changed: delete and log again.
- **Identifiers:** `entryDone`, `entryDelete`, `entryUndo`, `entryAmount`, `noteText`, `diaperKind.<value>`, `nursingSide.<value>`, `startedStepper`, `endedStepper`.

## 7. Data each action writes

All saves go through `QuickLogStore.save(_:at:)` / `save(_ event:)`. No new `CareEvent.Kind`.

| Action | Event(s) | `date` |
|---|---|---|
| Diaper ring or sheet | `.diaper(kind)` | release (or Log tap) − Δ, or the chosen time |
| Bottle ring | `.bottle(amount: chosenAmount, milk: store.lastMilkType)` | release − Δ |
| Bottle sheet | `.bottle(amount:, milk:)` (existing) | Log − Δ, or the chosen time |
| Nursing ring or start sheet | `.nursingStart(side:)` | release − Δ |
| Nursing past-feed sheet | `.nursingStart(side:)` at end − duration, then `.nursingStop(startID:)` at end | D18 |
| Pump ring | `.pump(amount: chosenAmount, duration: nil)` | start = release − Δ − last length |
| Pump sheet | `.pump(amount:, duration:)` (existing) | start + duration; no duration: the start |
| Stop ring | `.nursingStop(startID:)` | release − Δ |
| Message Undo (new entry, growth, note) | `.correction(entryID: id, replacement: nil)`; open starts per D18 | now |
| Message Undo (stop) | `.stopUndone(stopID:)` (existing) | now |
| Message Undo (side switch) | `.nursingSwitch` back to the side before; side was unknown: `.correction` to the old value | switch time; correction: now |
| Message Edit | `.correction(entryID:, replacement:)` from `EntryEditSession` | now |

- Pump ring amounts are `Volume(value, unit)` in the selected `bottleVolumeUnit`.
- Δ is whole minutes. `CareEvent` keeps its own date rounding.
- `by` stays the caller's caregiver ID (existing).
- Hidden buttons, Bottle amount shortcuts, time shortcuts and the ring switch stay on this device. They never sync or enter backups.

## 8. Accessibility

### VoiceOver, Voice Control, Switch Control

- **The ring is off** while VoiceOver or Switch Control runs. Every ring result has a tap path:
  - `.accessibilityActions` on each log button, for "now" logs:
    - Diaper: "Log wet diaper", "Log dirty diaper", "Log mixed diaper".
    - Bottle: "Log 120 milliliters, formula" per enabled amount (milk = last used).
    - Nursing: "Start left side", "Start right side", "Start both sides".
    - Pump: "Log pump, 90 milliliters" per amount, with a time "…, ended 15 minutes ago".
    - Stop nursing: "Stop, ended 5 minutes ago" per valid shortcut.
  - Radial phase: named actions include the same 5, 15 and 30 minute options.
    Any other time: the WHEN stepper in the sheet (§4).
- **Voice Control:** names unchanged. "Long press Diaper" opens the ring but can't drag; "Show actions" lists the actions above.
- **WHEN stepper:** VoiceOver focuses one adjustable element. Label "When" ("Started", "Ended"), value "15 minutes ago, 2:26 PM". Swipe up for 5 min later; swipe down for 5 min earlier. Double-tap to open the wheel. A limit is read as a hint: "Earlier overlaps the feed that ended 3:04 AM". Outside VoiceOver, the buttons retain their directional labels: "5 minutes earlier" and "5 minutes later".
- **Announcements** after commit: the banner text plus the time ("Wet diaper saved, 15 minutes ago"; "Pump saved, 90 mL, started 15 minutes ago").

### Dynamic Type

- Ring at AX sizes: section 3.3 AX column (radii × 1.42, labels 23 / 21); the ring opens down from rows near the top.
- Stepper at AX sizes: value and time on top (36 / 28), then "− 5" (earlier) above "+ 5" (later). Both capsules are full-width and 64 pt tall. The sheet goes to `.large`.
- Log buttons at AX sizes: 5.3.
- Check AX5 on the smallest iPhone with nursing running.

### Other settings

- **Reduce Motion:** 3.5.
- **Increase Contrast:** idle band at 100 %; locked outline 2.5 pt; scrim opacity +0.04; dashed outlines use `textSecondary`.
- **Reduce Transparency:** no change (solid scrim).

### Contrast (WCAG 2.x, measured on tokens)

Scrim composited over `surfaceRecessed`; in brackets, over a `textPrimary` pixel.

| Pair | Target | Light | Dark |
|---|---|---|---|
| Idle label (`textPrimary` on scrim) | 4.5:1 | 12.9 | 15.3 |
| Active segment (`runBar` on scrim) | 3:1 | 5.1 | 10.1 |
| Active label (`runBar` on scrim) | 4.5:1 | 5.1 | 10.1 |
| Locked outline and label (`textPrimary` on scrim) | 3:1 | 12.9 | 15.3 |
| Readout (`textPrimary` / `textSecondary` on `surfaceRaised`) | 4.5:1 | 14.4 / 7.2 | 13.5 / 7.8 |
| Preview label (`textSecondary` on scrim) | 4.5:1 | 6.4 | 8.8 |
| Preview and disabled dash (`estimateOutline` on scrim) | 3:1 | 3.2 | 3.3 |
| Stepper value (`textPrimary` on `surfaceRecessed`) | 7:1 | 11.6 | 16.2 |
| Stepper time (`textSecondary` on `surfaceRecessed`) | 4.5:1 | 5.8 | 9.3 |
| Content under the scrim (should be low) | n/a | 1.2 | n/a |

Idle band segments are decorative (the labels identify the choices). Disabled labels are exempt; each limit is written out in the readout.

## 9. Settings values this design reads

Specified in settings §7 and §8. Keys are the implementation's call.

| Value | Default | Used by |
|---|---|---|
| Log button order and hidden set (`logButtonBottle` … `logButtonGrowth`; at least one shown) | Bottle, Diaper, Nursing, Pump, Growth; Growth hidden | Today's log buttons (5.1), Quick log widget (App Group key, D15) |
| Time shortcuts (`timeShortcut1` … `timeShortcut3`) | 5, 15, 30 min | Radial ring 2 and the Stop ring only (D14) |
| Bottle amount shortcuts (`settingsBottleShortcuts`) | Based on last bottle | Three exact amounts per unit when set. Bottle sheet unchanged. |
| Time ring (`timeRingEnabled`) | On | Radial ring 2 and the Stop ring |

## 10. Tokens (add to `pebble-tokens.json`)

Add with the implementation: `tests/test_pebble_tokens.py` requires the `color` palettes to match `App/Pebble/PebbleTokens.swift`.

```json
{
  "color": {
    "radialScrim":       { "light": "#F6EBD9E6", "dark": "#1A150FE6" },
    "radialChipOutline": { "light": "#8A7457",   "dark": "#857560" }
  },
  "radial": {
    "variant": "slimBand",
    "holdSeconds": 0.35, "holdSlop": 10, "hubRadius": 34, "hubRingRadius": 28,
    "ring1": { "labelRadius": 66, "band": [88, 98], "segment": { "upTo3": 46, "four": 38 }, "segmentMin": 34, "label": 16 },
    "ring2": { "labelRadius": 120, "band": [142, 152], "segment": 24, "lockRadius": 110, "lockHysteresis": 4, "label": 15 },
    "axScale": 1.42, "axLabel": [23, 21],
    "notch": 3.5, "segmentCorner": 3, "idleOpacity": 0.45, "lockedOutline": 1.8, "previewOutline": 1.4, "previewDash": [3, 3],
    "activeLabelBoost": 2, "lastDot": 5, "hubDash": [3, 4],
    "angularHysteresis": 4, "endSlopDegrees": 10, "safeInset": 8, "rotateStepDegrees": 0.5,
    "readoutMinHeight": 44, "readoutGap": 14,
    "motion": { "openFromRadiusScale": 0.6, "openResponse": 0.28, "openDamping": 0.82, "activeFade": 0.12,
                "reduceMotionFade": 0.12, "closeFade": 0.18 },
    "bannerSeconds": 8
  },
  "timeStepper": { "height": 84, "radius": 34, "padding": 14, "button": 56, "stepMinutes": 5, "value": 28,
                   "rangeHours": 24, "disabledOpacity": 0.38 },
  "logSheet": { "header": 76, "primaryGap": 20, "bottomAboveSafeArea": 16, "wheelHeight": 194 },
  "kindTile": { "height": 96, "radius": 26, "glyph": 30, "gap": 10 },
  "picker": { "height": 412, "tileHeight": 104, "tileRadius": 28, "tileGap": 12, "glyph": 32 }
}
```

## 11. Copy

| Where | Strings |
|---|---|
| Readout | "Wet diaper · now", "Wet diaper · 15min ago", "120 mL formula · 15min ago", "Left side · started 5min ago", "Pump, 120 mL · ended 15min ago", "Stop nursing · ended 5min ago", "Cancel · nothing logged", "Overlaps the 3:04 AM feed", "Before the 2:33 PM start" |
| Ring | "Wet", "Dirty", "Mixed", "Left", "Both", "Right", "60", "90", "120", "150", "5min", "15min", "30min", "1h 30min". Volume units stay in the readout. |
| Message | "Wet diaper saved" / "At 2:26 PM, 15min ago"; "Bottle saved, formula" / "120 mL at 2:26 PM"; "Feed started" / "Left side, at 2:36 PM"; "Pump saved, 120 mL" / "Started 2:11 PM"; "Feed saved" / "Ended 2:36 PM, 3min"; "Undo", "Edit" |
| Stepper | "WHEN", "STARTED", "ENDED", "Now", "15min ago", "1h 5min ago", "2:26 PM", "Timer from 2:36 PM", "2:11 to 2:26 PM", "Earlier overlaps the feed that ended 3:04 AM.", "Overlaps the pump that started 2:11 PM.", "Earlier is before the 2:33 PM start." |
| Sheets | "Diaper", "KIND", "Log diaper"; "Nursing", "Start timer", "Past feed", "SIDE", "Start nursing", "Log feed"; "Pump", "Log pump" |
| Picker | "Log", "Bottle", "Diaper", "Nursing", "Pump", "Growth", "Note" |
| Today | No storage wording (#446). Idle card: "At 1:21 PM." |

Voice (§14): plain, no exclamation marks. "Ago" values follow §14 ("15min ago"; owner chat, 2026-12-21).

## 12. Implementation notes

- **QA tour:** `QATour/steps/radial.json` registers ring flows, hub cancel and Undo
  for backdated entries and open starts. XCUITest drives the ring with
  `XCUICoordinate.press(forDuration: 0.5, thenDragTo:)`. Held-label steps
  capture Diaper in light and dark. Stop steps still test release. Today PR
  tests check edge and centered holds for all six buttons at Large and XXXL
  in light and dark. Stop shots use backdated starts on the live clock.
- **Tests:** placement is pure geometry. Unit-test 3.3 with the four default origins, one full-width origin and an AX origin. Hit testing: hub, each zone, the 106/114 hysteresis, the end slop. Layout: 5.1 for every hidden set and a custom order.
- **Identifiers:** `radialSegment.<kind>.<value>` (`radialSegment.diaper.wet`, `radialSegment.time.15`), `radialReadout`, `whenStepper`, `whenEarlier`, `whenLater`, `logAnything`, `logPicker.<kind>`, `savedBanner`, `bannerUndo`, `bannerEdit`.
- **ADR:** none for the UI. D15 keeps ADR 0002 unchanged.

### Open questions (implementer checks)

| # | Check | Default if unclear |
|---|---|---|
| Q6 | Undo an open radial start with `.correction(entryID:, replacement: nil)` | No new `CareEvent.Kind` |
| Q7 | The past-feed sheet writes a start and a stop. Write both in one journal commit, so a failure never leaves an open feed | One commit |

## Files

All in `mockups/quick-log/`.

| File | Shows |
|---|---|
| `radial-diaper-{light,night}.png`, `radial-bottle-…`, `radial-nursing-…`, `radial-pump-…` | Ring sequences: idle, hold, ring 1, ring 2, release, saved (Bottle adds Edit) |
| `radial-more-{light,night}.png` | Left and right edges, Stop ring, cancel, time ring off, AX5 |
| `radial-diaper-ring2-{light,night}.png`, `radial-bottle-ring2-{light,night}.png` | Ring 2 active, full size |
| `radial-compare.png` | T1, T2, T3 side by side (D20) |
| `sheets-{light,night}.png`, `sheets-stepper-states.png` | Sheets with the WHEN stepper; stepper states. Bottle and Pump predate the amount row's removal; Pump's start sheet is gone (#807); Pump still shows ENDED, now STARTED (#985) |
| `sheet-diaper-{light,night}.png` | Diaper sheet, full size |
| `menu-diaper-{light,night}.png`, `menu-nursing-{light,night}.png` | History: menus with "Earlier…", gone since #831 |
| `drawer-{light,night}.png`, `drawer-widget-{light,night}.png` | Hidden buttons; Quick log widget |
| `plus-toolbar-{light,night}.png`, `plus-picker-{light,night}.png` | "+" in the old toolbar; the picker |
