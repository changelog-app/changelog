# Pebble addendum: Lock Screen widgets

Extends [`pebble-spec.md`](pebble-spec.md) and [`widgets-addendum.md`](widgets-addendum.md). Section numbers (§) refer to `pebble-spec.md`; "widgets §" to the widgets addendum.
- **Replaces:** §11 "Lock Screen widget (accessoryRectangular)". §11 "Lock Screen widgets" now points here.
- **Adds:** three single-type Lock Screen widgets: Last feed, Last diaper, Next feed estimate.
- **Unchanged:** Home Screen widgets, StandBy, Quick log, the Timer Live Activity.

**Status: confirmed by the owner 2026-12-20** ([#79 comment](https://github.com/changelog-app/changelog/issues/79#issuecomment-7884069023)). Picks L1 B, L2 A, L3 B, L4 A, L5 B, L6 A, L7 A (section 1).

**Mockups:** in `mockups/lock-screen/`.
- Full Lock Screens: iPhone 17 Pro, 402 × 874 pt at 3x. Widgets sit in the bottom row.
- Close-ups: 402 pt boards at 3x.
- **Synthetic data only:** Sunday, December 14, 2:41 PM. Last feed 12:36 PM, last diaper 1:56 PM, next feed estimate around 3:36 PM (3 h interval). Running: nursing from 2:29 PM. The wallpaper is a generated dark red gradient.

<img src="mockups/lock-screen/lock-screen-idle.png" width="200"> <img src="mockups/lock-screen/lock-screen-running.png" width="200">

## 1. Decisions

| # | Decision | Source |
|---|---|---|
| L1 | Separate widgets: Last feed, Last diaper, Next feed estimate. Care times stays the combined one | owner, #79 2026-12-20 |
| L2 | `accessoryCircular`: glyph + time. Next feed estimate: dashed rim + "around" + time | owner, #79 2026-12-20 |
| L3 | `accessoryRectangular` (Care times): feed and diaper heads over a small day line (widgets §5 medium, shrunk) | owner, #79 2026-12-20 |
| L4 | `accessoryInline`: one type per widget | owner, #79 2026-12-20 |
| L5 | Times show while locked. Times only: no kind, side, amount or names. Lock Screen families drop `.privacySensitive()` | owner, #79 2026-12-20 |
| L6 | Diaper kind stays off the Lock Screen (ADR 0002) | owner, #79 2026-12-20 |
| L7 | Next feed estimate allowed on the Lock Screen: "around 3:36 PM", never "due" | owner, #79 2026-12-20 |
| L8 | Glyphs and the day line lead; text supports. No "Updated" line. Whole minutes, never seconds | owner preferences, relayed 2026-12-20 |

**Rejected in round 1:**
- **One configurable widget** ("Show: …"): hides the type behind Edit Widget. An `AppIntentConfiguration` on Care times would also add the option to Home Screen sizes.
- **Circular ring:** the type's marks on a 12-hour dial (last 10 h, next 2 h) around the time.
- **Circular dial:** feeds on the rim, diapers inside, both times in the centre at 10.5 pt.
- **Rectangular rows:** glyph + time + "ago" twice (today's layout with glyphs). **Rectangular single type:** one hero over that type's lane.
- **Combined inline:** "2 h 5 min, diaper 45 min" truncates beside the date; inline shows one glyph only.
- **Blur times while locked** (§11 until now): unreadable in Always On and before Face ID.
- **Diaper kind badge** on the Lock Screen.
- **A gauge filling toward the estimate:** a countdown; §1 principle 7 forbids it. Not offered.

## 2. Widget kinds

| Kind | Display name | Gallery description | Lock Screen families |
|---|---|---|---|
| `CareWidgetFile.kind` (existing) | Care times | "See the last 12 hours of feeds and diapers." (existing) | `accessoryRectangular` (Home sizes unchanged) |
| `LastFeedWidget.kind` (new) | Last feed | "See how long since the last feed." | `accessoryCircular`, `accessoryInline` |
| `LastDiaperWidget.kind` (new) | Last diaper | "See how long since the last diaper." | `accessoryCircular`, `accessoryInline` |
| `NextFeedWidget.kind` (new) | Next feed estimate | "See the next feed estimate." | `accessoryCircular`, `accessoryInline` |

- **Gallery:** seven Lock Screen tiles. Existing Care times placements keep working.
- **Configuration:** `StaticConfiguration` for all four. No App Intent parameters.
- **Tap:** opens Today (`widgetURL(CareWidgetFile.todayURL)`).
- **Shared:** one `CareWidgetProvider`, one snapshot, one entry per minute.
- **Every kind** uses `.pushHandler(CarePushHandler.self)`. The handler stages the token when any care kind is placed.
  `SnapshotPublisher` reloads every care kind (`App/CareLog.swift`).

## 3. Rendering

- **Sizes:** the HIG lists 72 × 72, 160 × 72 and 234 × 26 pt for 390–393 pt screens and has no 402 pt row. Lay out inside the container; never hard-code. Check on iPhone 17 Pro.
- **Vibrant:** the Lock Screen renders `.vibrant`, so palette colours don't apply. Match widgets § hierarchy and glyphs, not colours.
  - `.primary`: glyphs, times, feed marks, the running bar, the now dot.
  - `.secondary`: "ago", "around", "feed", diaper marks, the estimate marker.
  - `.tertiary`: axis, ticks, night band.
  - Mockups approximate these as 100 %, 72 % and 40 % white.
- **Backgrounds:** circular uses `AccessoryWidgetBackground()`. Rectangular and inline have none (as today).
- **Type:** SF Pro Rounded Bold, `.monospacedDigit()`. Hero units at 0.5 × (widgets §10). Inline uses the system font.
- **Feed glyph:** always `glyph-nurse`, as StandBy (widgets §5). Bottle versus nursing is a kind (L6, ADR 0002).
- **Running feed:** the vibrant Stop chip. A `.primary` disc with `glyph-nurse` cut out at 0.6 ×.
- **New glyph:** `glyph-estimate`, a dashed circle (r 8.6 in 24, 2 pt, dash [3.4, 2.6]), for inline.

## 4. Circular (`accessoryCircular`)

<img src="mockups/lock-screen/lock-screen-circular.png" width="300">

Glyph, hero, caption, centred as one stack:

| Widget | Glyph | Hero | Caption |
|---|---|---|---|
| Last feed | `glyph-nurse` 19 | "2h 05m" at 17 (units 8.5) | "ago" |
| Last diaper | `glyph-diaper` 21 | "45m" at 19 | "ago" |
| Running (Last feed, Next feed estimate) | Stop chip 22 | "12m" at 19 | "feed" |
| Next feed estimate | none: dashed rim, inset 3, 1.6 pt, dash [3.4, 2.6], `.secondary` | "3:36" at 19 | "around" above, "PM" below |

- **Captions:** 9.5 pt Semibold rounded, `.secondary`.
- **Hero form:** widgets §10 ("2h 05m", "45m", "0m", "just now").
- **The rim is the estimate marker** (widgets §4) at widget size. It never fills, never changes, and never counts down (§1 principle 7).
- **No "Next feed estimate" label fits.** The gallery name and the VoiceOver label carry it.

## 5. Rectangular (`accessoryRectangular`, Care times)

<img src="mockups/lock-screen/lock-screen-rectangular.png" width="300">

1. **Head row,** at least 22 pt tall. Two equal leading-aligned halves; feed first, diaper at the midpoint.
   - Each half reserves 16 pt for the glyph, a 5 pt gap, and 4 pt trailing clearance. Centre the 14 pt feed glyph or 15 pt running disc in its slot.
   - Start at 19 pt for digits, without "ago". Shrink together to 78%, then floor to whole hours if needed. Keep both glyphs.
2. **Day line,** 160 × 36, anchored to the bottom.

**Lock Screen day line** (widgets §4, reduced):
- **Window:** as Care times: now − 12 h to now + 2 h; now at 6/7 of the width.
- **Night band:** 8 PM to 6 AM, radius 5, `.tertiary` at 25 %.
- **Axis:** past 1.6 pt round caps; future 1.1 pt dashed [2, 3]. Hour ticks 5 pt tall, every hour.
- **Marks (StandBy rule):** plain dots. Kind silhouettes would show kind and blur at this size.
  - Feeds above the axis: r 3.3, `.primary`.
  - Diapers below: r 2.9, `.secondary`.
  - 1 pt stems, lift 3.2.
- **Running:** a 4 pt bar from start to now; a `.primary` dot r 4.4 above the start.
- **Estimate marker:** hollow circle r 3.6, 1.1 pt dashed [2, 1.6], dashed stem. Only inside the window; hidden while nursing.
- **Now dot:** r 2.7. No labels.
- **Clusters:** as widgets §4, threshold 0.9 × 6.6 pt.

## 6. Inline (`accessoryInline`)

<img src="mockups/lock-screen/lock-screen-inline.png" width="300">

One template glyph, then §14 detail-form text:

| Widget | Idle | Running |
|---|---|---|
| Last feed | `glyph-nurse` "2h 5min ago" | `glyph-nurse` "12min feed" |
| Last diaper | `glyph-diaper` "45min ago" | unchanged |
| Next feed estimate | `glyph-estimate` "around 3:36 PM" | `glyph-nurse` "12min feed" |

Inline durations use compact units (owner chat, 2026-12-21). Circular hero glyphs stay unchanged.

## 7. States

| State | Last feed | Last diaper | Next feed estimate | Care times |
|---|---|---|---|---|
| Idle | Section 4, 6 | Section 4, 6 | "around 3:36 PM" | Section 5 |
| Nursing running | Stop chip, "12m feed" | Unchanged | As Last feed; the estimate returns after Stop (widgets §4) | Running head, bar |
| No estimate: off, or no feed yet | n/a | n/a | Rim at half opacity, "No estimate"; inline `glyph-estimate` "no estimate" | No marker |
| Estimate beyond now + 2 h | n/a | n/a | Still "around 5:10 PM" | No marker |
| Not logged | Glyph, "Not logged" | Same | No estimate | "Not logged" (12 pt) for that head |
| Over 12 h since the last feed | Hero "14h 20m" | n/a | As idle | Mark off the line; head still says it |
| Practice journal | "Practice" replaces "ago" | Same | Rim with "Practice"; practice carries no estimate | "Practice" capsule replaces the day line; axis and now dot only |
| Snapshot unreadable | Glyph, "Unavailable" | Same | Rim, "Unavailable" | "Unavailable" (existing); retry after 15 min |
| Before first unlock after restart | System placeholder: the App Group file stays unreadable | Same | Same | Same |

- **Practice:** practice snapshots carry times only, never marks or an estimate (widgets §13).
- **"No estimate" covers off and no feed yet.** The snapshot has `nextFeedAround` only (nil for both), not the reason. Don't guess "off".
- **Glyphs** sit in the same place in every state.

## 8. Privacy (L5)

- **Times show while the phone is locked**, including Always On.
  - Lock Screen families don't apply `.privacySensitive()` to times, marks or the running bar.
  - Anyone who sees the phone can read the time since the last feed and diaper, the next feed estimate, and the last 12 hours as dots.
- **Never on the Lock Screen:** feed kind, nursing side, bottle amount, milk type, diaper kind, totals, names, notes, pumps.
- **System switch:** Settings › Face ID & Passcode › Allow Access When Locked › Lock Screen Widgets. Off makes WidgetKit show placeholders until unlock.
- **Home Screen and StandBy keep `.privacySensitive()`** (widgets §11). Branch on `widgetFamily`: `accessory*` families skip it.
- **Owner records:** [`THREAT-MODEL.md`](../THREAT-MODEL.md) owner decisions, and [ADR 0002](../decisions/0002-storage.md#widget-snapshot) ("Lock Screen and StandBy widgets show only times"). The ADR already allows this. No new snapshot fields.

## 9. Accessibility

- **VoiceOver:** one element per widget (`.accessibilityElement(children: .ignore)`).
  - Last feed: "Last feed, 2 hours 5 minutes ago." Running: "Feed in progress, 12 minutes."
  - Last diaper: "Last diaper, 45 minutes ago."
  - Next feed estimate: "Next feed estimate: around 3:36 PM." None: "No next feed estimate."
  - Care times: "Last feed, 2 hours 5 minutes ago. Last diaper, 45 minutes ago. Last 12 hours: 5 feeds and 5 diapers."
  - Never read the hero string. Spell durations.
- **Colour never carries meaning:** the glyph and lane say feed or diaper; dashes say estimate.
- **Dynamic Type:** cap at `.xxLarge`, as widgets §11. `ViewThatFits` drop order:
  - Circular: the caption, then the glyph.
  - Rectangular: hour ticks can drop. Head glyphs stay. Status text shrinks on one line.
- **Contrast:** the system sets vibrant contrast. Check `.secondary` dots and dashes on a light and a dark wallpaper on device.

## 10. Data

- **No new `WidgetSnapshot` fields.** Uses `runningFeedStart`, `lastFeedStart`, `lastDiaper`, `nextFeedAround` and `marks`.
- `Mark.kind` picks the lane only. The side and `lastDiaperKind` stay unused on the Lock Screen.
- The remote `widget-summary` stays times-only.

## 11. Tests and QA

- **Unit:**
  - The hero fits the circular size at "26h 05m".
  - Next feed estimate states: around, none, nursing, practice.
  - Lock Screen families skip privacy redaction; Home and StandBy keep it.
  - Care times covers the shared lane split and estimate visibility in Core tests.
- **Previews:** each kind × family. States: idle, running, not logged, practice, no estimate.
- **Device** (Lock Screen capture is still blocked, #358):
  - Dark and light wallpapers; Always On; locked before Face ID.
  - The Allow Access When Locked switch off.
  - Each kind updates within seconds of a save.
- **QATour:** `widget-lock-care-times` covers idle, running, not logged and a feed older than 12 hours. The practice probe checks the capsule and times.
  `widget-lock-next-feed` checks both families in light and dark: around (including 170 min ahead),
  no estimate, running, practice and unavailable.
- **Care times evidence:** see the synthetic face captures and device checks in [`ARCHITECTURE.md`](../ARCHITECTURE.md). No "Updated" line; times visible while locked.

## 12. Frames

All in `mockups/lock-screen/`.

| File | Shows |
|---|---|
| `lock-screen-idle.png` | Locked, idle: inline Next feed estimate; circular Last feed and Last diaper; Care times rectangular |
| `lock-screen-running.png` | Locked, nursing running: inline and circular Last feed show "12 min feed"; Care times with the running bar |
| `lock-screen-circular.png` | Circular: each kind; running; not logged; no estimate; practice |
| `lock-screen-rectangular.png` | Care times: idle, running, practice, no diaper logged |
| `lock-screen-inline.png` | Inline: each kind; running; no estimate |

Not drawn: Always On (dimmed by the system), light wallpapers, the widget gallery.
