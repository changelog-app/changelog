# Pebble addendum: Lock Screen widgets

Extends [`pebble-spec.md`](pebble-spec.md) and [`widgets-addendum.md`](widgets-addendum.md). Section numbers (§) refer to `pebble-spec.md`; "widgets §" to the widgets addendum.
- **Replaces:** §11 "Lock Screen widget (accessoryRectangular)". §11 "Lock Screen widgets" now points here.
- **Scope:** Care times and Next feed estimate, rectangular only.
- **Unchanged:** Home Screen widgets, StandBy, Quick log, the Timer Live Activity.

**Approved design:** [Owner approval on #663](https://github.com/changelog-app/changelog/issues/663#issuecomment-8019946565), 2026-12-24. Round 1, variant 1: aligned rows.
Replaces the Next feed layout and L7 wording from [#569, round 4](https://github.com/changelog-app/changelog/issues/569#issuecomment-7969272107).
Care times stays unchanged. See [Pebble §11](pebble-spec.md#lock-screen-widgets) and [Flat F](flat-addendum.md).

[Owner choice on #569, 2026-12-22](https://github.com/changelog-app/changelog/issues/569#issuecomment-7950584991)
supersedes L1, L2 and L4 of the [2026-12-20 choices](https://github.com/changelog-app/changelog/issues/79#issuecomment-7884069023)
and the circular/inline exception in [Flat F](flat-addendum.md).

- **A. Gallery.** Show two static tiles (§2). Care times already covers both last times.
- **B. [Reading order](https://github.com/changelog-app/changelog/issues/569#issuecomment-7968472069).** Keep last feed first, estimate second. Align both values at the leading edge of the text column (§4).
- **C. Missing data.** Report only known times (§7). The snapshot cannot distinguish disabled estimates from insufficient history.

## 1. Decisions

| # | Decision | Source |
|---|---|---|
| L1 | Retire Last feed and Last diaper. Keep Care times and Next feed estimate | owner, #569 2026-12-22 |
| L2 | Replace all circular faces with the rectangular pair | owner, #569 2026-12-22 |
| L3 | `accessoryRectangular` (Care times): feed and diaper heads over a small day line (widgets §5 medium, shrunk) | owner, #79 2026-12-20 |
| L4 | Remove all inline faces, including both accessory view branches | owner, #569 2026-12-22 |
| L5 | Times show while locked. Times only: no kind, side, amount or names. Lock Screen families drop `.privacySensitive()` | owner, #79 2026-12-20 |
| L6 | Diaper kind stays off the Lock Screen (ADR 0002) | owner, #79 2026-12-20 |
| L7 | Feed glyph with elapsed time, dashed glyph with clock time. No visible “Last feed”, “Est. feed” or “Feeding”. Keep spoken labels. | owner, #663 2026-12-24 |
| L8 | Glyphs and the day line lead; text supports. No "Updated" line. Whole minutes, never seconds | owner preferences, relayed 2026-12-20 |

## 2. Widget kinds

| Kind | Display name | Gallery description | Lock Screen families |
|---|---|---|---|
| `CareWidgetFile.kind` (existing) | Care times | "See the last 12 hours of feeds and diapers." (existing) | `accessoryRectangular` (Home sizes unchanged) |
| `NextFeedWidget.kind` | Next feed estimate | "See the next feed estimate and how long ago the last feed started." | `accessoryRectangular` only |

- **Gallery:** two Lock Screen tiles. Existing Care times placements keep working.
- **Configuration:** `StaticConfiguration` for both. No App Intent parameters.
- **Tap:** opens Today (`widgetURL(CareWidgetFile.todayURL)`).
- **Shared:** one `CareWidgetProvider`, one snapshot, one entry per minute.
- **Every kind** uses `.pushHandler(CarePushHandler.self)`. The handler stages the token when any care kind is placed.
  `SnapshotPublisher` reloads every care kind (`App/CareLog.swift`).

## 3. Rendering

- **Size:** Use the measured content sizes in `widget.sizes` ([Pebble tokens](pebble-tokens.json)).
  The approved 140, 147 and 172 pt comparison widths are design probes, not measurements.
  If the 17 pt Next feed rows still don't fit, use compressed system text, 9 pt suffixes, tighter gaps, and 20 pt rows ([decision on #671](https://github.com/changelog-app/changelog/issues/671#issuecomment-8109059322)).
- **Vibrant:** the Lock Screen renders `.vibrant`, so palette colours don't apply. Match widgets § hierarchy and glyphs, not colours.
  - `.primary`: row glyphs, times, feed marks, the running bar, the now dot.
  - `.secondary`: "ago", AM/PM, diaper marks, the day line estimate marker.
  - `.tertiary`: axis and ticks.
  - Mockups approximate these with dark or white ink over wallpaper.
- **Backgrounds:** none. Gallery wells belong to the system.
- **Type:** SF Pro Rounded Bold, `.monospacedDigit()`. Hero units at 0.5 × (widgets §10).
- **Feed glyph:** always `glyph-nurse`, as StandBy (widgets §5). Bottle versus nursing is a kind (L6, ADR 0002).
- **Running feed:** the vibrant Stop chip. A `.primary` disc with `glyph-nurse` cut out at 0.6 ×.
- **Estimate glyph:** `glyph-estimate`, a dashed circle (r 8.6 in 24, 2 pt, dash [3.4, 2.6]).

## 4. Next feed estimate

**Aligned rows.** At 72 pt high, centre two 32 pt rows with 4 pt between. On a shorter face the rows get lower, down to what the digits need.
Reserve 20 pt for each glyph and 8 pt clear before text. At 147 pt that leaves 119 pt for the whole value.
No midpoint split. Centre a lone status vertically.

1. `glyph-nurse`, “2h 05m ago”. Running: solid Stop disc with glyph cutout, “12m” without “ago”.
2. Dashed `glyph-estimate`, “5:10 PM”. [Omit “around”](https://github.com/changelog-app/changelog/issues/569#issuecomment-7969048346) on screen and in VoiceOver.

Default: 21 pt bold tabular digits, 16 pt statuses. Leave 5 pt before 13 pt secondary suffixes
(“ago” and AM/PM) on the digit baseline. Keep each value intact.

Keep the dashed `glyph-estimate` always. Clock before the estimate, even beyond the day line; from its minute “around now” ([around-now addendum](around-now-addendum.md)).
Never count down, change colour, notify or say “due”, “late” or “overdue” (§1 principle 7, #453).

## 5. Rectangular (`accessoryRectangular`, Care times)

[Care times top row](care-times-addendum.md) governs value alignment and fit. [Bands](flat-addendum.md) places the times below the day line.

1. **Day line,** full width × 36, on the system backdrop. Where the phone leaves less height, down to 22 (`widget.sizes`).
2. **Times,** at least 22 pt tall. Two equal leading-aligned halves; feed first, diaper at the midpoint.
   - Each half reserves 16 pt for the glyph, a 3 pt gap, and 3 pt trailing clearance. Centre the 14 pt feed glyph or 15 pt running disc in its slot.
   - Start at 19 pt for digits, without "ago". Too wide: the largest size that fits. From ten hours stop at 78%, then whole hours. Under ten hours always keep the minutes, 15 pt or more from 140 pt up without Bold Text. Keep both glyphs. Gaps and sizes: [#570 factory decision](https://github.com/changelog-app/changelog/issues/570#issuecomment-8045995082).

**Lock Screen day line** (widgets §4, reduced):
- **Window:** as Care times: now − 12 h to now + 2 h; now at 6/7 of the width.
- **Backdrop:** draw on the system background. No shaded hours.
- **Axis:** past 1.6 pt round caps; future 1.1 pt dashed [2, 3]. Hour ticks 5 pt tall, every hour.
- **Marks (StandBy rule):** plain dots. Kind silhouettes would show kind and blur at this size.
  - Feeds above the axis: r 3.3, `.primary`.
  - Diapers below: r 2.9, `.secondary`.
  - 1 pt stems, lift 3.2.
- **Running:** a 4 pt bar from start to now; a `.primary` dot r 4.4 above the start.
- **Estimate marker:** hollow circle r 3.6, 1.1 pt dashed [2, 1.6], dashed stem. Only inside the window; hidden while nursing. From its minute: ring 10 pt across around the now dot instead ([around-now addendum](around-now-addendum.md)).
- **Now dot:** r 2.7. No labels.
- **Clusters:** as widgets §4, threshold 0.9 × 6.6 pt.

## 6. Upgrade

Remove `.accessoryCircular` and `.accessoryInline`, including inline paths in `CareAccessoryFace` and `NextFeedAccessoryFace`.
Retire their gallery entries and old circular, inline and mixed-placement mockups from the build reference.

TestFlight copy: “Circular and inline Changelog widgets will disappear from your Lock Screen when you update.
Add Care times for the last feed and diaper, or Next feed estimate for the next feed time.”

## 7. States

| State | Next feed estimate | Care times |
|---|---|---|
| Before first unlock after restart | System placeholder | Same |
| Snapshot unreadable | “Unavailable”; retry after 15 min | Unavailable |
| Practice | Practice time above “Practice” when present. Never show an estimate or real data | Practice capsule, no marks |
| Nursing running | Running chip, “12m” / “No estimate”. Resume estimate after Stop if available | Running head and bar |
| No feed logged | “Not logged” / “No estimate” | Not logged for that head |
| Last feed known, `nextFeedAround` absent | “2h 05m ago” / “No estimate” | No marker |
| Ahead or past | “2h 05m ago” / “5:10 PM” | Marker only inside window |
| Last feed over 12 h ago | Keep estimate if present and full elapsed time, e.g. “14h 20m ago” | Head stays; mark off line |

## 8. Privacy (L5)

- **Times show while the phone is locked**, including Always On.
  - Lock Screen families don't apply `.privacySensitive()` to times, marks or the running bar.
  - Anyone who sees the phone can read the time since the last feed and diaper, the next feed estimate, and the last 12 hours as dots.
- **Never on the Lock Screen:** feed kind, nursing side, bottle amount, milk type, diaper kind, totals, names, notes, pumps. Widgets only: the [pump reminder](pump-reminder-addendum.md#c-what-does-it-say), once switched on, is a notification and names the last pump's start.
- **System switch:** Settings › Face ID & Passcode › Allow Access When Locked › Lock Screen Widgets. Off makes WidgetKit show placeholders until unlock.
- **Home Screen and StandBy keep `.privacySensitive()`** (widgets §11). Branch on `widgetFamily`: `accessory*` families skip it.
- **Owner records:** [`THREAT-MODEL.md`](../THREAT-MODEL.md) owner decisions, and [ADR 0002](../decisions/0002-storage.md#widget-snapshot) ("Lock Screen and StandBy widgets show only times"). The ADR already allows this. No new snapshot fields.

## 9. Accessibility

- **VoiceOver:** one element per widget (`.accessibilityElement(children: .ignore)`).
  - “Next feed estimate. Last feed 2 hours 5 minutes ago. Estimated feed at 5:10 PM.”
  - Keep the name in every state. Running: “Feed in progress, 12 minutes. No estimate.”
    Speak “No estimate”, “Practice” or “Unavailable” in place of the estimate when shown.
    Read known history or “No feed logged” only when shown. Hide decorative glyphs.
  - Care times: "Last feed, 2 hours 5 minutes ago. Last diaper, 45 minutes ago. Last 12 hours: 5 feeds and 5 diapers."
  - Never read the hero string. Spell durations.
- **Colour never carries meaning:** the glyph and lane say feed or diaper; dashes say estimate.
- **Dynamic Type:** cap at `.xxLarge`, as widgets §11. `ViewThatFits` drop order:
  - Aligned rows: xLarge uses 22 pt digits, 17 pt statuses and 14 pt suffixes.
    xxLarge uses 24 pt digits, 18 pt statuses and 15 pt suffixes. Measure both complete values
    at the active weight and locale before framing. Step both digit sizes down together by 1 pt until both fit
    every content size in `widget.sizes`, width and height. A short value grows with each text size on every measured phone.
    At 140 pt with Bold Text and `.xxLarge`, use 21 pt digits for “14h 20m ago” and “12:58 AM”.
    Step down to 17 pt for longer values if needed. Keep gaps, units and clock format. Never truncate.
  - Care times: follow [top-row fit](care-times-addendum.md). Hour ticks can drop. Head glyphs stay. Status text shrinks on one line; below 9 pt it takes two, above them the day line is 22 pt high.
- **Contrast:** the system sets vibrant contrast. Check `.secondary` dots and dashes on a light and a dark wallpaper on device.

## 10. Data

- **No new `WidgetSnapshot` fields.** Uses `runningFeedStart`, `lastFeedStart`, `lastDiaper`, `nextFeedAround`, `practice` and `marks`.
- `Mark.kind` picks the lane only. The side and `lastDiaperKind` stay unused on the Lock Screen.
- The remote `widget-summary` may return what Home Screen widgets show ([#731](https://github.com/changelog-app/changelog/issues/731)). Lock Screen widgets still show times only.

## 11. Tests and QA

- **Unit:**
  - Add a regression that fails on the shipping label collision. Measure actual glyph and text bounds,
    not their outer frames. Check clear gaps, full strings and containment across §7, “just now”,
    “14h 20m ago” with “12:58 AM”, and 24-hour time. Use the smallest, largest and derived phones in `widget.sizes`,
    plus the 140–172 pt comparison widths, at default, xLarge and xxLarge with Bold Text off and on.
  - Check “Last feed” and “Estimated feed at” in full even without visible labels.
  - Check §7 states, including the minute the clock passes the estimate.
  - Lock Screen families skip privacy redaction; Home and StandBy keep it.
  - Care times covers the shared lane split and estimate visibility in Core tests.
- **Previews:** each kind × family. States: idle, running, not logged, practice, no estimate.
- **Device** (Lock Screen capture is still blocked, #358):
  - Capture synthetic faces at 147 pt, light and dark, default and xxLarge. Compare alone and beside Care times.
  - Capture both gallery tiles and the placed pair on dark and light wallpapers. Check Always On and locked before Face ID.
  - Swipe with VoiceOver. Verify one stop per rectangle and fully spoken durations at `.xxLarge`.
  - The Allow Access When Locked switch off.
  - Each kind updates within seconds of a save.
- **QATour:** `widget-lock-care-times` covers idle, running, not logged and a feed older than 12 hours. The practice probe checks the capsule and times.
  `widget-lock-next-feed` checks faces at the phone's measured size, side by side, at default and `.xxLarge` in light and dark,
  then captures the approved comparison sheet.
  It checks spoken copy for idle, 170 min ahead, long elapsed time, no estimate, running, not logged, Practice and Unavailable.
- **Care times evidence:** see the synthetic face captures and device checks in [`ARCHITECTURE.md`](../ARCHITECTURE.md). No "Updated" line; times visible while locked.

## 12. Frames

**#663 round 1, variant 1.** [Main CI](https://github.com/changelog-app/changelog/actions/runs/51289394163) supplies Care times.
Both sheets show the pair and eight standalone states at 147 pt, then 140 and 172 pt with Bold Text at `.xxLarge`.
Synthetic examples use independent clocks. Sheet headings sit outside the widgets.

| 402 × 874 pt | Light | Dark |
|---|---|---|
| Aligned rows | <img src="mockups/lock-screen/rows-light.png" width="300" alt="Light Next feed states with aligned times and glyphs"> | <img src="mockups/lock-screen/rows-dark.png" width="300" alt="Dark Next feed states with aligned times and glyphs"> |

## Rejected

- Stepped clock: the estimate shifts with the clock width, breaking alignment with the last feed.
- Twin columns: long durations have half the width and “No estimate” wraps.
- #569 labelled rows: labels collided with times at 147 pt on device.
