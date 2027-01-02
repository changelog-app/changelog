# Pebble design spec

[Bands](flat-addendum.md) supersedes earlier surface, spacing and separator rules here and in all linked addenda.

Pebble is the UI design for Changelog, an iPhone baby-care tracker for two caregivers. This spec is for a SwiftUI implementer who can't see the mockups, so every screen is also described in words and numbers.

The tokens in `pebble-tokens.json` are the source of truth for values; this file explains how to use them. Mockups for checking by eye are in `mockups/`.

Pumping, the bottle milk type and the two-by-two log buttons are in [`pump-addendum.md`](pump-addendum.md), which overrides this file where they differ.
The pump reminder, its notification and the next pump beside the next feed are in [`pump-reminder-addendum.md`](pump-reminder-addendum.md) (approved 2027-01-01, not built yet). With the reminder on it overrides this file on the estimate row.
Account in Settings (Account page, sign-in states, Delete account and Erase journal sheets) is in [`account-addendum.md`](account-addendum.md). Owner decision 2026-12-17 (#382 A): direction 1 "Plain page"; Account shows before sharing works, with honest copy.
Home Screen widgets (Care times, Quick log) and the Timeline day line are in [`widgets-addendum.md`](widgets-addendum.md). Owner decision 2026-12-19: Day line variant B2 "Last 12 hours"; in the app, above each day in Today.

Today and Timeline are one screen, Today ([main screen addendum](main-screen-addendum.md), owner 2026-12-28). It wins over this file on layout, order and Stop. "Timeline" below means Today's entries.
Lock Screen widgets: see [Lock Screen addendum](lock-screen-addendum.md) for rectangular layouts and locked visibility.
Settings layout, rows and controls, the Sync with caregivers switch and the Customize pages are in [`settings-addendum.md`](settings-addendum.md), which overrides §10 "Settings" where they differ. Owner decision 2026-12-19: variant B "Grouped trays".
Quick log shortcuts (the radial ring on Today's log buttons, the WHEN stepper in log sheets, hidden log buttons and the "+" picker) are in [`quick-log-addendum.md`](quick-log-addendum.md), which overrides this file and the pump addendum where they differ. Owner decision 2026-12-19: ring T2 "Slim band".

Target: iPhone only, iOS 27 or later, SwiftUI, Liquid Glass system bars. All sizes are in points.

## 1. Principles

1. **Group controls in bands.** Put records directly on the page. Lead with the time and glyph.
2. **Flat in every mode.** Use tonal fills and spacing. Keep outlines for contrast and selection. Exception: Quick log widget keys (§11).
3. **What is happening now comes first.** A running feed is the first thing on Today. The next-feed estimate comes after it, never before.
4. **One Stop per screen, low in reach.** Stop nursing and Switch stand right above the tabs on every page, never in the grid or the summary ([bottom bar §C](bottom-bar-addendum.md#c-what-stays-reachable-pebble-11-1516)).
5. **No color-only signals.** Write out attribution and estimates. Use labeled icons for sync exceptions.
6. **Saved only after the local write succeeds.** No success banner or haptic before that.
7. **Estimates are never alarms.** Draw them dashed and label them "Next feed estimate" (Lock Screen: gallery and VoiceOver only, §11). Never count down, change color or notify. The one notification is the [pump reminder](pump-reminder-addendum.md), off until someone switches it on.

## 2. Modes

Resolve appearance at the app root using local time and system appearance ([ADR 0016](../decisions/0016-design-language.md)).

| Mode | When | Notes |
|---|---|---|
| `light` | System light, 06:00 inclusive to 22:00 exclusive | Flat |
| `dark` | System dark at any hour, or system light from 22:00 until 06:00 | Flat |

Switch automatically, including while open. Keep sheets and menus consistent with the app.
No appearance setting. Widgets follow iOS. “Tonight” still starts at 8 PM.

## 3. Color

Names match `pebble-tokens.json > color`. Use one `PebblePalette` instance per mode.

| Token | Light | Dark | Use |
|---|---|---|---|
| `background` | `#F6EBD9` | `#1A150F` | Screen background |
| `surfaceRaised` | `#FFF8EC` | `#272018` | Raised surfaces: Switch pill, banners, nav buttons |
| `surfaceRecessed` | `#EEDFC6` | `#120E09` | Running card, record tray, Timeline running row |
| `textPrimary` | `#2E2418` | `#F5EADB` | Titles, values |
| `textSecondary` | `#62513C` | `#C2B29C` | Subtitles, status, times, section headers |
| `separator` | `#E0CEAF` | `#362D22` | Row separators inside trays |
| `timer` | `#643B0D` | `#F2B565` | Today timer digits |
| `chipFill` | `#F2DAB0` | `#3A2C18` | Glyph chip background |
| `chipGlyph` | `#6B3F0E` | `#F2B565` | Glyph inside chips |
| `logButtonFill` | `#FFF8EC` | `#272018` | Bottle, Nursing, Diaper buttons |
| `logButtonLabel` | `#2E2418` | `#F5EADB` | Their labels |
| `logButtonGlyph` | `#8E5212` | `#F2B565` | Their glyphs |
| `stopFill` | `#9A4C1C` | `#F2B565` | Stop button and accessory Stop. Timeline swipe Delete uses the light value in both modes |
| `stopLabel` | `#FFFFFF` | `#2A1A06` | Stop label and glyph |
| `estimateOutline` | `#957F62` | `#756650` | Dashed estimate outline (Increase Contrast: `textSecondary`); accessory Start outline |
| `tabInactive` | `#62513C` | `#C2B29C` | Tab labels (mockup) |
| `tabSelected` | `#2E2418` | `#F5EADB` | Tab tint |

Other colors:
- The Delete account confirmation uses `stopLabel` on `stopFill` at both contrast settings.
- `tabSelectedFill` is the capsule behind the selected tab. All three tabs use `tabSelected` for symbol and label.
- `mockGlassBar` is how the mockups fake the Liquid Glass bar. Use the native bar.

## 4. Depth

`surfaceRaised` and `surfaceRecessed` name flat fills. No shadows or edge highlights, including pressed states.
Home Screen widgets have their own face color and a 1 pt key edge: [Clay](widget-background-addendum.md).
Use `surfaceRecessed` for the timer band, section headings and action strips. Keep system glass native.

## 5. Background

Use solid `background` without grain. Draw each day line directly on its page or widget face.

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
| `rowSubtitle` | 15/20 | Medium | `.subheadline.weight(.medium)` | "2h 5min ago, by Partner", card status line. The mockup uses 14; use the text style |
| `rowSubtitleTimeline` | 13/16 | Medium | `.footnote.weight(.medium)` | "by Partner", running-row status |
| `rowTrailingTime` | 15/20 | Semibold | `.subheadline.weight(.semibold).monospacedDigit()` | "1:56 PM" on Timeline rows |
| `sectionHeader` | 12/15 | Semibold | `.caption.weight(.semibold)`, `.textCase(.uppercase)`, `.tracking(0.6)` | "AFTERNOON" |
| `meta` | 15/20 | Medium | `.subheadline.weight(.medium)` | Timeline day summary |
| `estimate` | 16/21 | Medium, time Bold | `.callout.weight(.medium)`; time `.bold()` | Estimate box main line |
| `estimateFootnote` | 13/17 | Regular | `.footnote` | "Every 2h 30min, from your setting." |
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
| Stop and Switch tray | min height 60, radius 30; inner padding 7; two buttons, gap 8 |
| Bottom bar | `bottomBar` in `pebble-tokens.json`; same places on every page |
| Saved message | min height 60; buttons 44; 24 leading, 16 trailing, gaps 8; 16 above the log buttons or 11 above the bar ([saved message](saved-message-addendum.md)) |
| Nav buttons (sheets, pages behind Settings) | 44 × 44 circle |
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
| Shared log unreachable / unsent Timeline entry | `icloud.slash` |
| Sync failed / save failed | `exclamationmark.circle` |
| Retry | `arrow.counterclockwise` |
| Caregivers (Settings): invite a partner or scan their QR | `person.2` |
| + beside the tabs | `plus` |
| Disclosure | `chevron.right` |
| Tabs | Today `clock`, Trends `chart.bar`, Settings `gearshape`, all filled |

The custom glyphs are 24 × 24 outline paths with a 1.8 stroke and round caps and joins. Two ways to use them:
- **Preferred:** turn them into custom SF Symbols with the SF Symbols app's template, so they follow Dynamic Type and weight.
- **Quick option:** load the SVGs as template images with "Preserve Vector Data" on.

Rendering: monochrome, colored with `chipGlyph` inside chips and `logButtonGlyph` on log buttons.

## 10. Screens

### Caregivers (Settings)

The [sharing addendum](sharing-addendum.md) defines the approved redesign,
including membership status and non-deleting owner Off.

Show the invite as a QR with a text countdown. VoiceOver
reads the time remaining, never the code. After expiry, offer “New code”.

After scanning, require Sign in with Apple. Ask new members for a display name.
For an existing member or owner, show “Join as (name)” without a text field.
On joining, show the local entry count and date range before offering Add or
Archive. Explain that archived entries stay off the shared timeline and can
be exported from Settings > Export backup. Refresh the owner's list to see
new members and their Remove buttons.

### Today (Quick log), with a feed running

Today offers "Add note". Find Caregivers in Settings or via the
[offline button](#offline-button). Show start time and record ages without row-level sync status. Tap any
record to edit it.
Every log button opens its sheet; a running Nursing button stops the feed
([quick log §4.4](quick-log-addendum.md#44-taps-d19)).

Top to bottom inside a `ScrollView`, 16 pt side margins:

1. **No title row.** Content starts at the safe area; entries fade before the status bar clock
   ([bottom bar §B](bottom-bar-addendum.md#b-what-replaces-the-toolbar-pebble-811)). VoiceOver names the page Today, or Tonight from 8 PM to 6 AM.
2. **Running-feed card** (recessed, radius 34):
   - Header row: a 40 pt chip with the side glyph, then "Nursing, left side" (`cardTitle`).
   - Timer row, baseline aligned: "8m 42s" in `timerValue` with the units at 0.42 size, then "elapsed" (`timerElapsedLabel`, `textSecondary`), 10 pt apart.
   - Footer row:
     - "Started 2:32 PM" (`rowSubtitle`, `textSecondary`, up to 2 lines). Switch, or "Set side", stands beside Stop above the tabs.
3. **Record tray** (recessed, radius 34). Two rows:
   - Bottle: chip with the bottle glyph, "Bottle, 120 mL" (`rowTitle`), "2h 5min ago, by Partner" (`rowSubtitle`), and a trailing `chevron.right` in `textSecondary`.
   - Diaper: the same layout, "Diaper, wet", "45min ago, by Partner".
   - Tapping a row opens that entry for editing.
4. **Log buttons**, pinned with `.safeAreaInset(edge: .bottom)` so they stay 24 pt above the tab bar (now in the list, [main screen §A](main-screen-addendum.md#a-what-moves)). Three equal raised buttons, 106 tall, 12 apart, each a glyph above a label:
   - **Bottle** (bottle glyph).
   - **Nursing**. Leaves the grid while a feed runs; three buttons left form one row.
   - **Diaper** (diaper glyph).

The content scrolls under the log buttons. There are no other bottom controls on Today.

### Today, idle (no feed running)

- At AX1–AX5, put log buttons before Last feed. Keep at least one button tappable without scrolling.
- The running card becomes a **Last feed** card (recessed, same size):
  - Header: chip and "Last feed".
  - Time since the feed ended: "Ended 12min ago".
  - Duration and side: "3min, nursing, right side". Below 60 seconds, show "under 1 min" and speak "under 1 minute".
  - Status line: "At 3:20 AM."
  - For a bottle, show "Logged 12min ago" before the amount and bottle type.
  - VoiceOver reads the time ago before the duration or amount.
- The **Nursing** button offers Left, Right, Both, and No side before starting the timer.
- **Estimate box**, after the record tray:
  - Dashed `estimateOutline`, 1.5 pt, dash [5, 4], radius 22, no fill.
  - Leading `clock` icon. Padding: 12 pt vertical, 16 pt horizontal. Icon gap: 12 pt.
  - "Next feed estimate: around **5:15 PM**". From that minute: "around **now**".
  - `estimateFootnote`: show the fallback while learning, then the recent-feed
    copy. Fixed intervals show "Every 2h 30min, from your setting."
    Half a gap after the estimate: "No feed logged since 3:20 AM" ([around-now addendum](around-now-addendum.md)).

### Entries on Today, with a feed running

+ opens the six-kind picker ([quick log §6](quick-log-addendum.md#6--to-log-anything-d10)).
Show no day-level sync summary. Mark unsent entries in their rows only.
Tap any entry, including the running feed, to edit it.
Swipe a finished entry left to delete it, without confirmation
([owner choice A on #770](https://github.com/changelog-app/changelog/issues/770); [addendum](timeline-swipe-addendum.md)).
A running timer has no swipe. Delete in the [edit drawer](quick-log-addendum.md#61-edit-an-entry-882) works like the swipe, also for a
running feed: at once, no question. Offer Undo for 8 seconds after the write succeeds. A new removal
replaces the offer and starts a new window. Clear Undo when the phone changes
logs or accounts, or erases its data.

While VoiceOver or Switch Control runs, keep Undo until the person logs
an entry, leaves the page, or removes another entry. A failed Undo stands at the top
with its reason until Retry or Discard.
Retry the same correction after a failed write. A failed removal that saves on
retry counts as a new removal. Another save never hides a failed Undo's reason.
An [amount slide](timeline-amount-addendum.md) and an edit in the drawer get the same Undo and window.
Any later save ends that offer, also while held. So does a change to the entry from another phone.
The message lies over the rows and adds no scroll space; a swipe takes it away.

Inside a plain `List`, one row per entry, 16 pt margins, 10 pt gaps:

1. **No title row.** As above.
2. **Running feed.** Only in the summary at the top of Today, never again as a row.
3. **Estimate.** Only in the summary.
4. **Day summary** (`meta`, `textSecondary`): "Sunday, 14 December. 3 feeds, 3 diapers, 1 in progress."
   At night: "Since 8 PM: 3 feeds, 3 diapers, 1 in progress."
5. **One record tray** (recessed, radius 34) holding:
   - Section headers ("AFTERNOON", "MORNING", or at night "AFTER MIDNIGHT", "SUNDAY EVENING").
   - Rows, newest first: a 34 pt chip, title (`rowTitleTimeline`, for example "Diaper, wet" or "Nursing, right, 14min"), "by Partner" or "by you" (`rowSubtitleTimeline`), and a trailing time "1:56 PM" (`rowTrailingTime`, `textSecondary`). Rows open the edit drawer on tap. Finished rows show Delete on a left swipe.
6. **Stop and Switch** (see section 11).

Section rules:
- Morning is 5:00 to 11:59, Afternoon 12:00 to 4:59 PM, Evening 5:00 to 11:59 PM, and After midnight 12:00 to 4:59 AM.
- A section from the previous calendar day gets the weekday in front, for example "SUNDAY EVENING".

### Trends and notes

[Trends addendum](trends-addendum.md) owns the Trends screen: categories, week and month, chart, entries.

**No title row.** Categories start at the safe area. + beside the tabs opens Add measurement in every category.

[Recorded choice A](https://github.com/changelog-app/changelog/issues/233#issuecomment-7732022835):
Growth category shows recorded weight, length and head circumference. Per the [owner answer on #353](https://github.com/changelog-app/changelog/issues/353#issuecomment-7804667656),
Trends and Timeline share one display unit. Only Settings changes it
([owner approval on #801](https://github.com/changelog-app/changelog/issues/801#issuecomment-8148159794)). Use kg/cm with
at most two decimal places, without trailing zeros. Imperial: pounds and ounces to one decimal ("9 lb 4.2 oz"), inches like cm.
VoiceOver reads the same values with full unit names.
The [Growth sheet](growth-entry-addendum.md) starts in the display units and takes grams for metric weights; changing its units leaves the list alone.
WHO growth percentiles and three reference lines for the first two years, only once birth date and sex are set:
[growth percentiles addendum](growth-percentiles-addendum.md). No judgments. Use the `plus` button to add
a measurement; tap a row to edit or remove it.

Today's + can add a note. Its entry shows the text inline and wraps
it at larger text sizes. Notes allow up to 500 characters. Never repeat
the text in a banner, save announcement or Lock Screen surface.

### Settings

See the [Settings addendum](settings-addendum.md) for tray order, rows, controls and staged features.

Third tab, "Settings" (`settings`). No Done, no title row, no +. Never cover content when the app goes inactive (#802).
Use the active palette and stack controls at accessibility sizes through AX5.
Changelog preferences live here; iOS Settings keeps permissions such as
notifications and Siri.

Keep existing preference keys and values. Backup includes both unit preferences.
Write `lastBackupSharedAt` (`Date`) only when the share reports completion.
It stays on device, out of backups and sync. Sharing does not prove a file
can be restored.

Copy diagnostics (`copyDiagnostics`) is optional and user-initiated. Copy only
app version, build, iOS version, sync state (`off`, `synced`, `waiting`, `failed`),
whether a backup was shared (yes/no), and the [account state word](account-addendum.md#about-section)
([owner choice A](https://github.com/changelog-app/changelog/issues/383#issuecomment-7824527330)).
No journal content, timestamps, counts, preferences, names, notes, device name or IDs. Keep the pasteboard
local to the device and expire the copy after 10 minutes.
The sync state follows the entries, not the live connection
([rules](../sync-design.md#8-realtime-and-transport)). Hiding a kept conflict on Today
does not change it.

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
- VoiceOver: a single element, `.accessibilityElement(children: .combine)`, with a label like "Nursing, left side, 8 minutes 42 seconds elapsed. Started 2:32 PM."
- Add `.accessibilityAddTraits(.updatesFrequently)`, and keep the Switch pill as a separate element.
- Elapsed time comes from the stored start date, not a counter: "8m 42s"; 1 hour or more: "1h 05m".
- Only digits and spoken value update each second (`RunningFeedTimer`). A task sleeps until the
  next full second. No once-a-second `TimelineView`: it keeps the app busy between ticks (#906).

### Record row (Today)
- Min height 68, inside the tray. Chip 40 with `chipFill` and `chipGlyph`.
- Title, then subtitle with "ago" and who logged it.
- Chevron. Full-row tap target. VoiceOver adds the hint "Opens the entry".

### Timeline row
- Min height 52, chip 34, title, "by you" or "by Partner", trailing time. Full-row tap target.
- For a finished entry this phone has not sent, show `icloud.slash` without visible text.
  Wait 10 seconds per entry before showing it so a normal save does not flash it.
  Clear it as soon as that entry is sent. A running timer never shows it.

### Log buttons
- A custom `ButtonStyle` that applies `.pebbleRaised(radius: 34)` and the press behavior from section 12.
- Glyph 30 in `logButtonGlyph`, label in `logButtonLabel`.
- Each button is at least 106 × 106 (about a third of the width minus gaps), well above 44.

### Stop
- The same component as the log buttons, with `stopFill` and `stopLabel`. Raised in both modes.
- VoiceOver label "Stop nursing", hint "Ends and saves the feed".
- Tapping Stop ends the feed at the tap time, writes it locally, then shows the saved banner. There is no confirmation dialog; the entry can be edited later.

### Switch
- On Today: a raised capsule, 44 tall, with `arrow.left.arrow.right` and "Switch to right" or "Switch to left" (`pillLabel`, `textPrimary`).
- If no side is set, the pill says "Set side" and offers Left and Right. Choosing a side records the change and brings back the Switch pill.
- Switching records the side change at the tap time. The timer keeps running.
  Link each side change to the open start ID
  ([recorded choice A](https://github.com/changelog-app/changelog/issues/222#issuecomment-7719489826)).

### Estimate box
- Dashed outline only. The off card is one button (`nextFeedEstimate`) at
  least 44 pt high. Tap anywhere on it to open Settings at Next feed estimate.
  Use the VoiceOver hint "Opens Settings" and move focus to the toggle.
- Tap other states for [estimate details](feed-estimate-addendum.md). Never set an alarm or reminder for a feed.
- Hide the box and dismiss details while nursing. When idle, show the off or no-feed copy below if needed.
- With the [pump reminder](pump-reminder-addendum.md#a-what-does-the-row-show) on: feed left, pump right; the pump alone while nursing or with the estimate off.

### Stop and Switch (every page, only while a feed runs)
- One tray right above the tabs, also on pages behind Settings: "Stop nursing" (`stopFill`, `stopLabel`, nursing glyph) left, Switch or "Set side" right.
- Never two active copies. A hold on Stop opens its ring on Today only.
- With Offline or Stop showing, the footer has the page's background. The bar alone floats over the rows.

### Saved message
One message for everything logged, changed or removed, on every page. Look, place, touch: [saved message](saved-message-addendum.md).
- Overlay at the app's root, over pages and under the ring. Nothing on the page moves or changes size.
- Full-width band, `surfaceRaised`, no shadow, no icon. 60 pt high, more only where its two lines need it.
- Title, second line where there is one, Undo, Edit. After a removal: Undo only, Edit's place stays empty.
- Today: 16 pt above the log buttons. Buttons scrolled away, Trends, Settings, pages behind it: above the bar, or above Stop and Switch.
- Report the local save only, after the write commits. No sync subtitle or follow-up confirmation.
- 8 s with Undo, 4 s without. Refused changes: 8 s, no buttons, not counted under an open drawer. Swipe away sideways or down.
- Next save replaces it at once. Undo and Edit need a touch that began on this message after 0.2 s.
- Announce once, for example "Feed saved".

### Failed save
- Same overlay, at the top of the page, over it. Pages behind Settings: under the navigation bar.
- Leading `exclamationmark.circle`. Title "Couldn't save the feed"; the entry's time and details, so two failures can be told apart; "Your entry is kept on this screen."
- Newest first. Height capped, scrolls inside, always leaves the saved message its room. Nothing scrolls the page to a failure.
- Retry is primary; Discard drops the pending entry without confirmation or a write. Waits for one of them.
- Both buttons have 44 pt targets and entry-specific VoiceOver labels. Stack them at accessibility text sizes.
- A failed Undo stands here once, with its reason and Retry.
- Keep other log controls enabled while the journal is readable, including Stop and Switch. No success haptic for a failed save.

### Nav buttons
- 44 pt glass circles, only in sheets and on pages behind Settings. Today, Trends and Settings have none.

### Offline button
- One row, `icloud.slash` and "Offline", in Today's footer above Stop and the tabs. Tap to open Settings › Caregivers.
- Show when the last sync pass or membership check found the shared log offline or unavailable.
  A socket-only error after a good pass does not show it.
- Clear it automatically after a successful sync. Never show it on a phone that does not share.

### Tab bar
- Today, Trends, Settings in one glass capsule, + in a glass circle to the right ([bottom bar](bottom-bar-addendum.md)).
  `TabView` keeps the pages; its own bar is hidden, because it can't leave the same room for + on every page.
- Tabs never move. Settings leaves the + slot empty. No minimizing.
- + : "Log" (`logAnything`) on Today, "Add measurement" (`addMeasurement`) on Trends.

### Home Screen widget
Care times uses the [12-hour day line](widgets-addendum.md#5-care-times-per-family)
in all three sizes. Tap anywhere to open Today. StandBy shows times only.
Use whole minutes, never seconds or an estimate countdown.
Quick log has [small and medium layouts](widgets-addendum.md#6-quick-log-360).
Bottle repeats the last bottle; without one it opens the Bottle sheet in the app. In locked StandBy every other button logs
directly, and Bottle does when there is one to repeat.
In full color with their background, both use [Clay](widget-background-addendum.md): one warm face, 1 pt edge on idle keys, no totals strip.

### Lock Screen widgets
[Two rectangles only](lock-screen-addendum.md). Care times keeps both heads and the day line.
Next feed estimate pairs an approximate clock time with time since the last feed.
Opt-in through the widget gallery. Times only, shown while locked. Whole minutes.
No feed or diaper kind, side, amounts, totals or names. A dashed glyph marks the estimated time.
Next feed drops visible row labels. VoiceOver keeps “Last feed” and “Estimated feed at”.

### Timer Live Activity
- Lock Screen and Dynamic Island: stop counting at the final end time. Never wake the app to tick.
  Follow the [approved design](live-activity-addendum.md) for compact minutes, app glyphs,
  Stop and nursing-only Switch side on the Lock Screen and expanded Island.
- Show nursing only when the local session cache confirms the kind.
  A push can beat the journal merge. Show elapsed time without a kind in that case.
- Nursing names the current side in title, glyph and speech ([addendum B](live-activity-addendum.md#b-lock-screen)).
- Mark care values `.privacySensitive()`. Never show the caregiver, amount or notes.

## 12. Motion

| What | How |
|---|---|
| Press (light, dark) | `.scaleEffect(isPressed ? 0.97 : 1)`, `.animation(.spring(response: 0.4, dampingFraction: 0.85), value: isPressed)` |
| Press (Reduce Motion on) | No scale. `.opacity(isPressed ? 0.7 : 1)`, `.easeOut(duration: 0.12)` |
| Timer digits | None. Digits change without rolling: rolling even one digit each second is too much work for a feed of 20 to 40 minutes (#906) |
| Saved message and failed save in and out | Opacity, 0.2 s; no animation with Reduce Motion. |
| New Timeline row | `.transition(.opacity.combined(with: .move(edge: .top)))`, 0.25 s |
| Partner's entry arriving | Same as a new row, with no other highlight |

Read Reduce Motion with `@Environment(\.accessibilityReduceMotion)`.

## 13. Haptics

| Event | SwiftUI | UIKit equivalent |
|---|---|---|
| Press a log button, Switch or Stop | None | None |
| Save committed (any entry, both modes) | `.sensoryFeedback(.success, trigger: savedCount)` | `UINotificationFeedbackGenerator().notificationOccurred(.success)` |
| Save failed | `.sensoryFeedback(.warning, trigger: failedCount)` | `UINotificationFeedbackGenerator().notificationOccurred(.warning)` |
| Partner's entry synced in | None | None |

Trigger `savedCount` only from the persistence layer's success callback, never from the button action.

## 14. Copy

Voice: plain, short and calm. No exclamation marks. Never cute about the baby, and no medical claims.

**Today**
- Titles: "Today" (6 AM to 8 PM), "Tonight" (8 PM to 6 AM).
- Running card title: "Nursing, left side" / "Nursing, right side" / "Nursing, both sides".
- Timer: "8m 42s" plus "elapsed". From one hour: "1h 05m" plus "elapsed".
- Running subtitle: "Started 2:32 PM".
- Side pill: "Set side" when no side is set; "Switch to right" / "Switch to left" otherwise.
- Stop button: "Stop nursing".
- Records: "Bottle, 120 mL" (unit follows the user setting: mL or fl oz); "Diaper, wet" / "Diaper, dirty" / "Diaper, mixed"; "2h 5min ago, by Partner"; "45min ago, by you".
- Idle card: "Last feed"; "Ended 12min ago"; "3min, nursing, right side"; "At 3:20 AM." Show "under 1 min" below 60 seconds.
- Log buttons: "Bottle", "Nursing", "Diaper".

**Estimate**
- "Next feed estimate: around 5:15 PM"
- "Next feed estimate: around now"
- "No feed logged since 3:20 AM"
- "Using 3h as a fallback." (use the actual fallback)
- "Based on recent feeds."
- "Every 2h 30min, from your setting."
- "Next feed estimate is off"
- "Turn it on in Settings."
- "Next feed estimate: after the first feed"

**Entries**
- Saved edit: "Changes saved". It stays 8 seconds with "Undo", after the edit drawer and an amount slide. Saved deletion: "Entry removed from Timeline", with "Undo" for 8 seconds.
- Undo of a new entry: "Entry removed from Timeline" with "Undo". Undo of an edit, removal, stop or switch: no new message; VoiceOver says "Change undone" or "Nursing resumed".
- Failed Undo: reason and "Retry" at the top of the page. Retry the same correction.
- Clear the previous Undo when a new deletion saves, the phone changes logs or accounts, or the phone erases its data.
- Show the reason for a wrong value under its control: future time, end before start, overlapping feeds. Closing then saves nothing: "Change not saved." plus the reason.
- "Sunday, 14 December. 3 feeds, 3 diapers, 1 in progress."
- "Since 8 PM: 3 feeds, 3 diapers, 1 in progress."
- Rows: "Diaper, wet" + "by Partner"; "Nursing, right, 14min" + "by you"; "Bottle, 90 mL" + "by Partner".

**Banners**
- Saved: "Feed saved", "Wet diaper saved", "Bottle saved". Second line: [quick log §11](quick-log-addendum.md#11-copy).
- Failed: "Couldn't save the feed" / "Your entry is kept on this screen." / "Retry" / "Discard".

**Empty states**
- Today: "Nothing here yet. Your first entry starts the day."
- Trends: see [Trends addendum](trends-addendum.md#reading-the-chart).

**Formatting rules**
- Today's timer: "8m 42s". [Live Activities](live-activity-addendum.md#c-time-and-island):
  "14min" or "2h 30min".
- Duration text uses whole minutes: "14min", "2h 5min" (owner chat, 2026-12-21).
- Completed Nursing sessions, and pumps timed by older versions, below 60 seconds show "under 1 min" in entry titles; Nursing also in the banner after a stop on Today. At 60 seconds, show "1min".
- Siri: "Nursing stopped. Under 1 minute." At 60 seconds, say "1 minute".
- "Ago" values: "45min ago", "2h 5min ago", "just now" under 1 minute. VoiceOver speaks full units.
- Clock times use the user's locale (`Date.FormatStyle`), for example "2:32 PM".
- Attribution: "by you" for this phone's caregiver, and the partner's display name for the other. The mockups use the placeholder "Partner". "By" means who logged the entry, not who fed or changed the baby.

## 15. Accessibility

### Contrast

Measured with the WCAG 2.x formula on the token colors. Targets are this product's: 7:1 for primary text and running timers, 4.5:1 for other text, and 3:1 for outlines and glyphs that carry meaning.

| Pair | Target | Light | Dark |
|---|---|---|---|
| Primary text on background | 7:1 | 12.9 | 15.3 |
| Primary text on recessed | 7:1 | 11.6 | 16.2 |
| Secondary text on background | 4.5:1 | 6.4 | 8.8 |
| Secondary text on recessed | 4.5:1 | 5.8 | 9.3 |
| Running timer on recessed card | 7:1 | 7.4 | 10.6 |
| Chip glyph on chip | 3:1 | 6.6 | 7.5 |
| Log button label | 4.5:1 | 14.4 | 13.5 |
| Log button glyph | 3:1 | 5.9 | 8.9 |
| Stop or Delete account label on Stop fill | 4.5:1 | 6.1 | 9.3 |
| Estimate outline on background | 3:1 | 3.2 | 3.3 |
| Tab label on mock glass bar (`tabInactive`, mockup) | 4.5:1 | 7.2 | 7.7 |

Check tab visibility and selected tint in both modes. Check glare on a real phone at low brightness, including a cold launch.

### Targets
- 44 × 44 minimum everywhere.
- The smallest controls are the nav buttons (44) and the Stop and Switch buttons.
- Rows are full-width tap targets.

### Dynamic Type
All text uses text styles. At accessibility sizes (`dynamicTypeSize.isAccessibilitySize`):
- **Running card:** stack header, timer and status. The timer caps at 76 pt and may wrap the units to the next line.
- **Log buttons:**
  - Stack log buttons before the cards as full-width raised rows (min height 64, glyph leading, label trailing). Match VoiceOver order to the layout.
  - Then show records and the estimate.
- **Today glyphs:** scale card, tray and action glyphs with Dynamic Type. Cap them to leave room for their labels.
- **Tray rows:** subtitles wrap, and the chip stays. Timeline trailing times move under the title.
- **Stop and Switch:** above the tabs on every page. Stack them at accessibility sizes. Wrap the full Switch label onto two lines when needed; never truncate it. Keep controls tappable without scrolling.
- **AX tray:** all pages use `surfaceRecessed`, radius 34, inset by `screenMargin`. Leave gaps and corners clear. No bar backing.
- **Bottom bar:** labels keep their size; tabs and + have the Large Content Viewer.
- **Saved message:** text scrolls inside, Undo and Edit pinned under it, equal width. Swipe away sideways only.
- Check the glyph caps and pinned controls at AX5 on the smallest supported iPhone, with nursing running.

### VoiceOver
- Last feed: one element. Read "Last feed", time since the feed ended, then duration and side (or bottle details).
- Read "under 1 minute" for completed Nursing and Pump sessions below 60 seconds, and "1 minute" at 60 seconds.
- Running card: one combined element with the label shown in section 11. Switch and Stop are separate buttons.
- Don't announce every second. The elapsed value is read on focus.
- Estimate box: combine both lines into one element. Hide the decorative clock from VoiceOver.
- + is labelled "Log" on Today, "Add measurement" on Trends. Voice Control also takes "Plus".
- Section headers get `.accessibilityAddTraits(.isHeader)`.
- Offline button label: "Offline, newer entries may be missing". Hint: "Opens Caregivers".
- Add "Not synced yet" to the unsent Timeline row's spoken text. Do not make the row icon a separate focus stop.
- Announce save results once with `AccessibilityNotification.Announcement`. Say nothing about healthy sync.
- VoiceOver and Switch Control hold Undo of a removal or edit on every page. Undo of a new entry, stop or switch still expires after 8 seconds.
- Release the hold when the person logs an entry, leaves the page, dismisses the message, or removes another entry. A failed Undo keeps its reason.

### Other settings
- **Reduce Transparency** (`accessibilityReduceTransparency`): the system handles glass bars.
- **Increase Contrast** (`colorSchemeContrast == .increased`):
  - Grain off.
  - Estimate outline uses `textSecondary`.
  - Light-mode recessed surfaces get a 1 pt `separator` stroke.
- **Reduce Motion:** see section 12.

## 16. Behavior rules that affect the design

- **Saving:** the app, Siri, App Shortcuts on the Action button and Quick log widget use the same save function. Care times is read-only. Quick log refreshes after verification without a banner. In the app, the banner and success haptic fire only after the save returns success. On failure, keep the entry, show the failed banner and play the warning haptic.
- **Sync:** healthy sync stays silent. No sync text or icons on a phone that does not share.
  See [Sharing](sharing-addendum.md#what-this-iphone-shares) for problem details and Retry.
  Never say the partner has seen something.
- **One running feed at a time.** A running feed stays on the phone that starts it. Share only the finished entry.
- **Estimate:** hide during nursing. Fixed adds the chosen interval to the latest feed start.
  Automatic groups starts less than 30 minutes from each group's first start.
  Use gaps within 72 hours of the newest group start. Stay in learning mode
  with fewer than six groups or three a day, counted from the first to the newest one. If the overall median exceeds 1.5 times the fallback,
  stay in learning mode unless the window has at least ten groups, five a day, and at least
  three gaps starting in the day or evening bands with a combined median
  at or below that cutoff.
  Add the fallback to the latest ungrouped start while learning. Otherwise add the median gap
  to the newest group start. With three or more gaps starting in the anchor's
  local band, weight that band's median twice and the overall median once.
  Bands start at 06:00, 17:00 and 21:00. Keep "around" after the time
  passes, then "around now". No countdown or notifications.
- **Pump reminder:** one local notification per pump, counted from its start, only if switched on ([rules](pump-reminder-addendum.md#b-when-does-it-come)).

## 17. Mockups

All are iPhone 17 Pro size (402 × 874 pt) rendered at 3x, and all use the same synthetic data.
Mockups predate inline tab titles and quiet sync status. All `night` mockups here and in addenda show the retired palette.
Use them for layout history only. Follow §§2–4 for current colors and depth; omit Settings › Display.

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
