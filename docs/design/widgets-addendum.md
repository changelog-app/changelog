# Pebble addendum: Day line (Home Screen widgets and Timeline)

Extends [`pebble-spec.md`](pebble-spec.md). Section numbers (§) refer to that file.
- **Replaces:** §11 "Home Screen widget".
- **Adds:** the Quick log widget from #360, and a day line above each day in the app.
- **Unchanged:** every value not listed here.
- **Lock Screen widgets:** [rectangular only](lock-screen-addendum.md) for Care times and Next feed estimate (owner, 2026-12-22).

**Status: confirmed by the owner 2026-12-19.**
- **Widgets:** Day line, variant B2 "Last 12 hours".
- **App:** the day line sits at the top of each Timeline day. Since the [one main screen](main-screen-addendum.md) that is Today, below the log buttons. The newest day has none while the [last six hours](first-screen-addendum.md) show on top. "Timeline" below means those entries.
- **Data decisions** are in section 13. ADR 0002 allows the new widget-file fields (owner choice on #432).

**Mockups:** in `mockups/widgets/`.
- **Widgets:** 402 pt Home Screen crops at 3x, with the widget at its real iPhone 17 Pro frame.
- **App screens:** 402 × 874 pt at 3x.
- **Synthetic data only:** 2:41 PM; last bottle 120 mL at 12:36 PM; last diaper wet at 1:56 PM; nursing left started 2:29 PM; interval 3 h. Night is 3:12 AM.

<img src="mockups/widgets/widgets-B2-small-idle-light.png" width="200"> <img src="mockups/widgets/widgets-B2-medium-running-light.png" width="200"> <img src="mockups/widgets/widgets-B2-large-idle-dark.png" width="200"> <img src="mockups/widgets/timeline-dayline-light.png" width="140">

## 1. Decisions (owner)

- **Home Screen first.** Lock Screen widgets followed in [`lock-screen-addendum.md`](lock-screen-addendum.md).
- **Separate widgets.** "Care times" (read-only; small, medium, large) and "Quick log" (buttons; small, medium) are two widget kinds.
- **Show, don't tell.** The day line and glyph chips lead. Text is the detail.
- **Day line B2, "Last 12 hours".** A dial was tried first and took too much space. The owner asked for the timeline in the app as well.
- **The top of Today stays calm.** The day line starts below the log buttons (section 7). Free space above them shows the [last six hours](first-screen-addendum.md) (#915).
- **Whole minutes only.** One timeline entry per minute (existing). No seconds, no ticking text, no countdowns.
- **System appearance only** in widgets. Widgets must read in tinted and clear Home Screen styles.
- **Pumps** have no timer ([#807](https://github.com/changelog-app/changelog/issues/807)), are not feeds and stay off Care times (pump addendum §1). Today's entries show them; Quick log opens their sheet.
- **Units** follow `volumeUnit`.

## 2. Widget kinds

| Kind | Display name | Gallery description | Families | Tap |
|---|---|---|---|---|
| `CareWidgetFile.kind` (existing) | Care times | "See the last 12 hours of feeds and diapers." | `systemSmall`, `systemMedium`, `systemLarge`, `accessoryRectangular` ([Lock Screen addendum](lock-screen-addendum.md) §5) | Anywhere opens Today (`widgetURL`) |
| `QuickLogWidget.kind` | Quick log | "Log a bottle or diaper in one tap, or start and stop timers." plus the [slot guidance](quick-log-widget-addendum.md#a-which-buttons) | `systemSmall`, `systemMedium` | Bottle repeats the last usable bottle or opens the sheet; other buttons log diapers or control timers |

- **Backgrounds:** Care times and Quick log use `surfaceRaised`. Quick log keys use `surfaceRecessed` on Home and the raised fill in StandBy.
  On the Home Screen in full color these tokens come from [Clay](widget-background-addendum.md) (#686), not from the app.
- **Remove** the in-tile "Changelog" / "Changelog · Practice" caption. iOS prints the name under the widget. Practice gets its own marker (section 8).

## 3. Layout grid

These rules fix the floating content and uneven gaps in the shipped widgets.

- **Frames:** use the `widget.sizes` table in [`pebble-tokens.json`](pebble-tokens.json).
  `frame` includes system margins; `content` excludes them. Each row lists its source.
  Tests use the measured extremes and the derived Display Zoom row (#671).
  Lay out inside system margins; don't hard-code the frame.
- **Anchor, don't centre:**
  - The root is `VStack(alignment: .leading, spacing: 0)` with `.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)`.
  - The first block sits on the top margin and the last block on the bottom margin.
  - Leftover height goes into equal `Spacer(minLength:)` gaps between blocks, never above or below.
- **Gaps (4 pt grid):**

| Token | Value | Use |
|---|---|---|
| `tight` | 3 | Hero line to its detail line |
| `chipGap` | 10 | Head chip to its text |
| `flexMin` | 8 (small, medium), 12 (large) | Minimum for each flexible gap between blocks |
| `titleGap` | 8 | Large "Last 12 hours" title to its day line (fixed) |
| `counter.stripPadding` | 8 | Large totals strip, top and bottom (fixed) |
| `buttonGap` | 8 | Quick log buttons |

- **Baselines:** the feed and diaper heads use the same chip, hero and detail sizes, so their baselines line up. Value and unit share a baseline (`HStack(alignment: .firstTextBaseline)`).
- **Columns:** split the top row in half. Both glyphs start at the leading edge of their half. Reserve clearance inside each half; see the [Care times addendum](care-times-addendum.md#a-where-does-each-time-start).

## 4. The day line

The day line appears in Care times and Timeline. Feeds sit above the axis, diapers below, at their start time.

### Window

| Where | Start | End | "Now" position |
|---|---|---|---|
| Care times (all) | now − 12 h | now + 2 h | 6/7 of the width |
| Timeline, a calendar day | 12:00 AM | 12:00 AM next day | Today only |
| Timeline, the top day at night (§10 night summary) | 8 PM | 8 AM | Yes |

The 2 h after now holds the next-feed estimate.

### Drawing, back to front

Draw on the face with no tray, lane tint or shaded hours.

1. **Axis, past:**
   - From window start to now: 2 pt `separator`, round caps, on the vertical centre of the lanes.
   - Hour ticks every hour: 5 pt tall, 1.1 pt wide, `textSecondary` at 40 %.
2. **Axis, future:** from now to window end, 1.2 pt dashed [2, 3] `dayLineEstimate` at full opacity. Increase Contrast uses `textSecondary`. Future ticks stay at 20 %.
3. **Stems:** 1.4 pt `separator`, from the axis to each mark's centre.
4. **Marks:**
   - **Above:** feeds (nursing by side, bottle). **Below:** diapers.
   - **Shape:** a `chipFill` circle with the app glyph at 0.62 × the chip in `chipGlyph`, and a 1.5 pt ring in the surface colour behind it (so overlapping stems read as separate).
   - **Offset:** a mark's centre is chip/2 + `lift` from the axis.
5. **Running feed:**
   - A bar from the feed start to now on the axis, `max(4, chip × 0.3)` thick, round caps, in `runBar` (section 10).
   - Its mark sits above the start: `stopFill` chip with the side glyph in `stopLabel`.
   - The stem is `runBar`.
6. **Estimate marker:**
   - A hollow circle (chip − 1.5) at `nextFeedAround` on the feed side, `surface` fill, 1.5 pt dashed [2.6, 2] `dayLineEstimate`, with a dashed stem.
   - Shown only if the estimate falls inside the window. Hidden while nursing.
   - It never fills, never moves unless the estimate changes, and never changes colour (§1 principle 7). From its minute the marker and stem go; a dashed ring stands around the now dot, below the chips, and the text says "around now" ([around-now addendum](around-now-addendum.md)).
7. **Now dot:**
   - Radius `max(3, chip × 0.18)`, 1.5 pt surface ring.
   - `textPrimary` when idle, `runBar` when a feed runs.
   - Drawn only when now is inside the window.
8. **Labels** under the lanes:
   - Clock hours divisible by 3 (Care times, large Timeline) or 6 (Timeline at default size). Use `Date.FormatStyle` hour only, e.g. "3 AM".
   - "now" in Bold `textPrimary`, centred on now where it fits.
   - Clamp by measured half-width. Place "now" first, then hours in time order. Drop any hour label less than 4 pt from a kept label. Keep its tick.

### Clusters (dense days)

- **When:** within one lane, two marks or clusters whose centres are closer than 0.9 × chip join, closest first. Measure from a cluster's mean x, never from its last mark: a day of evenly spaced feeds must not end up as one chip.
- **Drawn as:** one chip at the cluster's mean x, showing the count (Heavy, 0.56 × chip, `chipGlyph`). A second `chipFill` edge offset 0.18 × chip suggests a stack.
- **Running mark:** never clusters. It is drawn on top, so on a narrow line it can cover part of the feed logged before it.
- **Tap (Timeline):** a cluster scrolls to its newest entry.

### Sizes

| Use | Width × height | Feed chip / diaper chip | `lift` | Labels | Marks |
|---|---|---|---|---|---|
| Small | 132 × 40 | 14 / 13 | 3 | None | Silhouettes (below) |
| Medium | 318 × 54 (41 lanes + 13 labels) | 18 / 16 | 4 | `caption2` | Chips |
| Large | available width × 104 | 22 / 20 | 6 | `caption2` | Chips |
| Timeline, default | tray width − 32 × 78 | 20 / 18 | 6 | `caption2` | Chips |
| Timeline, AX sizes | 2 rows (AM, PM), each (tray − 28 − 50) × 92 | 28 / 26 | 6 | `caption`, capped at 20 | Chips |

- **Silhouettes:** below 15 pt, outline glyphs blur, so marks become filled silhouettes derived from the app glyphs:
  - Nursing: the ring with the filled half, stroke 2.6.
  - Bottle: a filled rounded body.
  - Diaper: the diaper outline, filled.
  - Pump (Timeline only): a capsule.
  - Colours: feeds `logButtonGlyph`, diapers `textSecondary`.
  - Ship them as `glyph-*-fill` symbol variants next to the outline glyphs. They are not SF Symbols stand-ins.

## 5. Care times, per family

**Priority, highest first.** When space runs out, drop from the bottom:
1. Running feed elapsed, else time since the last feed (the hero).
2. Time since the last diaper.
3. The day line.
4. Last feed kind with side or amount; diaper kind.
5. Next-feed estimate (idle) or "Started" time (running).
6. The line's totals (large).

<img src="mockups/widgets/widgets-B2-small-idle-light.png" width="200"> <img src="mockups/widgets/widgets-B2-small-running-dark.png" width="200">

### Small (`systemSmall`, StandBy)

1. **Top row:** 18 pt chips, 3 pt gap, 17 pt digits. Feed shows the last feed glyph or the running chip. Diaper starts at the midpoint. No text suffix.
   - Minutes and whole hours grow with text through xxLarge. A time with both keeps the size that fits.
2. **Practice:** place the capsule on its own leading line below both times.
3. **Day line:** anchor at the bottom. No labels; the solid axis ends at now.

**StandBy** (`showsWidgetContainerBackground` is false): times only (ADR 0002).
- The feed chip is always `glyph-nurse`; running reads "12m" on Small.
- Day line marks are plain dots, feeds above and diapers below. No kind silhouettes.

### Medium (`systemMedium`)

<img src="mockups/widgets/widgets-B2-medium-idle-light.png" width="260"> <img src="mockups/widgets/widgets-B2-medium-dense-light.png" width="260">

1. **Head row:**
   - **Feed group** (leading): chip 32, 10 gap, then:
     - the hero "2h 05m" (`widgetHero` 24) plus "ago" if it fits at full size;
     - 3 below, the detail "Bottle, 120 mL" (`widgetDetail`, `textSecondary`). No milk type (Q4).
   - **Running:** "12m" (`timer`) plus "nursing" if it fits at full size, detail "Left side".
   - **Diaper group:** starts at the midpoint. Same structure: "45m" and optional "ago", detail "Wet" when known.
2. **Day line,** medium size.
3. **Foot line,** 16 tall (`widgetDetail`, `textSecondary`):
   - Idle: the dashed marker icon (14) + "Next feed estimate: **around 3:36 PM**" (time in Semibold `textPrimary`). From that minute: "**around now**".
   - Running: `clock` 14 + "Started 2:29 PM".
   - Estimate off: empty.

### Large (`systemLarge`)

<img src="mockups/widgets/widgets-B2-large-idle-light.png" width="200"> <img src="mockups/widgets/widgets-B2-large-dense-dark.png" width="200">

1. **Head row:** as medium, with chips 40 and hero 26.
2. **Day line:** on the widget face, 8 pt below “Last 12 hours”.
3. **Counters:** directly on the face in [Clay](widget-background-addendum.md); elsewhere a separate edge-to-edge `surfaceRecessed` strip. Keep native horizontal content margins and 8 pt vertical padding. Increase Contrast adds a 1 pt outline. Four equal columns, 4 pt apart. Each is a chip (26), 7 gap, then the number (`widgetCounter`) over the unit (`widgetMicro`):
   - Feeds: nursing chip, "6" "feeds".
   - Bottle: bottle chip, "300" "mL".
   - Wet: wet chip, "5" "wet".
   - Dirty: dirty chip, "3" "dirty".
   - Mixed counts as both. The totals count the 12 hours the line draws, a running feed included
     ([owner, #743](https://github.com/changelog-app/changelog/issues/743)): “Last 12 hours” is true for the whole widget, and midnight changes
     nothing. An entry leaves both in the same step. If one total can't be known, the whole strip hides.
4. **Foot line,** as medium.

## 6. Quick log (#360)

<img src="mockups/widgets/widgets-B2-quicklog-small-running-light.png" width="200">

| Family | Layout |
|---|---|
| Small | Up to four flat tiles in two columns with 8 pt gaps and 18 pt corners. The glyph (24) sits above the label (`widgetCaption`). |
| Medium | Flat tiles fill the content area with 8 pt gaps and 20 pt corners. The idle glyph (20) sits above the title. One row for one or two choices; 2+1, 2+2, or 3+2 for three to five. |

Edit Widget sets slot order and visibility per widget. Empty slots follow Today settings;
Off removes a slot. See [Quick log widget §A](quick-log-widget-addendum.md#a-which-buttons).
On the Home Screen in full color, idle keys get a 1 pt edge. Stop gets none.

- **Stop:** a running session's button becomes `stopFill` with the session glyph and label in `stopLabel`. Never `stop.fill` (pump addendum §12).
  - Small: the glyph (20) above "Stop" and "12min". A longer time that doesn't fit drops “in”: "14h 20m".
  - Medium: the glyph (20) beside “Stop”, with “12min” below in the same caption style.
- **Mode label only:** Demo, Practice and Unavailable appear above the keys. No day line or last-feed row.
- **Wet and Dirty glyphs:** the diaper glyph with a badge at 0.5 × the glyph, filled with the surface behind it. Wet uses `drop.fill`; Dirty uses `circle.fill`.
- **Mixed glyph:** the app's `glyph-mixed`, a left dot and a right drop.

**Actions:** `Button(intent:)`.

| Button | Intent | Notes |
|---|---|---|
| Nursing / Stop | `QuickLogIntent` | The default side matches Today's Start. The app resolves the open session (Q3) |
| Bottle | `LogLastBottleIntent` | Repeat the newest visible bottle with a positive amount and its own milk type. Without one, `OpenBottleSheetIntent` opens the sheet. Save only on submission in that case. |
| Mixed | `QuickLogIntent` | The default diaper button ([#799](https://github.com/changelog-app/changelog/issues/799)). VoiceOver: "Log mixed diaper" |
| Wet / Dirty | `QuickLogIntent` | Only when picked in Edit Widget |
| Pump | `OpenPumpSheetIntent` | Opens the Pump sheet in the app. Never saves, stops or counts |

- **After a tap:** the app verifies the save through the same path Siri uses, then reloads widgets.
- **Bottle units:** a Settings unit change republishes the current snapshot and reloads widgets without a journal read or save.
- **While saving:** mark session buttons `.invalidatableContent()`.
- **[#664 choice A](https://github.com/changelog-app/changelog/issues/664#issuecomment-8018608849):** allow repeats in locked StandBy after first unlock.
  After a verified Bottle, Wet, Dirty or Mixed save, replace the tapped label with “Logged”, then “Logged 2” for a second save.
  Count each action separately. Never show or speak confirmations under redaction, on the Lock Screen or in StandBy.
  No banner. Correct mistakes in Today's entries.

## 7. The day line in the app: Timeline

<img src="mockups/widgets/timeline-dayline-light.png" width="170"> <img src="mockups/widgets/timeline-dayline-dark.png" width="170"> <img src="mockups/widgets/timeline-dayline-night.png" width="170"> <img src="mockups/widgets/timeline-dayline-tapped-light.png" width="170"> <img src="mockups/widgets/timeline-dayline-ax5-light.png" width="170">

**Where.** Each calendar day in Timeline's record tray (§7, §10) starts with a **day header**:
1. The day title: "Sunday, 14 December" (`cardTitle`, `textPrimary`). At night the top day is "Tonight".
2. The day summary (§10 item 4, `meta`, `textSecondary`), moved here from above the tray: "6 feeds, 2 pumps, 6 diapers, 1 in progress." At night: "Since 8 PM: 3 feeds, 3 diapers, 1 in progress." The sync line stays where §10 puts it (practice mode only).
3. 10 below, the Timeline day line (section 4), on `surfaceRecessed`.
   - **Pumps are shown in the app:** a pump chip on the feed side, because Timeline lists them.
   - The estimate marker shows on today's line only, when the estimate is on.
4. Header padding: 14 top, 16 sides, 10 bottom. A 1 pt `separator` follows, then the section headers and rows as now.

**Tap a mark.**
- **Hit testing:** the line has one `SpatialTapGesture`. The tap's y picks the lane (above or below the axis). The nearest mark in that lane within 22 pt horizontally wins, so the hit area is at least 44 pt even when chips are 18–20 pt. A cluster picks its newest entry.
- **Response:**
  - The tray scrolls so the entry's row is centred (`ScrollViewReader.scrollTo(entry.id, anchor: .center)`).
  - The row gets a `chipFill` highlight that fades after 1.5 s.
  - The mark gets a 2 pt `textPrimary` ring until the highlight fades.
  - No popover; the row is the detail.
- **Motion:** light and dark use `.easeInOut(duration: 0.3)` for the scroll. With Reduce Motion, jump and show the highlight without a fade.
- **Running mark:** tapping it opens the running row's editor (§10: running feeds are editable).
- **Haptics:** none.

**Top of Today.** Where there is room, the [last six hours](first-screen-addendum.md) with the app's icons (#915, replaces the owner rule "no day line there"). The newest day then shows only its title and summary.
- A slim 12-hour line inside Today's running card was considered and rejected. It adds a third visual layer to the screen that must stay calm at 3 AM.
- The whole day still belongs to the entries below.

**Accessibility sizes** (`dynamicTypeSize.isAccessibilitySize`):
- The line folds into two rows, "AM" and "PM" (each 12 h).
- Each row has a leading label (`caption` Bold, `textSecondary`, 44 wide) and chips 28 / 26.
- Labels show only "6 AM" / "6 PM" and "now", in `caption` capped at 20.
- The title and summary wrap above it, as `timeline-dayline-ax5-light.png` shows (scrolled past the running row).

## 8. States

| State | Care times | Timeline line |
|---|---|---|
| Idle | Section 5 | Section 7 |
| Nursing running | Running bar to now; head shows elapsed; estimate hidden; "Started 2:29 PM" | Running bar and chip; tap opens the editor |
| Estimate off | Foot line empty; no marker | No marker |
| Estimate beyond now + 2 h | No marker; the foot line still states it (Q12) | n/a |
| Dense day | Clusters (section 4) | Clusters; tap scrolls to the newest |
| No entries in the window | Axis and now dot only; head shows the last feed and diaper as usual | Axis only |
| No feed or no diaper ever | Head: "Not logged" (`widgetValue`) in place of that hero | n/a |
| Empty journal | Axis only; "No entries yet." (`widgetValue`) in place of the head row | §14 empty state |
| Snapshot unreadable | "Unavailable", retry after 15 min (existing) | n/a |
| Practice journal | A "Practice" capsule (`widgetCaption`, `chipFill`, 18 tall) leads the foot line. On small it takes its own line below both times. On short medium faces it sits beside the day line. | §10 practice rules |
| Over 12 h since the last feed | The feed mark is off the line; the head keeps the time, in whole hours if needed | n/a |
| Redacted (privacy) | Home Screen and StandBy: `.privacySensitive()` on all care content: the hero, details, marks and bar hide; the axis stays. A running feed draws like an idle one: neutral chip, no timer color, "Started" line or estimate foot; totals speech hidden (#626). Lock Screen families show times while locked ([Lock Screen addendum](lock-screen-addendum.md) §8) | n/a |
| StandBy | Times only: fixed feed glyph, plain-dot marks (section 5) | n/a |

## 9. Glyphs

- **Reuse the app's custom glyphs** (§9): `glyph-bottle`, `glyph-diaper`, `glyph-nurse` / `glyph-nurseR` (both sides: `circle.fill`), `glyph-pump`.
- **New silhouettes** (section 4): `glyph-nurse-fill`, `glyph-nurseR-fill`, `glyph-bottle-fill`, `glyph-diaper-fill`, `glyph-pump-fill`. Use them only below 15 pt.
- **New Wet and Dirty composites** for counters and Quick log (section 6). Quick log also uses `glyph-mixed`.
- **Helpers:** `clock` (Started), `drop.fill`, `circle.fill`.

| Where | Size | Colour |
|---|---|---|
| Head chip (small, medium, large) | 28 / 32 / 40 chip, glyph 0.56 × | `chipGlyph` on `chipFill`; running `stopLabel` on `stopFill` |
| Day line chips | Section 4, glyph 0.62 × | `chipGlyph` on `chipFill` |
| Silhouettes | Section 4 | Feeds `logButtonGlyph`, diapers `textSecondary` |
| Counters | 26 chip | `chipGlyph` on `chipFill` |
| Quick log | 24 (small), 20 (medium) | `logButtonGlyph`; Stop `stopLabel` |

## 10. Type and colour

### Type (sizes at the default content size)

SF Pro Rounded; `.monospacedDigit()` on numbers.

| Token | Size / line | Weight | SwiftUI | Used for |
|---|---|---|---|---|
| `widgetHero` | 24 (medium), 26 (large), 17 (small) | Bold | `@ScaledMetric(relativeTo: .title2)` | "2h 05m", "12m", "45m" |
| `widgetHeroUnit` | 0.5 × hero | Bold | Same font and baseline | "h", "m" |
| `widgetValue` | 17/20 | Semibold | `.headline` | "Not logged", "No entries yet.", Quick log medium labels at 15 |
| `widgetDetail` | 13/16 | Medium | `.footnote.weight(.medium)` | "ago", "Bottle, 120 mL", foot line |
| `widgetCaption` | 12/15 | Semibold | `.caption.weight(.semibold)` | Large chart title, Quick log small and medium Stop labels |
| `widgetMicro` | 11/13 | Medium | `.caption2.weight(.medium)` | Day line labels, counter units. The medium mockup uses 10; use the text style |
| `widgetCounter` | 19/21 | Bold | `@ScaledMetric(relativeTo: .title3) var counter = 19` | Counter numbers |

**Copy** (additions to §14):
- **Hero:** "2h 05m" from one hour, "45m" below, "0m" for a feed running under a minute. "just now" (`widgetValue`) for an idle event under a minute.
- **Fit:** drop the suffix, draw at 78%, then floor to whole hours. Don't abbreviate the VoiceOver duration.
- **Detail lines:** keep the §14 forms ("2h 5min ago", "45min").
- **Labels:** "Last 12 hours", "now", "Started 2:29 PM", "Next feed estimate: around 3:36 PM".

### Colour per appearance

Tinted, Clear and StandBy. On the Home Screen in full color see [Clay](widget-background-addendum.md#a-one-face-across-families).

| Element | Token | Light | Dark |
|---|---|---|---|
| Care times and Quick log background | `surfaceRaised` | `#FFF8EC` | `#272018` |
| Large totals strip, idle Quick log keys | `surfaceRecessed` | `#EEDFC6` | `#120E09` |
| Axis, stems | `separator` | `#E0CEAF` | `#362D22` |
| Hour ticks, labels | `textSecondary` | `#62513C` | `#C2B29C` |
| Mark chip / glyph | `chipFill` / `chipGlyph` | `#F2DAB0` / `#6B3F0E` | `#3A2C18` / `#F2B565` |
| Running bar, running stem (new `runBar`) | `stopFill` | `#9A4C1C` | `#F2B565` |
| Running chip | `stopFill` / `stopLabel` | `#9A4C1C` / `#FFFFFF` | `#F2B565` / `#2A1A06` |
| Estimate marker (new `dayLineEstimate`) | | `#887358` | `#897860` |
| Future axis | `dayLineEstimate` | `#887358` | `#897860` |
| Now dot (idle) | `textPrimary` | `#2E2418` | `#F5EADB` |
| Hero idle / running | `textPrimary` / `timer` | `#2E2418` / `#643B0D` | `#F5EADB` / `#F2B565` |

**Why `dayLineEstimate`:** `estimateOutline` is 2.9:1 on `surfaceRecessed` (light) and on `surfaceRaised` (dark), below the 3:1 target. The new values clear 3:1 on both surfaces (section 11).

### Tinted and clear Home Screens

Branch on `@Environment(\.widgetRenderingMode)`.
- **Accent group** (`.widgetAccentable()`): feed marks, the running bar and chip, the head feed chip, the running hero.
- **Default group:** diaper marks, the axis, labels, text.
- **In `.accented`:**
  - Fills become `.primary.opacity(0.16)` (chips, totals strip, keys).
  - Images use `.widgetAccentedRenderingMode(.accentedDesaturated)`.
- Feeds and diapers still differ by side of the axis and by glyph, not by colour.
- Verify tinted and clear rendering in the CI widget capture where it can render them; otherwise check on device (Q9, section 15).

## 11. Accessibility

### Contrast (WCAG 2.x)

Targets as §15: 7:1 for primary text and timers, 4.5:1 for other text, 3:1 for meaningful marks.

| Pair | Target | Light | Dark |
|---|---|---|---|
| Hero idle (`textPrimary` on `surfaceRaised`) | 7:1 | 14.4 | 13.5 |
| Hero running (`timer` on `surfaceRaised`) | 7:1 | 9.2 | 8.9 |
| Detail, labels on widget (`textSecondary` on `surfaceRaised`) | 4.5:1 | 7.2 | 7.8 |
| Totals captions (`textSecondary` on `surfaceRecessed`) | 4.5:1 | 5.8 | 9.3 |
| Mark glyph (`chipGlyph` on `chipFill`) | 3:1 | 6.6 | 7.5 |
| Silhouette, feed (`logButtonGlyph` on `surfaceRaised`) | 3:1 | 5.9 | 8.9 |
| Silhouette, diaper (`textSecondary` on `surfaceRaised`) | 3:1 | 7.2 | 7.8 |
| Running bar on widget (`runBar` on `surfaceRaised`) | 3:1 | 5.8 | 8.9 |
| Estimate marker on widget (`dayLineEstimate` on `surfaceRaised`) | 3:1 | 4.3 | 3.8 |
| Now dot (`textPrimary` on surface) | 3:1 | 14.4 | 13.5 |
| Selected-mark ring (`textPrimary` on `surfaceRecessed`) | 3:1 | 11.6 | 16.2 |

- **The axis is decorative** (`separator` on the surface is 1.1–1.5:1). Position comes from the marks and labels.
- **Chips** are 1.1–1.3:1 against the surface, as in the app; the glyph identifies them.
- **Increase Contrast:**
  - The axis becomes `textSecondary` at 60 %.
  - Chips get a 1 pt `estimateOutline` stroke.
  - Recessed shapes get a 1 pt `separator` stroke (§15).
  - In [Clay](widget-background-addendum.md) the axis, chip and key edges and estimate dashes use full `textSecondary`.

### Dynamic Type

- **Widgets:**
  - Cap at `.dynamicTypeSize(...DynamicTypeSize.xxLarge)`. Only text scales; the line and chips keep their size.
  - Within the cap, `ViewThatFits` drops in the priority order of section 5. Medium: (1) full; (2) no detail lines; (3) no foot line (VoiceOver still reads it). Large counters put units under the numbers.
  - Before a text would be cut off it shrinks, never below 9 pt: detail lines to 50 %, counters to 45 %, “No entries yet.” to 65 %,
    Quick log Small titles and its mode label to 55 % ([decision on #671](https://github.com/changelog-app/changelog/issues/671#issuecomment-8109059322)).
    A duration counts by its digits: in Care times, `h` and `m` stay half their size ([units, listed exceptions](https://github.com/changelog-app/changelog/issues/671#issuecomment-8110685566)).
  - Check xSmall, Large and xxLarge.
- **Timeline:** see section 7 (AM and PM rows at accessibility sizes). Check AX5 on the smallest iPhone with nursing and pumping running.

### VoiceOver

- **Day line in widgets:** one element. Label "Last 12 hours". Value, e.g.: "5 feeds and 5 diapers. Last feed, bottle, 2 hours 5 minutes ago. Nursing in progress since 2:29 PM." Marks are hidden.
- **Day line in Timeline:** one element. Label "Day line, Sunday 14 December". The value is the summary sentence plus "Last feed 12:36 PM."
  - Marks are hidden: the rows below are the accessible list, so VoiceOver users don't get 15 extra stops.
  - The day title carries the action "Go to latest entry", which scrolls to and focuses the newest row. It stays when the day has no line; VoiceOver then reads the summary text.
- **Care times sections**, in order:
  - Feed: "Last feed, bottle, 120 milliliters, 2 hours 5 minutes ago." or "Nursing, left side, 12 minutes elapsed, started 2:29 PM."
  - Diaper: "Last diaper, wet, 45 minutes ago." (kind from `lastDiaperKind`, Q1)
  - Estimate: "Next feed estimate: around 3:36 PM.", from that minute "around now." Small says it on the day line.
  - Large: "Last 12 hours: 6 feeds, 300 milliliters by bottle, 5 wet, 3 dirty."
- **Never read the hero string.** Spell durations. Don't announce every minute.
- **Quick log:** read each button in slot order, not the last feed. "Start nursing"; "Stop nursing, 12 minutes"; "Log bottle", hint "Repeats the last amount and milk type. If there’s no previous bottle, opens Changelog."; "Log wet diaper"; "Log dirty diaper"; "Log pump", hint "Opens Changelog.". Hidden details use idle timer names with no time.

### Other

- **Privacy:** `.privacySensitive()` on all care content, including the marks (their positions reveal times). Home Screen and StandBy only: Lock Screen families show times while locked ([owner L5 B](https://github.com/changelog-app/changelog/issues/79#issuecomment-7884069023), [Lock Screen addendum](lock-screen-addendum.md) §8).
- **Colour never carries meaning alone.** Running is a bar plus "nursing"/"elapsed" text. Feed or diaper is the lane and the glyph. The estimate is dashed and labelled in text.

## 12. Tokens (add to `pebble-tokens.json`)

Add them with the implementation: `tests/test_pebble_tokens.py` requires the `color` palettes to match `App/Pebble/PebbleTokens.swift`.

```json
{
  "color": {
    "runBar":          { "light": "#9A4C1C", "dark": "#F2B565" },
    "dayLineEstimate": { "light": "#887358", "dark": "#897860" }
  },
  "dayLine": {
    "window": { "widgetPastMinutes": 720, "widgetFutureMinutes": 120,
                "timeline": "calendarDay", "timelineNight": ["20:00", "08:00"] },
    "axis": { "pastWidth": 2, "futureWidth": 1.2, "futureDash": [2, 3], "tickHeight": 5, "tickWidth": 1.1,
              "tickOpacityPast": 0.4, "tickOpacityFuture": 0.2 },
    "stemWidth": 1.4, "chipRing": 1.5, "chipGlyphRatio": 0.62, "clusterThresholdRatio": 0.9, "clusterCountRatio": 0.56,
    "runBarRatio": 0.3, "runBarMin": 4, "nowDotRatio": 0.18, "nowDotMin": 3,
    "estimateMarkerInset": 1.5, "estimateDash": [2.6, 2], "labelEveryHours": { "widget": 3, "timeline": 6 }, "labelNowClearance": 50,
    "sizes": {
      "small":    { "width": 132, "height": 40,  "feedChip": 14, "diaperChip": 13, "lift": 3, "marks": "silhouette" },
      "medium":   { "width": 318, "height": 54,  "feedChip": 18, "diaperChip": 16, "lift": 4, "labelHeight": 13 },
      "large":    { "width": 294, "height": 104, "feedChip": 22, "diaperChip": 20, "lift": 6, "labelHeight": 13 },
      "timeline": { "height": 78, "feedChip": 20, "diaperChip": 18, "lift": 6, "hitSlop": 22 },
      "timelineAX": { "rowHeight": 92, "feedChip": 28, "diaperChip": 26, "rowLabelWidth": 44, "labelMax": 20 }
    }
  },
  "widget": {
    "gap": { "tight": 3, "chipGap": 10, "flexMinSmallMedium": 8, "flexMinLarge": 12, "titleGap": 8, "buttonGap": 8 },
    "headChip": { "small": 18, "medium": 32, "large": 40 },
    "hero": { "small": 17, "medium": 24, "large": 26, "unitScale": 0.5 },
    "counter": { "chip": 26, "gap": 7, "columnGap": 4, "number": 19, "stripPadding": 8 },
    "quickLog": { "smallTile": 62, "smallRadius": 18, "smallGlyph": 24, "mediumRadius": 20, "mediumGlyph": 20 },
    "dynamicTypeCap": "xxLarge"
  },
  "timelineDayHeader": { "padding": [14, 16, 10, 16], "titleToSummary": 2, "summaryToLine": 10, "selectedRing": 2, "highlightSeconds": 1.5 }
}
```

## 13. Data

### Care times widget

**What `WidgetSnapshot` has today:**
- `runningFeedStart`, `runningFeedSide`
- `lastFeedStart`, `lastFeed` (kind, side, mL)
- `lastDiaper` (date only)
- `nextFeedAround`
- `today` (feeds, bottle total, wet, dirty). Gone since [#743](https://github.com/changelog-app/changelog/issues/743): the totals count `marks`.
- `recent` (≤ 5: date and kind)
- `volumeUnit`, `practice`

The heads, foot line, counters and the running bar are covered. **The day line needs every feed and diaper in the window**, and `recent` holds only 5 entries (about 3–6 hours).

**Addition: `marks`** (Q10, Q11):

```swift
public struct Mark: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable { case nursing, bottle, diaper }
  public let date: Date      // start time
  public let kind: Kind
  public let side: Side?     // nursing only, for the half-circle glyph
}
/// Feeds and diapers that started at or after generatedAt − 12 h, oldest first, at most 48.
public let marks: [Mark]?
```

- **Why 12 h is enough:** the window starts at now − 12 h, and now ≥ `generatedAt`. Every save already reloads the timeline (#359), so later entries arrive with a new snapshot.
- **Cap: 48** (Q11). The synthetic dense day (18 feeds and 11 diapers in 24 h) puts 14 marks in a 12-hour window, so 48 leaves room for about three times that. It is about 2 KB of JSON.
- **Totals** ([#743](https://github.com/changelog-app/changelog/issues/743)): a bottle mark also has `amount` (mL, 0 if none was logged), a diaper mark `diaper` (wet, dirty, mixed). Missing means unknown. `countsFrom`: the marks are complete since then. In the distant future if one was left out (more than 48, dated ahead of the clock, or readable only by a newer build): totals hide, marks stay. Nil after a push without the entries.
- **Excluded:** pumps (Care times ignores them; Q7), notes, growth, corrections.
- **Running nursing** is not a mark. It's drawn from `runningFeedStart`.
- **Compatibility:** decode with `decodeIfPresent`. When `marks` is nil (a snapshot written by an older app), draw the marks `recent` covers. `recent` can later be derived from `marks`.

**Other additions,** both optional and decoded with `decodeIfPresent`:
- `lastDiaperKind` (Q1): wet, dirty or mixed.
- `runningPumpStart` (Q2): removed by #807. Older files still open; the field is ignored.

### Decisions (owner, 2026-12-19)

| # | Question | Decision |
|---|---|---|
| Q1 | Add `lastDiaperKind`? | Yes. "Wet" under the diaper hero; VoiceOver reads it |
| Q2 | Add `runningPumpStart`? | Yes; removed again by #807, Pump has no timer |
| Q3 | Add open session IDs? | Implementer's call. The intent may resolve the open session itself |
| Q4 | Add the bottle's milk type? | No. Milk type stays out of the widget file; the detail stays "Bottle, 120 mL" |
| Q5 | Measure the last feed from its start or its end? | Start, as the existing estimate rule (§16) |
| Q7 | Show pumps on Care times? | No. Pumps stay off Care times (pump addendum §1) |
| Q9 | Does iOS 27's Clear Home Screen render widgets as `.accented`? | Verify tinted and clear rendering in the CI widget capture where possible; otherwise note it for device QA |
| Q10 | Add `marks`? | Yes, as specified above |
| Q11 | The `marks` cap; a diaper kind on `Mark`? | Cap 48. No diaper kind |
| Q12 | Show the estimate marker when the estimate is beyond now + 2 h? | No. Hide the marker; the foot line states the estimate |

Q6 and Q8 applied only to the rejected dial and are retired.

**ADR 0002.** The [owner's choice on #432](https://github.com/changelog-app/changelog/pull/432#issuecomment-7861397168) amends [ADR 0002 "Widget snapshot"](../decisions/0002-storage.md#widget-snapshot) to allow `marks` (12 h; date, kind, nursing side; at most 48), `runningPumpStart` (start time only; removed by #807) and `lastDiaperKind`. [#743 choice A](https://github.com/changelog-app/changelog/issues/743#issuecomment-8090149134) adds a bottle's amount and a diaper's kind to its mark. Milk type, notes, growth, names and pump amounts stay out. Lock Screen and StandBy stay times-only. The remote `widget-summary` carries what a widget shows ([sync design §9.4](../sync-design.md#94-widget-content)).

### Timeline

**No new data.** The app has the journal. The line reads the day's entries the tray already shows, and tap-to-scroll uses the existing entry IDs.

## 14. SwiftUI sketch (implementer's call)

```swift
struct DayLine: View {
  struct Mark: Identifiable { let id: UUID?; let date: Date; let kind: Kind; let side: Side? }
  let window: ClosedRange<Date>
  let now: Date
  let marks: [Mark]
  let running: Date?            // nursing start
  let estimate: Date?
  let style: DayLineStyle       // sizes from section 4
  var onSelect: ((Mark) -> Void)? = nil
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    GeometryReader { geo in
      let x = { (d: Date) in style.inset + (d.timeIntervalSince(window.lowerBound) / window.duration) * (geo.size.width - 2 * style.inset) }
      ZStack(alignment: .topLeading) {
        Canvas { ctx, size in /* axis, ticks, stems, running bar, now dot, estimate marker */ }
        ForEach(clustered(marks, x: x)) { cluster in MarkChip(cluster, style: style).position(...) }
      }
    }
    .frame(height: style.height)
    .contentShape(Rectangle())
    .gesture(SpatialTapGesture().onEnded { tap in /* lane by y; nearest mark within style.hitSlop */ })
    .accessibilityElement(children: .ignore)
  }
}
```

- **Rendering:**
  - Widgets draw the static parts in `Canvas` (no animation) and chips as views, so `.widgetAccentable()` can apply per group.
  - The timeline provider keeps one entry per minute. The line moves left by about 0.4 pt per minute at medium width.
- **Timeline header:** a `DayHeader` view inside the tray. Use `ScrollViewReader` for tap-to-scroll and `@State var highlighted: UUID?` for the row highlight.
- **Files:**
  - Add `DayLine.swift` (shared by the app and the widget target), `QuickLogWidget.swift` and the `glyph-*-fill` assets.
  - Replace `CareDetailsView` with `CareMediumView` and `CareLargeView`.

## 15. Tests and QA

- **Unit tests:**
  - Window maths and the x position of a mark at the window edges.
  - Clustering at the 0.9 × chip threshold.
  - The estimate is hidden outside the window and while nursing.
  - `marks` is filtered to 12 h and capped; nil `marks` falls back to `recent`.
  - Mixed diapers count as both.
  - Totals count the line's entries at every time, and hide if one is unknown.
  - The hero formatter: "0m", "45m", "2h 05m", "26h 05m".
- **Previews:** every family in light, dark and accented, at the default size and at xxLarge. Include the dense-day data.
- **CI capture (Q9):** capture the widgets in tinted and clear where the simulator renders them. List any mode CI can't capture for device QA.
- **Device check:**
  - Home Screen light, dark, tinted and clear (whatever CI didn't capture); StandBy shows times only.
  - Home Screen and StandBy redact care data. Lock Screen times stay visible while locked.
  - Quick log with nursing running; check both widgets update within seconds.
  - Cross midnight: neither the totals nor the line change.
- **Timeline:**
  - At 06:05, keep "now" and the 6 AM tick. Hide the colliding hour label. Capture the full-day axis in light, dark and AX5.
  - Tap marks and clusters; check the row highlight.
  - Dark mode at low brightness.
  - AX5 with nursing running on the smallest iPhone.
  - VoiceOver: the day title with "Go to latest entry", the summary element, then the rows.

## 16. Frames

All in `mockups/widgets/`.

| File | Shows |
|---|---|
| `widgets-B2-small-idle-light.png`, `widgets-B2-small-running-dark.png` | Care times, small |
| `widgets-B2-medium-idle-light.png`, `widgets-B2-medium-running-light.png` | Care times, medium |
| `widgets-B2-large-idle-light.png`, `widgets-B2-large-idle-dark.png` | Care times, large |
| `widgets-B2-medium-dense-light.png`, `widgets-B2-large-dense-dark.png` | Dense day (18 feeds and 11 diapers in 24 h); clusters |
| `widgets-B2-quicklog-small-running-light.png`, `widgets-B2-quicklog-medium-running-dark.png` | Quick log, nursing running; medium's header is historical |
| `timeline-dayline-{light,dark}.png` | Timeline day header with the line, nursing running, 2:41 PM |
| `timeline-dayline-night.png` | Night palette, 3:12 AM, "Tonight" 8 PM–8 AM window |
| `timeline-dayline-tapped-light.png` | After tapping the 12:36 PM bottle |
| `timeline-dayline-ax5-light.png` | AX5: AM and PM rows |

No frames for tinted or clear Home Screens: section 10 describes them; capture them in CI or check on device (Q9).
