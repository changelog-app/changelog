# Pebble addendum: Day line (Home Screen widgets and Timeline)

Extends [`pebble-spec.md`](pebble-spec.md). Section numbers (§) refer to that file.
- **Replaces:** §11 "Home Screen widget".
- **Adds:** the Quick log widget from #360, and a day line in each Timeline day.
- **Unchanged:** Today (owner rule: Today stays uncluttered), and every value not listed here.
- **Lock Screen widgets:** [rectangular-only draft](lock-screen-addendum.md) for Care times and Next feed estimate (owner, 2026-12-22).

**Status: confirmed by the owner 2026-12-19.**
- **Widgets:** Day line, variant B2 "Last 12 hours".
- **App:** the day line sits at the top of each Timeline day. Timeline only; Today is unchanged.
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
- **Today stays uncluttered.** The in-app line lives on Timeline (section 7).
- **Whole minutes only.** One timeline entry per minute (existing). No seconds, no ticking text, no countdowns.
- **System appearance only** in widgets. The night palette applies to the in-app line only (§2). Widgets must read in tinted and clear Home Screen styles.
- **Pumps.** Nursing and pumping can run together. Pumps are not feeds and stay off Care times (pump addendum §1). Quick log and Timeline show them.
- **Units** follow `volumeUnit`.

## 2. Widget kinds

| Kind | Display name | Gallery description | Families | Tap |
|---|---|---|---|---|
| `CareWidgetFile.kind` (existing) | Care times | "See the last 12 hours of feeds and diapers." | `systemSmall`, `systemMedium`, `systemLarge`, `accessoryRectangular` ([Lock Screen addendum](lock-screen-addendum.md) §5) | Anywhere opens Today (`widgetURL`) |
| `QuickLogWidget.kind` (new) | Quick log | "Log a diaper or start and stop timers." | `systemSmall`, `systemMedium` | Buttons run App Intents; Bottle opens the bottle sheet |

- **Backgrounds:** Care times keeps `.containerBackground(palette.surfaceRaised, for: .widget)`. Quick log uses `palette.background`, so its raised buttons read as raised.
- **Remove** the in-tile "Changelog" / "Changelog · Practice" caption. iOS prints the name under the widget. Practice gets its own marker (section 8).

## 3. Layout grid

These rules fix the floating content and uneven gaps in the shipped widgets.

- **Frames:** measured on iPhone 17 Pro, small 164 × 164, medium 350 × 164, large 350 × 364. Never hard-code them; lay out inside the container with the system content margins (16 on iPhone).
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
| `groupGap` | 16 | Feed group to diaper group (minimum; the diaper group is trailing-aligned) |
| `trayGap` | 8 | Inside the large tray: title, line |
| `buttonGap` | 8 | Quick log buttons |

- **Baselines:** the feed and diaper heads use the same chip, hero and detail sizes, so their baselines line up. Value and unit share a baseline (`HStack(alignment: .firstTextBaseline)`).

## 4. The day line

A component, `DayLine`, used by every Care times family, Quick log medium and Timeline. It draws a time axis. Feeds sit above the axis, diapers below, at their start time.

### Window

| Where | Start | End | "Now" position |
|---|---|---|---|
| Care times (all) | now − 12 h | now + 2 h | 6/7 of the width |
| Quick log medium | now − 3 h | now + 30 min | 6/7 |
| Timeline, a calendar day | 12:00 AM | 12:00 AM next day | Today only |
| Timeline, the top day at night (§10 night summary) | 8 PM | 8 AM | Yes |

The 2 h after now holds the next-feed estimate.

### Drawing, back to front

1. **Night band:** 8 PM to 6 AM. A rectangle the full lane height, radius 5. `separator` at 55 % (light) or 70 % (dark, night). Decorative.
2. **Axis, past:**
   - From window start to now: 2 pt `separator`, round caps, on the vertical centre of the lanes.
   - Hour ticks every hour: 5 pt tall, 1.1 pt wide, `textSecondary` at 40 %.
3. **Axis, future:** from now to window end, 1.2 pt dashed [2, 3] `estimateOutline` at 80 %. Its ticks are at 20 %.
4. **Stems:** 1.4 pt `separator`, from the axis to each mark's centre.
5. **Marks:**
   - **Above:** feeds (nursing by side, bottle). **Below:** diapers.
   - **Shape:** a `chipFill` circle with the app glyph at 0.62 × the chip in `chipGlyph`, and a 1.5 pt ring in the surface colour behind it (so overlapping stems read as separate).
   - **Offset:** a mark's centre is chip/2 + `lift` from the axis.
6. **Running feed:**
   - A bar from the feed start to now on the axis, `max(4, chip × 0.3)` thick, round caps, in `runBar` (section 10).
   - Its mark sits above the start: `stopFill` chip with the side glyph in `stopLabel`. At night, add a 1.5 pt `stopLabel` ring.
   - The stem is `runBar`.
7. **Estimate marker:**
   - A hollow circle (chip − 1.5) at `nextFeedAround` on the feed side, `surface` fill, 1.5 pt dashed [2.6, 2] `dayLineEstimate`, with a dashed stem.
   - Shown only if the estimate falls inside the window. Hidden while nursing.
   - It never fills, never moves unless the estimate changes, and never changes colour (§1 principle 7). After its time passes it stays hollow; the text keeps "around".
8. **Now dot:**
   - Radius `max(3, chip × 0.18)`, 1.5 pt surface ring.
   - `textPrimary` when idle, `runBar` when a feed runs.
   - Drawn only when now is inside the window.
9. **Labels** under the lanes:
   - Clock hours divisible by 3 (Care times, large Timeline) or 6 (Timeline at default size). Use `Date.FormatStyle` hour only, e.g. "3 AM".
   - "now" in Bold `textPrimary`, centred on now where it fits.
   - Clamp by measured half-width. Place "now" first, then hours in time order. Drop any hour label less than 4 pt from a kept label. Keep its tick.

### Clusters (dense days)

- **When:** within one lane, a mark whose centre is closer than 0.9 × chip to the previous mark joins its cluster.
- **Drawn as:** one chip at the cluster's mean x, showing the count (Heavy, 0.56 × chip, `chipGlyph`). A second `chipFill` edge offset 0.18 × chip suggests a stack.
- **Running mark:** never clusters.
- **Tap (Timeline):** a cluster scrolls to its newest entry.

### Sizes

| Use | Width × height | Feed chip / diaper chip | `lift` | Labels | Marks |
|---|---|---|---|---|---|
| Small | 132 × 40 | 14 / 13 | 3 | None | Silhouettes (below) |
| Medium | 318 × 54 (41 lanes + 13 labels) | 18 / 16 | 4 | `caption2` | Chips |
| Large | 294 × 104 (inside the tray) | 22 / 20 | 6 | `caption2` | Chips |
| Quick log medium | 150 × 26 | 11 / 10 | 2 | None | Silhouettes |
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
6. Today's totals (large).

<img src="mockups/widgets/widgets-B2-small-idle-light.png" width="200"> <img src="mockups/widgets/widgets-B2-small-running-dark.png" width="200">

### Small (`systemSmall`, StandBy)

Three blocks with two equal flexible gaps:
1. **Top row:**
   - Leading: the feed chip, 28. Idle: the last feed's glyph (bottle, or nursing side). Running: the side glyph on `stopFill`.
   - Trailing: the diaper glyph (13, `textSecondary`) and "45min" (`widgetCaption`, `textSecondary`).
2. **Hero:**
   - Idle: "2h 05m" (`widgetHero` 28, `textPrimary`) + "ago" (`widgetDetail`).
   - Running: "12m" (`timer`) + "nursing".
3. **Day line,** small size (section 4). No labels; now is implied by the right end of the solid axis.

**StandBy** (`showsWidgetContainerBackground` is false): times only (ADR 0002).
- The feed chip is always `glyph-nurse`; running is "12m" + "feed".
- Day line marks are plain dots, feeds above and diapers below. No kind silhouettes.

### Medium (`systemMedium`)

<img src="mockups/widgets/widgets-B2-medium-idle-light.png" width="260"> <img src="mockups/widgets/widgets-B2-medium-dense-light.png" width="260">

1. **Head row:**
   - **Feed group** (leading): chip 32, 10 gap, then:
     - the hero "2h 05m" (`widgetHero` 24) + "ago";
     - 3 below, the detail "Bottle, 120 mL" (`widgetDetail`, `textSecondary`). No milk type (Q4).
   - **Running:** "12m" (`timer`) + "nursing", detail "Left side".
   - **Diaper group** (trailing-aligned): the same structure, "45m" + "ago", detail "Wet" (Q1; without `lastDiaperKind`, no detail line).
2. **Day line,** medium size.
3. **Foot line,** 16 tall (`widgetDetail`, `textSecondary`):
   - Idle: the dashed marker icon (14) + "Next feed estimate: **around 3:36 PM**" (time in Semibold `textPrimary`).
   - Running: `clock` 14 + "Started 2:29 PM".
   - Estimate off: empty.

### Large (`systemLarge`)

<img src="mockups/widgets/widgets-B2-large-idle-light.png" width="200"> <img src="mockups/widgets/widgets-B2-large-dense-dark.png" width="200">

1. **Head row:** as medium, with chips 40 and hero 26.
2. **Tray:** recessed (§4), radius 20, padding 11 top, 12 sides, 10 bottom.
   - "Last 12 hours" (`widgetCaption`, `textSecondary`).
   - 8 below, the large day line. Marks get a ring in `surfaceRecessed`.
3. **Counters:** four equal columns, 4 apart. Each is a chip (26), 7 gap, then the number (`widgetCounter`) over the unit (`widgetMicro`):
   - Feeds: nursing chip, "6" "feeds".
   - Bottle: bottle chip, "300" "mL".
   - Wet: wet chip, "5" "wet".
   - Dirty: dirty chip, "3" "dirty".
   - Mixed counts as both, as `WidgetSnapshot.Today` does. Counts are for the calendar day; the line is for 12 hours. The tray title says which.
4. **Foot line,** as medium.

## 6. Quick log (#360)

<img src="mockups/widgets/widgets-B2-quicklog-small-running-light.png" width="200"> <img src="mockups/widgets/widgets-B2-quicklog-medium-running-dark.png" width="200">

| Family | Layout |
|---|---|
| Small | 2 × 2 raised tiles, 62 × 62, radius 18, 8 apart, pinned to the corners: Nursing, Bottle / Wet, Dirty. The glyph (24) sits above the label (`widgetCaption`) |
| Medium | **Top row,** 26 tall: the Quick log day line (150 × 26) leading, the status trailing. **Then two rows of capsules,** 40 tall, radius 20, 8 apart: Bottle, Wet, Dirty (thirds); Nursing, Pump (halves; the session slots from the pump addendum §2). Leading glyph 20, 8 gap, label `widgetValue` at 15. Hidden log buttons drop out: [quick-log addendum](quick-log-addendum.md) §5.4 |

- **Stop:** a running session's button becomes `stopFill` with the session glyph and label in `stopLabel`. Never `stop.fill` (pump addendum §12).
  - Small: the glyph (20) above "Stop" and "12min".
  - Medium: "Stop nursing" / "Stop pumping".
- **Medium status:**
  - Idle: "Last feed **2h 5min ago**".
  - Running: the side glyph (`runBar`) and "**12min**" (`timer`).
  - Both running: the nursing part, then the pump glyph and "**6min**".
- **Wet and Dirty glyphs:** the diaper glyph with a badge at 0.5 × the glyph, filled with the surface behind it. Wet uses `drop.fill`; Dirty uses `circle.fill`.

**Actions:** `Button(intent:)`.

| Button | Intent | Notes |
|---|---|---|
| Nursing / Stop | `StartNursingIntent` / `StopNursingIntent` | The default side matches Today's Start. Stop may carry the start ID it was shown for, or resolve the open session itself (Q3) |
| Bottle | An intent that opens the app on the bottle sheet (`openAppWhenRun`) | Needs an amount; never logs blind. Not `Link`: `systemSmall` doesn't support it |
| Wet / Dirty | `LogDiaperIntent(.wet)` / `(.dirty)` | Mixed stays in the app |
| Pump / Stop | `StartPumpingIntent` / `StopPumpingIntent` | Stop shows from `runningPumpStart` (Q2) |

- **After a tap:** saves go through the Siri/Controls path, then reload widgets and controls.
- **While saving:** mark the status and session buttons `.invalidatableContent()`.
- **No banner** in the widget. A mistaken tap shows in the status within seconds and is fixed in Timeline.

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
- **Motion:** light and dark use `.easeInOut(duration: 0.3)` for the scroll. At night or with Reduce Motion, jump and show the highlight without a fade.
- **Running mark:** tapping it opens the running row's editor (§10: running feeds are editable).
- **Haptics:** none.

**Today.** Unchanged (owner rule).
- A slim 12-hour line inside Today's running card was considered and rejected. It adds a third visual layer to the screen that must stay calm at 3 AM.
- Today already answers "what's happening now"; the line answers "how has the day gone", which belongs on Timeline.

**Night palette** (section 10 colours):
- The running bar and stem use `timer` (`#F0AC68`) instead of `stopFill`, whose night value is near-black.
- The running chip gets a 1.5 pt `stopLabel` ring.
- No shadows. Night bands are drawn but are faint by design.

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
| Pumping running (only) | Care times ignores pumps (pump addendum §1); Quick log shows it | Pump chip at its start; no bar (the line draws one bar, for nursing) |
| Nursing and pumping | Nursing bar only | Nursing bar; pump chip at its start |
| Estimate off | Foot line empty; no marker | No marker |
| Estimate beyond now + 2 h | No marker; the foot line still states it (Q12) | n/a |
| Dense day | Clusters (section 4) | Clusters; tap scrolls to the newest |
| No entries in the window | Axis and now dot only; head shows the last feed and diaper as usual | Axis only |
| No feed or no diaper ever | Head: "Not logged" (`widgetValue`) in place of that hero | n/a |
| Empty journal | Axis only; "No entries yet." (`widgetValue`) in place of the head row | §14 empty state |
| Snapshot unreadable | "Unavailable", retry after 15 min (existing) | n/a |
| Practice journal | A "Practice" capsule (`widgetCaption`, `chipFill`, 18 tall) leads the foot line; on small it replaces the diaper time | §10 practice rules |
| Over 12 h since the last feed | The feed mark is off the line; the hero still says "14h 20m" | n/a |
| Redacted (privacy) | Home Screen and StandBy: `.privacySensitive()` on all care content: the hero, details, marks and bar hide; the axis stays. Lock Screen families show times while locked ([Lock Screen addendum](lock-screen-addendum.md) §8) | n/a |
| StandBy | Times only: fixed feed glyph, plain-dot marks (section 5) | n/a |

## 9. Glyphs

- **Reuse the app's custom glyphs** (§9): `glyph-bottle`, `glyph-diaper`, `glyph-nurse` / `glyph-nurseR` (both sides: `circle.fill`), `glyph-pump`.
- **New silhouettes** (section 4): `glyph-nurse-fill`, `glyph-nurseR-fill`, `glyph-bottle-fill`, `glyph-diaper-fill`, `glyph-pump-fill`. Use them only below 15 pt.
- **New Wet and Dirty composites** for counters and Quick log (section 6).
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
| `widgetHero` | 24 (medium), 26 (large), 28 (small) | Bold | `@ScaledMetric(relativeTo: .title2) var hero = 24` | "2h 05m", "12m", "45m" |
| `widgetHeroUnit` | 0.5 × hero | Bold | Same font; 0.5 em space after "h" | "h", "m" |
| `widgetValue` | 17/20 | Semibold | `.headline` | "Not logged", "No entries yet.", Quick log medium labels at 15 |
| `widgetDetail` | 13/16 | Medium | `.footnote.weight(.medium)` | "ago", "Bottle, 120 mL", foot line |
| `widgetCaption` | 12/15 | Semibold | `.caption.weight(.semibold)` | "45min" (small), tray title, Quick log small labels |
| `widgetMicro` | 11/13 | Medium | `.caption2.weight(.medium)` | Day line labels, counter units. The medium mockup uses 10; use the text style |
| `widgetCounter` | 19/21 | Bold | `@ScaledMetric(relativeTo: .title3) var counter = 19` | Counter numbers |

**Copy** (additions to §14):
- **Hero:** "2h 05m" from one hour, "45m" below, "0m" for a feed running under a minute. "just now" (`widgetValue`) for an idle event under a minute.
- **Detail lines:** keep the §14 forms ("2h 5min ago", "45min").
- **Labels:** "Last 12 hours", "now", "Started 2:29 PM", "Next feed estimate: around 3:36 PM".

### Colour per appearance

| Element | Token | Light | Dark | Night (app only) |
|---|---|---|---|---|
| Care times background | `surfaceRaised` | `#FFF8EC` | `#272018` | n/a |
| Quick log background | `background` | `#F6EBD9` | `#1A150F` | n/a |
| Large tray, Timeline tray | `surfaceRecessed` | `#EEDFC6` | `#120E09` | `#140D06` |
| Axis, stems, night band | `separator` | `#E0CEAF` | `#362D22` | `#26190C` |
| Hour ticks, labels | `textSecondary` | `#62513C` | `#C2B29C` | `#B47C45` |
| Mark chip / glyph | `chipFill` / `chipGlyph` | `#F2DAB0` / `#6B3F0E` | `#3A2C18` / `#F2B565` | `#1F1409` / `#E8A15E` |
| Running bar, running stem (new `runBar`) | `stopFill` in light and dark; `timer` at night | `#9A4C1C` | `#F2B565` | `#F0AC68` |
| Running chip | `stopFill` / `stopLabel` | `#9A4C1C` / `#FFFFFF` | `#F2B565` / `#2A1A06` | `#2C1B0B` / `#F0AC68` + 1.5 pt `stopLabel` ring |
| Estimate marker (new `dayLineEstimate`) | | `#887358` | `#897860` | `#8A6A48` |
| Future axis | `estimateOutline` | `#957F62` | `#756650` | `#7C5634` |
| Now dot (idle) | `textPrimary` | `#2E2418` | `#F5EADB` | `#E8A15E` |
| Hero idle / running | `textPrimary` / `timer` | `#2E2418` / `#643B0D` | `#F5EADB` / `#F2B565` | n/a |

**Why `dayLineEstimate`:** `estimateOutline` is 2.9:1 on `surfaceRecessed` (light) and on `surfaceRaised` (dark), below the 3:1 target. The new values clear 3:1 on both surfaces (section 11).

### Tinted and clear Home Screens

Branch on `@Environment(\.widgetRenderingMode)`.
- **Accent group** (`.widgetAccentable()`): feed marks, the running bar and chip, the head feed chip, the running hero.
- **Default group:** diaper marks, the axis, labels, text.
- **In `.accented`:**
  - Fills become `.primary.opacity(0.16)` (chips, tray).
  - Shadows and night bands are off.
  - Images use `.widgetAccentedRenderingMode(.accentedDesaturated)`.
- Feeds and diapers still differ by side of the axis and by glyph, not by colour.
- Verify tinted and clear rendering in the CI widget capture where it can render them; otherwise check on device (Q9, section 15).

## 11. Accessibility

### Contrast (WCAG 2.x)

Targets as §15: 7:1 for primary text and timers, 4.5:1 for other text, 3:1 for meaningful marks.

| Pair | Target | Light | Dark | Night |
|---|---|---|---|---|
| Hero idle (`textPrimary` on `surfaceRaised`) | 7:1 | 14.4 | 13.5 | n/a |
| Hero running (`timer` on `surfaceRaised`) | 7:1 | 9.2 | 8.9 | n/a |
| Detail, labels on widget (`textSecondary` on `surfaceRaised`) | 4.5:1 | 7.2 | 7.8 | n/a |
| Labels on tray (`textSecondary` on `surfaceRecessed`) | 4.5:1 | 5.8 | 9.3 | 5.4 |
| Mark glyph (`chipGlyph` on `chipFill`) | 3:1 | 6.6 | 7.5 | 8.3 |
| Silhouette, feed (`logButtonGlyph` on `surfaceRaised`) | 3:1 | 5.9 | 8.9 | n/a |
| Silhouette, diaper (`textSecondary` on `surfaceRaised`) | 3:1 | 7.2 | 7.8 | n/a |
| Running bar on widget (`runBar` on `surfaceRaised`) | 3:1 | 5.8 | 8.9 | n/a |
| Running bar on tray (`runBar` on `surfaceRecessed`) | 3:1 | 4.7 | 10.6 | 9.9 |
| Estimate marker on widget (`dayLineEstimate` on `surfaceRaised`) | 3:1 | 4.3 | 3.8 | n/a |
| Estimate marker on tray (`dayLineEstimate` on `surfaceRecessed`) | 3:1 | 3.5 | 4.5 | 3.9 |
| Now dot (`textPrimary` on surface) | 3:1 | 14.4 | 13.5 | 8.9 |
| Selected-mark ring (`textPrimary` on `surfaceRecessed`) | 3:1 | 11.6 | 16.2 | 8.9 |

- **The axis is decorative** (`separator` on the surface is 1.1–1.5:1). Position comes from the marks and labels.
- **Chips** are 1.1–1.3:1 against the surface, as in the app; the glyph identifies them.
- **Increase Contrast:**
  - The axis becomes `textSecondary` at 60 %.
  - Chips get a 1 pt `estimateOutline` stroke.
  - Recessed shapes get a 1 pt `separator` stroke (§15).

### Dynamic Type

- **Widgets:**
  - Cap at `.dynamicTypeSize(...DynamicTypeSize.xxLarge)`. Only text scales; the line and chips keep their size.
  - Within the cap, `ViewThatFits` drops in the priority order of section 5. Medium: (1) full; (2) no detail lines; (3) no foot line (VoiceOver still reads it). Large counters put units under the numbers.
  - Check xSmall, Large and xxLarge.
- **Timeline:** see section 7 (AM and PM rows at accessibility sizes). Check AX5 on the smallest iPhone with nursing and pumping running.

### VoiceOver

- **Day line in widgets:** one element. Label "Last 12 hours". Value, e.g.: "5 feeds and 5 diapers. Last feed, bottle, 2 hours 5 minutes ago. Nursing in progress since 2:29 PM." Marks are hidden.
- **Day line in Timeline:** one element. Label "Day line, Sunday 14 December". The value is the summary sentence plus "Last feed 12:36 PM."
  - Marks are hidden: the rows below are the accessible list, so VoiceOver users don't get 15 extra stops.
  - Add `.accessibilityAction(named: "Go to latest entry")`, which scrolls to and focuses the newest row.
- **Care times sections**, in order:
  - Feed: "Last feed, bottle, 120 milliliters, 2 hours 5 minutes ago." or "Nursing, left side, 12 minutes elapsed, started 2:29 PM."
  - Diaper: "Last diaper, wet, 45 minutes ago." (kind from `lastDiaperKind`, Q1)
  - Estimate: "Next feed estimate: around 3:36 PM."
  - Large: "Today: 6 feeds, 300 milliliters by bottle, 5 wet, 3 dirty."
- **Never read the hero string.** Spell durations. Don't announce every minute.
- **Quick log:** "Start nursing"; "Stop nursing, 12 minutes"; "Log bottle", hint "Opens Changelog to enter the amount"; "Log wet diaper"; "Log dirty diaper"; "Start pumping"; "Stop pumping, 6 minutes".

### Other

- **Privacy:** `.privacySensitive()` on all care content, including the marks (their positions reveal times). Home Screen and StandBy only: Lock Screen families show times while locked ([owner L5 B](https://github.com/changelog-app/changelog/issues/79#issuecomment-7884069023), [Lock Screen addendum](lock-screen-addendum.md) §8).
- **Colour never carries meaning alone.** Running is a bar plus "nursing"/"elapsed" text. Feed or diaper is the lane and the glyph. The estimate is dashed and labelled in text.

## 12. Tokens (add to `pebble-tokens.json`)

Add them with the implementation: `tests/test_pebble_tokens.py` requires the `color` palettes to match `App/Pebble/PebbleTokens.swift`.

```json
{
  "color": {
    "runBar":          { "light": "#9A4C1C", "dark": "#F2B565", "night": "#F0AC68" },
    "dayLineEstimate": { "light": "#887358", "dark": "#897860", "night": "#8A6A48" }
  },
  "dayLine": {
    "window": { "widgetPastMinutes": 720, "widgetFutureMinutes": 120, "quickLogPastMinutes": 180, "quickLogFutureMinutes": 30,
                "timeline": "calendarDay", "timelineNight": ["20:00", "08:00"] },
    "nightBand": { "from": "20:00", "to": "06:00", "radius": 5, "opacityLight": 0.55, "opacityDark": 0.7 },
    "axis": { "pastWidth": 2, "futureWidth": 1.2, "futureDash": [2, 3], "futureOpacity": 0.8, "tickHeight": 5, "tickWidth": 1.1,
              "tickOpacityPast": 0.4, "tickOpacityFuture": 0.2 },
    "stemWidth": 1.4, "chipRing": 1.5, "chipGlyphRatio": 0.62, "clusterThresholdRatio": 0.9, "clusterCountRatio": 0.56,
    "runBarRatio": 0.3, "runBarMin": 4, "nowDotRatio": 0.18, "nowDotMin": 3,
    "estimateMarkerInset": 1.5, "estimateDash": [2.6, 2], "labelEveryHours": { "widget": 3, "timeline": 6 }, "labelNowClearance": 50,
    "sizes": {
      "small":    { "width": 132, "height": 40,  "feedChip": 14, "diaperChip": 13, "lift": 3, "marks": "silhouette" },
      "medium":   { "width": 318, "height": 54,  "feedChip": 18, "diaperChip": 16, "lift": 4, "labelHeight": 13 },
      "large":    { "width": 294, "height": 104, "feedChip": 22, "diaperChip": 20, "lift": 6, "labelHeight": 13 },
      "quickLog": { "width": 150, "height": 26,  "feedChip": 11, "diaperChip": 10, "lift": 2, "marks": "silhouette" },
      "timeline": { "height": 78, "feedChip": 20, "diaperChip": 18, "lift": 6, "hitSlop": 22 },
      "timelineAX": { "rowHeight": 92, "feedChip": 28, "diaperChip": 26, "rowLabelWidth": 44, "labelMax": 20 }
    }
  },
  "widget": {
    "gap": { "tight": 3, "chipGap": 10, "flexMinSmallMedium": 8, "flexMinLarge": 12, "groupGap": 16, "trayGap": 8, "buttonGap": 8 },
    "headChip": { "small": 28, "medium": 32, "large": 40 },
    "hero": { "small": 28, "medium": 24, "large": 26, "unitScale": 0.5, "unitSpaceEm": 0.5 },
    "largeTray": { "radius": 20, "padding": [11, 12, 10, 12] },
    "counter": { "chip": 26, "gap": 7, "columnGap": 4, "number": 19 },
    "quickLog": { "smallTile": 62, "smallRadius": 18, "smallGlyph": 24, "mediumHeight": 40, "mediumRadius": 20, "mediumGlyph": 20, "statusHeight": 26 },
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
- `today` (feeds, bottle total, wet, dirty)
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
- **Cap: 48** (Q11). The synthetic dense day (18 feeds and 11 diapers in 24 h) puts 14 marks in a 12-hour window, so 48 leaves room for about three times that. It is about 2 KB of JSON. `Mark` has no diaper kind.
- **Excluded:** pumps (Care times ignores them; Q7), notes, growth, corrections.
- **Running nursing** is not a mark. It's drawn from `runningFeedStart`.
- **Compatibility:** decode with `decodeIfPresent`. When `marks` is nil (a snapshot written by an older app), draw the marks `recent` covers. `recent` can later be derived from `marks`.

**Other additions,** both optional and decoded with `decodeIfPresent`:
- `lastDiaperKind` (Q1): wet, dirty or mixed.
- `runningPumpStart` (Q2): the running pump's start time only, for Quick log's Stop pumping and its minutes. No amounts.

### Decisions (owner, 2026-12-19)

| # | Question | Decision |
|---|---|---|
| Q1 | Add `lastDiaperKind`? | Yes. "Wet" under the diaper hero; VoiceOver reads it |
| Q2 | Add `runningPumpStart`? | Yes. Quick log shows Stop pumping and its minutes |
| Q3 | Add open session IDs? | Implementer's call. The intent may resolve the open session itself |
| Q4 | Add the bottle's milk type? | No. Milk type stays out of the widget file; the detail stays "Bottle, 120 mL" |
| Q5 | Measure the last feed from its start or its end? | Start, as the existing estimate rule (§16) |
| Q7 | Show pumps on Care times? | No. Pumps stay off Care times (pump addendum §1) |
| Q9 | Does iOS 27's Clear Home Screen render widgets as `.accented`? | Verify tinted and clear rendering in the CI widget capture where possible; otherwise note it for device QA |
| Q10 | Add `marks`? | Yes, as specified above |
| Q11 | The `marks` cap; a diaper kind on `Mark`? | Cap 48. No diaper kind |
| Q12 | Show the estimate marker when the estimate is beyond now + 2 h? | No. Hide the marker; the foot line states the estimate |

Q6 and Q8 applied only to the rejected dial and are retired.

**ADR 0002.** The [owner's choice on #432](https://github.com/changelog-app/changelog/pull/432#issuecomment-7861397168) amends [ADR 0002 "Widget snapshot"](../decisions/0002-storage.md#widget-snapshot) to allow `marks` (12 h; date, kind, nursing side; at most 48), `runningPumpStart` (start time only) and `lastDiaperKind`. Milk type, notes, growth, names and pump amounts stay out. Lock Screen, StandBy and the remote `widget-summary` stay times-only.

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
        Canvas { ctx, size in /* night bands, axis, ticks, stems, running bar, now dot, estimate marker */ }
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
  - The hero formatter: "0m", "45m", "2h 05m", "26h 05m".
- **Previews:** every family in light, dark and accented, at the default size and at xxLarge. Include the dense-day data.
- **CI capture (Q9):** capture the widgets in tinted and clear where the simulator renders them. List any mode CI can't capture for device QA.
- **Device check:**
  - Home Screen light, dark, tinted and clear (whatever CI didn't capture); StandBy shows times only.
  - Home Screen and StandBy redact care data. Lock Screen times stay visible while locked.
  - Quick log with nursing and pumping together; check both widgets update within seconds.
  - Cross midnight: today's counters reset, and the 12-hour line doesn't.
- **Timeline:**
  - At 06:05, keep "now" and the 6 AM tick. Hide the colliding hour label. Capture the full-day axis in light, night and AX5.
  - Tap marks and clusters; check the row highlight.
  - Night palette at low brightness.
  - AX5 with both timers on the smallest iPhone.
  - VoiceOver: the summary element, then the rows; "Go to latest entry".

## 16. Frames

All in `mockups/widgets/`.

| File | Shows |
|---|---|
| `widgets-B2-small-idle-light.png`, `widgets-B2-small-running-dark.png` | Care times, small |
| `widgets-B2-medium-idle-light.png`, `widgets-B2-medium-running-light.png` | Care times, medium |
| `widgets-B2-large-idle-light.png`, `widgets-B2-large-idle-dark.png` | Care times, large |
| `widgets-B2-medium-dense-light.png`, `widgets-B2-large-dense-dark.png` | Dense day (18 feeds and 11 diapers in 24 h); clusters |
| `widgets-B2-quicklog-small-running-light.png`, `widgets-B2-quicklog-medium-running-dark.png` | Quick log, nursing running |
| `timeline-dayline-{light,dark}.png` | Timeline day header with the line, nursing running, 2:41 PM |
| `timeline-dayline-night.png` | Night palette, 3:12 AM, "Tonight" 8 PM–8 AM window |
| `timeline-dayline-tapped-light.png` | After tapping the 12:36 PM bottle |
| `timeline-dayline-ax5-light.png` | AX5: AM and PM rows |

No frames for tinted or clear Home Screens: section 10 describes them; capture them in CI or check on device (Q9).
