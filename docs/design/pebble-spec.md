# Pebble design spec

Pebble is the UI design for Changelog, an iPhone baby-care tracker for two caregivers. This spec is for a SwiftUI implementer who can't see the mockups, so every screen is also described in words and numbers.

The tokens in `pebble-tokens.json` are the source of truth for values; this file explains how to use them. Mockups for checking by eye are in `mockups/`.

Pumping, concurrent nursing and pumping timers, the bottle milk type and the two-by-two log buttons are in [`pump-addendum.md`](pump-addendum.md), which overrides this file where they differ.
Account in Settings (Account page, sign-in states, Delete account and Erase journal sheets) is in [`account-addendum.md`](account-addendum.md). Owner decision 2026-12-17 (#382 A): direction 1 "Plain page"; Account shows before sharing works, with honest copy.
Home Screen widgets (Care times, Quick log) and the Timeline day line are in [`widgets-addendum.md`](widgets-addendum.md). Owner decision 2026-12-19: Day line variant B2 "Last 12 hours"; in the app, Timeline only.
Lock Screen widgets (Care times, Last feed, Last diaper, Next feed estimate) are in [`lock-screen-addendum.md`](lock-screen-addendum.md), which replaces §11 "Lock Screen widgets". Owner decision 2026-12-20 (#79): glyph + time circulars; times show while locked.
Settings layout, rows and controls, the Sync with caregivers switch and the Customize pages are in [`settings-addendum.md`](settings-addendum.md), which overrides §10 "Settings" where they differ. Owner decision 2026-12-19: variant B "Grouped trays".
Quick log shortcuts (the radial ring on Today's log buttons, the WHEN stepper in log sheets, hidden log buttons and the "+" picker) are in [`quick-log-addendum.md`](quick-log-addendum.md), which overrides this file and the pump addendum where they differ. Owner decision 2026-12-19: ring T2 "Slim band".

Target: iPhone only, iOS 27 or later, SwiftUI, Liquid Glass system bars. All sizes are in points.

## 1. Principles

1. **Raised means you can press it. Recessed means it is a record.** Buttons, the Switch pill and banners are raised. The running-feed card, the record tray and timeline rows are recessed.
2. **Soft by day, flat at night.** Light mode has depth and a faint grain. Dark mode has depth and no grain. Night has no shadows or grain: controls get a thin outline, and records get a slightly lighter fill.
3. **What is happening now comes first.** A running feed is the first thing on Today and on Timeline. The next-feed estimate comes after it, never before.
4. **One Stop per screen, low in reach.** On Today it is the middle log button. On every other tab it is in the bottom accessory, above the tab bar.
5. **Words over color.** Who logged an entry, sync state and estimates are always written out. Color never carries meaning alone.
6. **Saved only after the local write succeeds.** No success banner or haptic before that.
7. **Estimates are never alarms.** They are drawn dashed, always labelled "Next feed estimate", never count down, never change color, and never notify.

## 2. Modes

There are three palettes:

| Mode | When | Notes |
|---|---|---|
| `light` | System light appearance, night off | Depth and grain |
| `dark` | System dark appearance, night off | Depth, no grain |
| `night` | Night palette active | App-owned. Flat, warm amber on black |

Set Night palette in Changelog's [Settings](#settings) › Display.
Choose **Off**, **On** or **Automatic** (default). Automatic runs from
10:00 PM to 6:00 AM local time. Keep `@AppStorage("nightPalette")`.

Resolve the mode once at the root and pass it down:

```swift
enum PebbleMode { case light, dark, night }

// At the root view:
@Environment(\.colorScheme) private var colorScheme
@AppStorage("nightPalette") private var nightSetting = NightSetting.automatic
// nightActive = nightSetting == .on || (nightSetting == .automatic && (hour >= 22 || hour < 6))
// mode = nightActive ? .night : (colorScheme == .dark ? .dark : .light)
// Apply .preferredColorScheme(nightActive ? .dark : nil) so sheets, keyboards and menus are dark at night.
// Inject: .environment(\.pebbleMode, mode) and .environment(\.pebblePalette, Pebble.palette(for: mode))
```

Re-check Automatic every minute, for example with `TimelineView(.everyMinute)` at the root.

The night palette can't change the status bar, widgets or Control Center. It applies to app content only.

## 3. Color

Names match `pebble-tokens.json > color`. Build a `PebblePalette` struct with one instance per mode. Don't put these colors in the asset catalog's Any/Dark slots, because night is a third mode.

| Token | Light | Dark | Night | Use |
|---|---|---|---|---|
| `background` | `#F6EBD9` | `#1A150F` | `#000000` | Screen background |
| `surfaceRaised` | `#FFF8EC` | `#272018` | `#000000` | Raised surfaces: Switch pill, banners, nav buttons |
| `surfaceRecessed` | `#EEDFC6` | `#120E09` | `#140D06` | Running card, record tray, Timeline running row |
| `textPrimary` | `#2E2418` | `#F5EADB` | `#E8A15E` | Titles, values |
| `textSecondary` | `#62513C` | `#C2B29C` | `#B47C45` | Subtitles, status, times, section headers |
| `separator` | `#E0CEAF` | `#362D22` | `#26190C` | Row separators inside trays |
| `timer` | `#643B0D` | `#F2B565` | `#F0AC68` | Today timer digits |
| `chipFill` | `#F2DAB0` | `#3A2C18` | `#1F1409` | Glyph chip background |
| `chipGlyph` | `#6B3F0E` | `#F2B565` | `#E8A15E` | Glyph inside chips |
| `logButtonFill` | `#FFF8EC` | `#272018` | `#000000` | Bottle, Nursing, Diaper buttons |
| `logButtonLabel` | `#2E2418` | `#F5EADB` | `#E8A15E` | Their labels |
| `logButtonGlyph` | `#8E5212` | `#F2B565` | `#E8A15E` | Their glyphs |
| `stopFill` | `#9A4C1C` | `#F2B565` | `#2C1B0B` | Stop button and accessory Stop |
| `stopLabel` | `#FFFFFF` | `#2A1A06` | `#F0AC68` | Stop label and glyph |
| `estimateOutline` | `#957F62` | `#756650` | `#7C5634` | Dashed estimate outline (Increase Contrast: `textSecondary`); accessory Start outline |
| `tabInactive` | `#62513C` | `#C2B29C` | `#A87244` | Tab labels (mockup) |
| `tabSelected` | `#2E2418` | `#F5EADB` | `#E8A15E` | Tab tint |

Other colors:
- The Delete account confirmation uses `stopLabel` on `stopFill` at both contrast settings, with the Stop outline at night.
- `tabSelectedFill` is the selected-tab highlight used in the mockups. With the native tab bar, set only `.tint(palette.tabSelected)` and let the system draw the selection.
- `mockGlassBar` is how the mockups fake the Liquid Glass bar. Use the native bar.
- `controlOutline` (night only, `#7F5227`) is the 1.5 pt outline drawn inside every raised control at night.
- Warm shadow color, light mode only: `#5A3C28`, used at the opacities listed in section 4.

## 4. Depth

### Recipes per mode

| Style | Light | Dark | Night |
|---|---|---|---|
| Raised (buttons, Switch pill, banner, nav buttons) | Fill `surfaceRaised`, or `logButtonFill` / `stopFill`. Top inner highlight: white 85%, 1 pt. Drop shadow `#5A3C28` 14%, y 6, radius 7. Drop shadow `#5A3C28` 10%, y 1, radius 1 | Same fills. Top inner highlight: white 7%, 1 pt. Drop shadow black 45%, y 8, radius 9 | Fill as listed, plus `controlOutline` stroke 1.5 pt inside the shape. No shadow |
| Raised, pressed | Scale 0.97. Shadows replaced by one drop shadow `#5A3C28` 12%, y 2, radius 2 | Scale 0.97. Drop shadow black 35%, y 2, radius 2 | No scale. Opacity 0.7 |
| Recessed (running card, tray, timeline running row) | Fill `surfaceRecessed`. Inner shadow `#5A3C28` 14%, y 2, radius 2.5. Inner highlight white 60%, y -1, radius 0 | Fill `surfaceRecessed`. Inner shadow black 50%, y 2, radius 3 | Fill `surfaceRecessed` only. No outline |

Shadow radii above are SwiftUI `radius` values. The tokens also list the CSS blur, which is about twice the SwiftUI radius.

### SwiftUI recipes

```swift
let shape = RoundedRectangle(cornerRadius: 34, style: .continuous)

// Recessed, light
shape.fill(palette.surfaceRecessed
    .shadow(.inner(color: warm.opacity(0.14), radius: 2.5, x: 0, y: 2))
    .shadow(.inner(color: .white.opacity(0.60), radius: 0, x: 0, y: -1)))

// Raised, light
shape.fill(palette.surfaceRaised)
    .shadow(color: warm.opacity(0.14), radius: 7, x: 0, y: 6)
    .shadow(color: warm.opacity(0.10), radius: 1, x: 0, y: 1)
    .overlay(shape.strokeBorder(
        LinearGradient(colors: [.white.opacity(0.85), .clear],
                       startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.15)),
        lineWidth: 1))

// Raised, night
shape.fill(palette.logButtonFill)
    .overlay(shape.strokeBorder(palette.controlOutline, lineWidth: 1.5))
```

`ShapeStyle.shadow(.inner(...))` requires iOS 16 or later, so it is available. Wrap these in two view modifiers, `.pebbleRaised(radius:)` and `.pebbleRecessed(radius:)`, that switch on `pebbleMode`.

Performance: depth must not redraw every second. Keep the ticking timer text out of the shadowed shape's view so the shadow doesn't re-render. If profiling shows cost, use `.compositingGroup()` or `.drawingGroup()` on static cards.

## 5. Grain (light mode only)

- **Asset:** an image set named `PebbleGrain`, built from `assets/pebble-grain.png`, `@2x` and `@3x` (180, 360 and 540 px). It is a 180 pt tile of warm brown noise on transparent, with a maximum alpha of about 8%.
- **Use:** on the screen background only, never on cards or buttons:
  ```swift
  palette.background
      .overlay(Image("PebbleGrain").resizable(resizingMode: .tile))
      .ignoresSafeArea()
  ```
- Off in dark and night modes, and off when Reduce Transparency or Increase Contrast is on.

## 6. Type

SF Pro Rounded everywhere: apply `.fontDesign(.rounded)` once at the root. Use text styles so Dynamic Type works. The sizes below are the defaults at the Large content size.

| Token | Default size / line height | Weight | SwiftUI | Used for |
|---|---|---|---|---|
| `screenTitle` | 34/41 | Bold | `.largeTitle.bold()` | Tab titles use the system inline title in `textPrimary` |
| `timerValue` | 54/60 | Bold | `.system(size: timerSize, weight: .bold)` + `.monospacedDigit()`, with `@ScaledMetric(relativeTo: .largeTitle) var timerSize = 54`, capped at 76 | Running timer digits on Today |
| (units inside timer) | 0.42 × timer size (about 23) | Bold | Same font at `timerSize * 0.42` | "m", "s" after the digits |
| `timerElapsedLabel` | 17/22 | Medium | `.body.weight(.medium)` | "elapsed" next to the timer |
| `timelineElapsed` | 22/28 | Bold | `.title2.bold().monospacedDigit()` | "8m 42s elapsed" in the Timeline running row |
| `cardTitle` / `rowTitle` | 17/22 | Semibold | `.headline` | "Nursing, left side", "Bottle, 120 mL" |
| `rowTitleTimeline` | 16/20 | Semibold | `.callout.weight(.semibold)` | Timeline row titles |
| `rowSubtitle` | 15/20 | Medium | `.subheadline.weight(.medium)` | "2 h 5 min ago, by Partner", card status line. The mockup uses 14; use the text style |
| `rowSubtitleTimeline` | 13/16 | Medium | `.footnote.weight(.medium)` | "by Partner", running-row status |
| `rowTrailingTime` | 15/20 | Semibold | `.subheadline.weight(.semibold).monospacedDigit()` | "1:56 PM" on Timeline rows |
| `sectionHeader` | 12/15 | Semibold | `.caption.weight(.semibold)`, `.textCase(.uppercase)`, `.tracking(0.6)` | "AFTERNOON" |
| `meta` | 15/20 | Medium | `.subheadline.weight(.medium)` | Timeline day summary and sync line |
| `estimate` | 16/21 | Medium, time Bold | `.callout.weight(.medium)`; time `.bold()` | Estimate box main line |
| `estimateFootnote` | 13/17 | Regular | `.footnote` | "Every 2 h 30 min, from your setting" |
| `logButtonLabel` | 17/20 | Semibold | `.headline` | "Bottle", "Diaper", "Nursing" |
| `stopLabel` | 16/19 | Semibold | `.callout.weight(.semibold)` | "Stop nursing" on the big button, on two lines |
| `pillLabel` | 15/18 | Semibold | `.subheadline.weight(.semibold)` | "Switch to right", "Retry", accessory buttons |
| `bannerTitle` | 15/19 | Semibold | `.subheadline.weight(.semibold)` | Banner first line |
| `bannerSubtitle` | 13/17 | Medium | `.footnote.weight(.medium)` | Banner second line |

Text colors: titles and values use `textPrimary`. Subtitles, status lines, times, section headers and "elapsed" use `textSecondary`. The Today timer digits use `timer`. On Timeline, the elapsed line uses `textPrimary`.

## 7. Shape

Corners: always `RoundedRectangle(cornerRadius:style: .continuous)`.

| Element | Radius |
|---|---|
| Running-feed card (Today), record tray, log buttons, Stop button | 34 |
| Timeline running row | 30 |
| Estimate box, banner | 22 |
| Switch pill, Retry pill, bottom accessory and its buttons | `Capsule()` |
| Glyph chips | `Circle()` |

Pebble's capsule and tray rules:
- Anything you tap that holds a single line of text is a capsule: Switch, Retry, and the accessory buttons.
- The log buttons are not capsules. They are tall (106 pt) with a 34 pt corner radius, so they read as soft pebbles.
- Records always sit together in **one recessed tray**, never as separate floating cards:
  - On Today, the tray holds the last bottle and the last diaper.
  - On Timeline, one tray holds all sections, with section headers inside it.
- Inside a tray, rows are separated by a 1 pt `separator` line inset 70 from the leading edge. There is no line above the first row.

## 8. Spacing and sizes

| Token | Value |
|---|---|
| Screen side margin | 16 |
| Vertical gap between blocks, Today | 12 |
| Vertical gap between blocks, Timeline | 10 |
| Running card padding | top 16, sides 18, bottom 14 |
| Running card: chip to title gap | 12 |
| Running card: title to timer | 6 |
| Running card: timer to footer | 8 |
| Tray vertical padding | 6 |
| Row horizontal padding | 16 |
| Row: chip to text gap | 14 |
| Row min height | 68 Today, 52 Timeline |
| Chip | Today 40 → 64 (glyph 21 → 34) with Dynamic Type. Timeline stays 34 (glyph 18). |
| Estimate box padding | 12 vertical, 16 horizontal; icon (22) to text gap 12 |
| Log buttons | See pump addendum for grid dimensions. Scale Today log glyphs from 26 to 44 and Stop glyphs from 24 to 40. |
| Switch pill | Min height 44, horizontal padding 16, glyph 17 → 28 with Dynamic Type, gap 7. |
| Bottom accessory | height 60, capsule; inner padding 7; two buttons of height 46 with gap 8 |
| Banner | min height 56; padding 8 top and bottom, 16 leading, 10 trailing; 16 above the log buttons |
| Nav buttons (top right) | 44 × 44 circle |
| Minimum tap target | 44 × 44 everywhere |

## 9. Symbols

| Use | Symbol |
|---|---|
| Bottle | Custom: `assets/glyph-bottle.svg` |
| Diaper | Custom: `assets/glyph-diaper.svg` |
| Nursing, left | `circle.lefthalf.filled`, or custom `assets/glyph-nurse.svg` |
| Nursing, right | `circle.righthalf.filled`, or custom `assets/glyph-nurseR.svg` |
| Nursing, both | `circle.fill` |
| Stop | `stop.fill` |
| Switch side | `arrow.left.arrow.right` |
| Estimate | `clock` |
| Synced | `checkmark.icloud` |
| Waiting to sync | `icloud.and.arrow.up` |
| Sync failed / save failed | `exclamationmark.circle` |
| Retry | `arrow.counterclockwise` |
| Caregivers (Settings): invite a partner or scan their QR | `person.2` |
| Add entry (Timeline nav) | `plus` |
| Disclosure | `chevron.right` |
| Tabs | Today `clock`, Timeline `list.bullet`, Growth `chart.line.uptrend.xyaxis` |

The custom glyphs are 24 × 24 outline paths with a 1.8 stroke and round caps and joins. Two ways to use them:
- **Preferred:** turn them into custom SF Symbols with the SF Symbols app's template, so they follow Dynamic Type and weight.
- **Quick option:** load the SVGs as template images with "Preserve Vector Data" on.

Rendering: monochrome, colored with `chipGlyph` inside chips and `logButtonGlyph` on log buttons.

## 10. Screens

### Caregivers (Settings)

With real-data sync off, label the journal “Practice journal” and keep Today
on the local journal. Show the invite as a QR with a text countdown. VoiceOver
reads the time remaining, never the code. After expiry, offer “New code”.

After scanning, require Sign in with Apple. Ask new members for a display name.
For an existing member or owner, show “Join as (name)” without a text field.
On joining, show the local entry count and date range before offering Add or
Archive. Explain that archived entries stay off the shared timeline and can
be exported from Settings > Export backup. Refresh the owner's list to see
new members and their Remove buttons.

### Today (Quick log), with a feed running

Today offers "Add note". Find Caregivers in Settings. Show
the start time and record ages without attribution or sync status. Debug
practice mode adds the caregiver and sync state to each entry. Records
stay read-only except a pump missing its amount: tap it to add the amount.
Bottle opens a sheet for volume and milk type. Diaper opens a Wet/Dirty/Mixed menu; Nursing also offers No
side.

Top to bottom inside a `ScrollView`, 16 pt side margins:

1. **Nav bar.** Inline "Today" (or "Tonight" from 8 PM to 6 AM).
   Settings (`gearshape`) leads; Add note (`square.and.pencil`) trails.
   Inline title: owner decision 2026-12-16 ([#346 choice A](https://github.com/changelog-app/changelog/issues/346)).
2. **Running-feed card** (recessed, radius 34):
   - Header row: a 40 pt chip with the side glyph, then "Nursing, left side" (`cardTitle`).
   - Timer row, baseline aligned: "8m 42s" in `timerValue` with the units at 0.42 size, then "elapsed" (`timerElapsedLabel`, `textSecondary`), 10 pt apart.
   - Footer row:
     - Leading, filling the space: the status line "Started 2:32 PM by you. Synced." (`rowSubtitle`, `textSecondary`, up to 2 lines).
     - Trailing: "Switch to right" (raised capsule, 44 tall), or "Set side" if no side is set.
3. **Record tray** (recessed, radius 34). Two rows:
   - Bottle: chip with the bottle glyph, "Bottle, 120 mL" (`rowTitle`), "2 h 5 min ago, by Partner" (`rowSubtitle`), and a trailing `chevron.right` in `textSecondary`.
   - Diaper: the same layout, "Diaper, wet", "45 min ago, by Partner".
   - Tapping a row opens that entry for editing.
4. **Log buttons**, pinned with `.safeAreaInset(edge: .bottom)` so they stay 24 pt above the tab bar. Three equal raised buttons, 106 tall, 12 apart, each a glyph above a label:
   - **Bottle** (bottle glyph).
   - **Stop nursing**: `stopFill`, label on two lines "Stop" / "nursing" in `stopLabel` color, `stop.fill` glyph. It replaces the Nursing button while a feed runs.
   - **Diaper** (diaper glyph).

The content scrolls under the log buttons. There are no other bottom controls on Today.

### Today, idle (no feed running)

- At AX1–AX5, put log buttons before Last feed. Keep at least one button tappable without scrolling.
- The running card becomes a **Last feed** card (recessed, same size):
  - Header: chip and "Last feed".
  - Time since the feed ended: "Ended 12 min ago".
  - Duration and side: "3 min, nursing, right side". For feeds shorter than a minute, use "under 1 min".
  - Status line: "At 3:20 AM."
  - For a bottle, show "Logged 12 min ago" before the amount and bottle type.
  - VoiceOver reads the time ago before the duration or amount.
- The **Nursing** button offers Left, Right, Both, and No side before starting the timer.
- **Estimate box**, after the record tray:
  - Dashed `estimateOutline`, 1.5 pt, dash [5, 4], radius 22, no fill.
  - Leading `clock` icon. Padding: 12 pt vertical, 16 pt horizontal. Icon gap: 12 pt.
  - "Next feed estimate: around **5:15 PM**".
  - `estimateFootnote`: show the fallback while learning, then the recent-feed
    copy. Fixed intervals show "Every 2 h 30 min, from your setting".

### Timeline, with a feed running

Local journal version: "Add entry" offers a note or measurement. Log feeds
and diapers from Today. Omit the estimate. Only practice mode shows
attribution, per-entry sync status and a sync summary in the day header.
Tap any entry, including the running feed, to edit it.
Confirm removal before hiding an entry; explain that the journal and backups
keep it. Offer Undo after the write succeeds.

Inside a `ScrollView`, 16 pt margins, 10 pt gaps:

1. **Nav bar.** Inline "Timeline". Add entry (`plus`) trails.
2. **Running row** (recessed, radius 30, min height 68, padding 8, leading 12):
   - A 34 pt chip.
   - Three lines:
     - "Nursing, left side" (`cardTitle`, `textPrimary`).
     - "8m 42s elapsed" (`timelineElapsed`, `textPrimary`).
     - "Started 2:32 PM by you. Synced." (`rowSubtitleTimeline`).
   - Switch is in the nursing row; Stop is in the bottom accessory. See [pump addendum §5](pump-addendum.md#5-timeline).
3. **Estimate box.** The same as Today, without the footnote line.
4. **Day summary** (`meta`, `textSecondary`):
   - Line 1: "Sunday, 14 December. 3 feeds, 3 diapers, 1 in progress." At night: "Since 8 PM: 3 feeds, 3 diapers, 1 in progress."
   - Line 2: a sync icon and "All entries synced, 1 min ago", or "1 entry waiting to sync: the feed in progress".
5. **One record tray** (recessed, radius 34) holding:
   - Section headers ("AFTERNOON", "MORNING", or at night "AFTER MIDNIGHT", "SUNDAY EVENING").
   - Rows, newest first: a 34 pt chip, title (`rowTitleTimeline`, for example "Diaper, wet" or "Nursing, right, 14 min"), "by Partner" or "by you" (`rowSubtitleTimeline`), and a trailing time "1:56 PM" (`rowTrailingTime`, `textSecondary`). Rows open the editor on tap.
6. **Bottom accessory** (see section 11).

Section rules:
- Morning is 5:00 to 11:59, Afternoon 12:00 to 4:59 PM, Evening 5:00 to 11:59 PM, and After midnight 12:00 to 4:59 AM.
- A section from the previous calendar day gets the weekday in front, for example "SUNDAY EVENING".

### Growth and notes

**Growth nav bar.** Inline "Growth". Add measurement (`plus`) trails.

[Recorded choice A](https://github.com/changelog-app/changelog/issues/233#issuecomment-7732022835):
Growth lists measurements newest first. Show only the recorded weight, length
and head circumference. Per the [owner answer on #353](https://github.com/changelog-app/changelog/issues/353#issuecomment-7804667656),
show a Metric / Imperial switch above the list, even when empty. Leave `screenMargin`
above the switch and between the switch and the measurement tray. The switch sets the same
display units as Settings for both Growth and Timeline. Use kg/cm or lb/in with
at most two decimal places. Drop trailing zeros. VoiceOver reads the same values.
The editor defaults to the display units; changing input units leaves the list alone.
No charts, percentiles or judgments. Use the `plus` button to add
a measurement; tap a row to edit or remove it.

Today and Timeline can add a note. Timeline shows the text inline and wraps
it at larger text sizes. Notes allow up to 500 characters. Never repeat
the text in a banner, save announcement or Lock Screen surface.

### Settings

Layout, rows, controls and the Customize pages: see [`settings-addendum.md`](settings-addendum.md), which overrides this section where they differ.

The top-left gear opens a Pebble sheet, not a tab. Label it "Settings"
(`settings`). Done (`settingsDone`) closes it. Cover the sheet when inactive.
Use the active palette and stack controls at accessibility sizes through AX5.
Changelog preferences live here; iOS Settings keeps permissions such as
notifications and Siri.

Sections, in order:

1. **Account and sharing.** Account (`settingsAccount`) shows its status.
   Caregivers (`settingsCaregivers`) opens the sharing page.
2. **Next feed estimate** (`settingsEstimate`). Default on, Automatic.
   Keep existing Off (`0` in `nextFeedIntervalMinutes`) and fixed choices.
   Turning it back on selects Automatic. Keep the last fixed interval for
   learning (default 3 h). Show the picker only while on: Automatic, 2 h,
   2 h 30 min, 3 h, 3 h 30 min, 4 h. Under Automatic show
   "Estimates the next feed from the last 48 hours of feed logs."
3. **Display.** Night palette: Off, On or Automatic. Keep `nightPalette`.
4. **Units.** Bottle: mL or fl oz (`bottleVolumeUnit`). Growth: kg and cm
   or lb and in (`growthUnits`). Backup includes both preferences.
5. **Data.** Export backup (`settingsExport`) and Restore backup
   (`settingsRestore`) push shared backup screens. Offer Import from
   Huckleberry when available.
6. **About.** Show "Version X (Y)" (`versionFooter`), then the account status
   (`diagnosticsAccount`). Show sync status when sync exists.
   Show "Last backup shared" with its time when known.

Keep all existing preference keys and values. The only new key is
`lastBackupSharedAt` (`Date`). Write it only when the share reports completion.
It stays on device, out of backups and sync. Sharing does not prove a file
can be restored.

Copy diagnostics (`copyDiagnostics`) is optional and user-initiated. Copy only
app version, build, iOS version, sync state (`off`, `synced`, `waiting`, `failed`),
whether a backup was shared (yes/no), and the [account state word](account-addendum.md#about-section)
([owner choice A](https://github.com/changelog-app/changelog/issues/383#issuecomment-7824527330)).
No journal content, timestamps, counts, preferences, names, notes, device name or IDs. Keep the pasteboard
local to the device and expire the copy after 10 minutes.

### Huckleberry import

Settings › Data › Import from Huckleberry opens Files. The preview shows
the number of new entries and their date range first. Two recessed sections
separate entry counts from skipped rows and details. Each count has a text
label; use one column at accessibility sizes. Keep Cancel available while
reading and previewing.
Disable Import when there are no new entries. Show the verified count after
confirmation. Use the active Pebble palette throughout.

## 11. Components

### Running-feed card
- Recessed, radius 34.
- VoiceOver: a single element, `.accessibilityElement(children: .combine)`, with a label like "Nursing, left side, 8 minutes 42 seconds elapsed. Started 2:32 PM by you. Synced."
- Add `.accessibilityAddTraits(.updatesFrequently)`, and keep the Switch pill as a separate element.
- Elapsed time comes from the stored start date, not a counter:
  ```swift
  TimelineView(.periodic(from: feed.start, by: 1)) { context in
      let seconds = Int(context.date.timeIntervalSince(feed.start))
      ElapsedText(seconds: seconds) // "8m 42s"; 1 hour or more: "1h 05m"
          .contentTransition(reduceMotion ? .identity : .numericText(countsDown: false))
  }
  ```

### Record row (Today)
- Min height 68, inside the tray. Chip 40 with `chipFill` and `chipGlyph`.
- Title, then subtitle with "ago" and who logged it.
- Chevron. Full-row tap target. VoiceOver adds the hint "Opens the entry".

### Timeline row
- Min height 52, chip 34, title, "by you" or "by Partner", trailing time. Full-row tap target.

### Log buttons
- A custom `ButtonStyle` that applies `.pebbleRaised(radius: 34)` and the press behavior from section 12.
- Glyph 30 in `logButtonGlyph`, label in `logButtonLabel`.
- Each button is at least 106 × 106 (about a third of the width minus gaps), well above 44.

### Stop
- The same component as the log buttons, with `stopFill` and `stopLabel`. Raised in light and dark, outlined at night.
- VoiceOver label "Stop nursing", hint "Ends and saves the feed".
- Tapping Stop ends the feed at the tap time, writes it locally, then shows the saved banner. There is no confirmation dialog; the entry can be edited later.

### Switch
- On Today: a raised capsule, 44 tall, with `arrow.left.arrow.right` and "Switch to right" or "Switch to left" (`pillLabel`, `textPrimary`).
- On Timeline: a raised capsule in the nursing row. See [pump addendum §5](pump-addendum.md#5-timeline).
- If no side is set, the pill says "Set side" and offers Left and Right. Choosing a side records the change and brings back the Switch pill.
- Switching records the side change at the tap time. The timer keeps running.
  Link each side change to the open start ID
  ([recorded choice A](https://github.com/changelog-app/changelog/issues/222#issuecomment-7719489826)).

### Estimate box
- Dashed outline only. The off card is one button (`nextFeedEstimate`) at
  least 44 pt high. Tap anywhere on it to open Settings at Next feed estimate.
  Use the VoiceOver hint "Opens Settings" and move focus to the toggle.
- Other states are not tappable. Never set an alarm or reminder.
- Hide the box while nursing. When idle, show the off or no-feed copy below if needed.

### Bottom accessory (every tab except Today, only while a feed runs)
- Attach `.tabViewBottomAccessory { ... }` to the `TabView`.
- Content: two equal capsules, 46 tall, 8 apart, with 7 pt inner padding:
  - "Switch to right" (outlined).
  - "Stop nursing" (`stopFill`, `stopLabel`, `stop.fill` glyph). At night it also gets the `controlOutline` stroke.
- Set `.tabBarMinimizeBehavior(.never)` while a feed is running, so the accessory stays above the tab bar instead of moving inline.
- If your SDK shows an empty accessory when there is no content, use `.safeAreaInset(edge: .bottom)` on those tab roots instead.

### Saved banner
- A raised rounded rectangle (radius 22, min height 56), 16 above the log buttons.
- Outside accessibility sizes, reserve the banner height plus the 16 pt gap in Today’s bottom inset whenever the journal summary is loaded. The empty slot is clear and hidden from VoiceOver. At accessibility sizes, the banner stays in the scroll flow.
- Leading icon `icloud.and.arrow.up` (waiting) or `checkmark.icloud` (synced).
- With sync off, use `checkmark.circle` and omit the sync subtitle.
- Title, for example "Feed saved" (`bannerTitle`); subtitle "Waiting to sync with Partner" (`bannerSubtitle`).
- Shown only after the local write commits. It dismisses after 4 seconds.
- Announce the save title, for example "Feed saved".

### Failed banner
- Same shape, with leading `exclamationmark.circle`.
- Title "Couldn't save the feed"; subtitle "Your entry is kept on this screen."
- Show the entry's time and details so two failed entries can be told apart.
- Each failed entry has its own banner. Retry is primary; Discard drops the pending entry without confirmation or a write.
- Both buttons have 44 pt targets and entry-specific VoiceOver labels. Stack them at accessibility text sizes.
- Keep other log controls enabled while the journal is readable, including Stop and Switch. No success haptic for a failed save.

### Nav buttons
- 44 pt glass circles in the toolbar (`ToolbarItem(placement: .topBarTrailing)`).
- Label "Add note" on Today and "Add entry" on Timeline.

### Tab bar
- Native `TabView` with the `Tab` API: Today, Timeline and Growth.
  The Today gear opens Settings ([#345](https://github.com/changelog-app/changelog/issues/345)).
- `.tint(palette.tabSelected)`. At night, set inactive icons and labels to `tabInactive` (`#A87244`) in all tab item layouts, for both standard and scroll-edge appearances. Restore both appearances when leaving night. Keep the native glass background.
- iOS 26 Liquid Glass ignores `unselectedItemTintColor` and normal-state appearance colours. Unselected items keep system vibrancy, near-white over the night background. #300 measured 3600 near-white pixels in Timeline and Growth, unchanged across image swap, glyph tint and appearance. The night tab check covers app-drawn pixels: the selected item is amber, and the bar outside unselected items has no near-white.

### Home Screen widget
Care times uses the [12-hour day line](widgets-addendum.md#5-care-times-per-family)
in all three sizes. Tap anywhere to open Today. StandBy shows times only.
Use whole minutes, never seconds or an estimate countdown.
Quick log has [small and medium layouts](widgets-addendum.md#6-quick-log-360).
Bottle opens Today for amount entry. Other buttons log directly, including in locked StandBy.

### Lock Screen widgets
Care times (rectangular: heads over a small day line) and Last feed, Last diaper and
Next feed estimate (circular, inline) follow [`lock-screen-addendum.md`](lock-screen-addendum.md).
Opt-in through the widget gallery. Times only, shown while locked. Whole minutes.
No feed or diaper kind, side, amounts, totals or names. The estimate stays dashed and "around".

### Timer Live Activity
- Lock Screen and Dynamic Island: show elapsed time, including seconds. Stop counting
  at the final end time. Use the system timer text so the app need not wake to tick.
- Show nursing or pumping only when the local session cache confirms the kind.
  A push can beat the journal merge. Show elapsed time without a kind in that case.
- Mark care values `.privacySensitive()`. Never show the caregiver, side, amount or notes.

## 12. Motion

| What | How |
|---|---|
| Press (light, dark) | `.scaleEffect(isPressed ? 0.97 : 1)` and pressed shadows, `.animation(.spring(response: 0.4, dampingFraction: 0.85), value: isPressed)` |
| Press (night, or Reduce Motion on) | No scale. `.opacity(isPressed ? 0.7 : 1)`, `.easeOut(duration: 0.12)` |
| Timer digits | `.contentTransition(.numericText(countsDown: false))` with `.animation(.default, value: seconds)`; no animation at night or with Reduce Motion |
| Today banner in and out | Opacity transition, `.spring(response: 0.4, dampingFraction: 0.9)`; no animation at night or with Reduce Motion. |
| New Timeline row | `.transition(.opacity.combined(with: .move(edge: .top)))`, 0.25 s |
| Partner's entry arriving | Same as a new row, with no other highlight |

Read Reduce Motion with `@Environment(\.accessibilityReduceMotion)`.

## 13. Haptics

| Event | SwiftUI | UIKit equivalent |
|---|---|---|
| Press a log button, Switch or Stop | None | None |
| Save committed (any entry, also at night) | `.sensoryFeedback(.success, trigger: savedCount)` | `UINotificationFeedbackGenerator().notificationOccurred(.success)` |
| Save failed | `.sensoryFeedback(.warning, trigger: failedCount)` | `UINotificationFeedbackGenerator().notificationOccurred(.warning)` |
| Partner's entry synced in | None | None |

Trigger `savedCount` only from the persistence layer's success callback, never from the button action.

## 14. Copy

Voice: plain, short and calm. No exclamation marks. Never cute about the baby, and no medical claims.

**Today**
- Titles: "Today" (6 AM to 8 PM), "Tonight" (8 PM to 6 AM).
- Running card title: "Nursing, left side" / "Nursing, right side" / "Nursing, both sides".
- Timer: "8m 42s" plus "elapsed". From one hour: "1h 05m" plus "elapsed".
- Running status:
  - "Started 2:32 PM by you. Synced."
  - "Started 3:06 AM by you. Waiting to sync."
  - "Started 3:06 AM by Partner. Synced."
  - "Started 3:06 AM by you. Couldn't sync. Tap to retry."
- Side pill: "Set side" when no side is set; "Switch to right" / "Switch to left" otherwise.
- Stop button: "Stop" / "nursing" on two lines. In the accessory: "Stop nursing".
- Records: "Bottle, 120 mL" (unit follows the user setting: mL or fl oz); "Diaper, wet" / "Diaper, dirty" / "Diaper, mixed"; "2 h 5 min ago, by Partner"; "45 min ago, by you".
- Idle card: "Last feed"; "Ended 12 min ago"; "3 min, nursing, right side"; "At 3:20 AM." Use "under 1 min" for a duration below 60 seconds.
- Log buttons: "Bottle", "Nursing", "Diaper".

**Estimate**
- "Next feed estimate: around 5:15 PM"
- "Using 3 h until there are enough feeds." (use the actual fallback)
- "Based on recent feeds."
- "Every 2 h 30 min, from your setting"
- "Next feed estimate is off"
- "Turn it on in Settings."
- "Next feed estimate: after the first feed"

**Timeline**
- "Timeline"
- Saved edit: "Changes saved". Saved deletion: "Entry removed from Timeline", with "Undo removal".
- Show the validation message beside the fields before saving: future time, end before start, or overlapping feeds.
- "Sunday, 14 December. 3 feeds, 3 diapers, 1 in progress."
- "Since 8 PM: 3 feeds, 3 diapers, 1 in progress."
- "All entries synced, 1 min ago"
- "1 entry waiting to sync: the feed in progress"
- "2 entries couldn't sync. Tap to retry."
- Rows: "Diaper, wet" + "by Partner"; "Nursing, right, 14 min" + "by you"; "Bottle, 90 mL" + "by Partner".

**Banners**
- Saved: "Feed saved" / "Waiting to sync with Partner". Other entries: "Wet diaper saved", "Bottle saved". After sync confirms: "Synced with Partner".
- Failed: "Couldn't save the feed" / "Your entry is kept on this screen." / "Retry" / "Discard".

**Empty states**
- Today: "Nothing here yet. Your first entry starts the day."
- Timeline: "No entries yet."
- Growth: "No measurements yet."

**Formatting rules**
- Running durations: "8m 42s". Past durations: "14 min", "2 h 5 min".
- "Ago" values: "45 min ago", "2 h 5 min ago", "just now" under 1 minute.
- Clock times use the user's locale (`Date.FormatStyle`), for example "2:32 PM".
- Attribution: "by you" for this phone's caregiver, and the partner's display name for the other. The mockups use the placeholder "Partner". "By" means who logged the entry, not who fed or changed the baby.

## 15. Accessibility

### Contrast

Measured with the WCAG 2.x formula on the token colors. Targets are this product's: 7:1 for primary text and running timers, 4.5:1 for other text, and 3:1 for outlines and glyphs that carry meaning.

| Pair | Target | Light | Dark | Night |
|---|---|---|---|---|
| Primary text on background | 7:1 | 12.9 | 15.3 | 9.7 |
| Primary text on recessed | 7:1 | 11.6 | 16.2 | 8.9 |
| Secondary text on background | 4.5:1 | 6.4 | 8.8 | 5.9 |
| Secondary text on recessed | 4.5:1 | 5.8 | 9.3 | 5.4 |
| Running timer on recessed card | 7:1 | 7.4 | 10.6 | 9.9 |
| Chip glyph on chip | 3:1 | 6.6 | 7.5 | 8.3 |
| Log button label | 4.5:1 | 14.4 | 13.5 | 9.7 |
| Log button glyph | 3:1 | 5.9 | 8.9 | 9.7 |
| Stop or Delete account label on Stop fill | 4.5:1 | 6.1 | 9.3 | 8.5 |
| Estimate outline on background | 3:1 | 3.2 | 3.3 | 3.2 |
| Inactive tab label on mock glass bar | 4.5:1 | 7.2 | 7.7 | 4.9 |
| Night control outline on background | 3:1 | n/a | n/a | 3.1 |

Use `tabInactive` for unselected glyphs and labels at night where the system honours it (not iOS 26 Liquid Glass, see Tab bar). Check contrast and glare on the native bar.

These are ratios, not a glare test. Check the night palette on a real phone at low brightness, including a cold launch.

### Targets
- 44 × 44 minimum everywhere.
- The smallest controls are the Switch pill and nav buttons (44) and the accessory buttons (46 tall).
- Rows are full-width tap targets.

### Dynamic Type
All text uses text styles. At accessibility sizes (`dynamicTypeSize.isAccessibilitySize`):
- **Running card:** stack header, timer and status. The timer caps at 76 pt and may wrap the units to the next line.
- **Log buttons:**
  - Stack log buttons before the cards as full-width raised rows (min height 64, glyph leading, label trailing). Match VoiceOver order to the layout.
  - Then show records and the estimate.
- **Today glyphs:** scale card, tray and action glyphs with Dynamic Type. Cap them to leave room for their labels.
- **Tray rows:** subtitles wrap, and the chip stays. Timeline trailing times move under the title.
- **Bottom accessory:** pin Switch and the active Stop controls above the tab bar. Stack them when they do not fit side by side. Wrap the full Switch label onto two lines when needed; never truncate it. Keep controls tappable without scrolling, including when nursing and pumping run together.
- **AX tray:** Today, Timeline and Growth use `surfaceRecessed`, radius 34, inset by `screenMargin`. Leave gaps and corners clear. No bar backing.
- **Tab bar:** native, with Large Content Viewer.
- Check the glyph caps and pinned controls at AX5 on the smallest supported iPhone, with both timers running.

### VoiceOver
- Last feed: one element. Read "Last feed", time since the feed ended, duration and side (or bottle details), then save status.
- Running card: one combined element with the label shown in section 11. Switch and Stop are separate buttons.
- Don't announce every second. The elapsed value is read on focus.
- Estimate box: combine both lines into one element. Hide the decorative clock from VoiceOver.
- Icon-only entry buttons are labelled "Add note" on Today and "Add entry" on Timeline.
- Section headers get `.accessibilityAddTraits(.isHeader)`.
- Sync and save results are announced once with `AccessibilityNotification.Announcement`.

### Other settings
- **Reduce Transparency** (`accessibilityReduceTransparency`): turn grain off. The system handles the glass bars.
- **Increase Contrast** (`colorSchemeContrast == .increased`):
  - Grain off.
  - Night `controlOutline` width 2.
  - Estimate outline uses `textSecondary`.
  - Light-mode recessed surfaces get a 1 pt `separator` stroke.
- **Reduce Motion:** see section 12.

## 16. Behavior rules that affect the design

- **Saving:** the app, Siri, Action button, Control Center and Quick log widget use the same save function. Care times is read-only. Quick log refreshes after verification without a banner. In the app, the banner and success haptic fire only after the save returns success. On failure, keep the entry, show the failed banner and play the warning haptic.
- **Sync states,** always in words:
  - "Synced" (or "All entries synced, 1 min ago").
  - "Waiting to sync".
  - "Couldn't sync. Tap to retry."
  - Never say the partner has seen something.
- **One running feed at a time.** If the partner stops it on their phone, this phone's card changes to the idle Last feed card on the next sync.
- **Estimate:** hide during nursing. Fixed adds the chosen interval to the latest feed start.
  Automatic groups starts less than 30 minutes from each group's first start.
  Use gaps within 48 hours of the newest group start. Stay in learning mode
  with fewer than five gaps. If the overall median exceeds 1.5 times the fallback,
  stay in learning mode unless the window has at least ten groups and at least
  three gaps starting in the day or evening bands with a combined median
  at or below that cutoff.
  Add the fallback to the latest ungrouped start while learning. Otherwise add the median gap
  to the newest group start. With three or more gaps starting in the anchor's
  local band, weight that band's median twice and the overall median once.
  Bands start at 06:00, 17:00 and 21:00. Keep "around" even after the time
  passes. No countdown or notifications.
- **Night palette:** see section 2. It changes colors, depth and press motion, never journal data.

## 17. Mockups

All are iPhone 17 Pro size (402 × 874 pt) rendered at 3x, and all use the same synthetic data.
Mockups predate inline tab titles. Follow the spec.

| File | Shows |
|---|---|
| `mockups/pebble-quicklog-light.png` | Today at 2:41 PM, light. Nursing left running 8m 42s, started 2:32 PM by you, synced. Bottle 120 mL 2 h 5 min ago by Partner. Diaper wet 45 min ago by Partner. Estimate around 5:15 PM |
| `mockups/pebble-quicklog-dark.png` | The same in dark mode |
| `mockups/pebble-quicklog-night.png` | Tonight at 3:12 AM, night palette. Nursing right running 6m 15s, started 3:06 AM by you, waiting to sync. Bottle 90 mL 2 h 40 min ago by Partner. Diaper wet 8 min ago by you. Estimate around 5:50 AM |
| `mockups/pebble-timeline-light.png` / `-dark` / `-night` | Timeline for the same moments, with the bottom accessory showing Switch and Stop nursing |
| `mockups/pebble-quicklog-night-saved.png` | Tonight after Stop: "Ended 1 min ago", then "14 min, nursing, right side"; saved banner |
| `mockups/pebble-quicklog-night-failed.png` | Same Last feed order, with the failed banner and Retry |
| `mockups/pump/quicklog-light-idle.png` / `quicklog-night-idle.png` | Synthetic Today captures: relative end time above the nursing duration |

Synthetic data only. Use "Partner" as the placeholder caregiver name in previews and tests. Never use real names.
