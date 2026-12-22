# Pebble addendum: Lock Screen widgets

Extends [`pebble-spec.md`](pebble-spec.md) and [`widgets-addendum.md`](widgets-addendum.md). Section numbers (§) refer to `pebble-spec.md`; "widgets §" to the widgets addendum.
- **Replaces:** §11 "Lock Screen widget (accessoryRectangular)". §11 "Lock Screen widgets" now points here.
- **Scope:** Care times and Next feed estimate, rectangular only.
- **Unchanged:** Home Screen widgets, StandBy, Quick log, the Timer Live Activity.

**Approved design:** [2026-12-20 choices](https://github.com/changelog-app/changelog/issues/79#issuecomment-7884069023) except L1, L2 and L4.
[Owner choice on #569, 2026-12-22](https://github.com/changelog-app/changelog/issues/569#issuecomment-7950584991)
supersedes those three and the circular/inline exception in [Flat F](flat-addendum.md).
**Draft:** round 4 keeps the [row order](https://github.com/changelog-app/changelog/issues/569#issuecomment-7968472069).
[Owner feedback on #569](https://github.com/changelog-app/changelog/issues/569#issuecomment-7968733034) replaces L7 wording for this widget only.

**A. Gallery.** Recommend two static tiles (§2). Care times already covers both last times.
**B. Reading order.** Recommend last feed first, estimate second (§4). Start both values at the midpoint.
**C. Missing data.** Recommend reporting only known times (§7). The snapshot cannot distinguish disabled estimates from insufficient history.

## 1. Decisions

| # | Decision | Source |
|---|---|---|
| L1 | Retire Last feed and Last diaper. Keep Care times and Next feed estimate | owner, #569 2026-12-22 |
| L2 | Replace all circular faces with the rectangular pair | owner, #569 2026-12-22 |
| L3 | `accessoryRectangular` (Care times): feed and diaper heads over a small day line (widgets §5 medium, shrunk) | owner, #79 2026-12-20 |
| L4 | Remove all inline faces, including both accessory view branches | owner, #569 2026-12-22 |
| L5 | Times show while locked. Times only: no kind, side, amount or names. Lock Screen families drop `.privacySensitive()` | owner, #79 2026-12-20 |
| L6 | Diaper kind stays off the Lock Screen (ADR 0002) | owner, #79 2026-12-20 |
| L7 | “Est. feed 5:10 PM” with dashed glyph, never “due” | owner, #569 2026-12-22 |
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
| `NextFeedWidget.kind` | Next feed estimate | "See the next feed estimate and how long ago the last feed started." | `accessoryRectangular` only |

- **Gallery:** two Lock Screen tiles. Existing Care times placements keep working.
- **Configuration:** `StaticConfiguration` for both. No App Intent parameters.
- **Tap:** opens Today (`widgetURL(CareWidgetFile.todayURL)`).
- **Shared:** one `CareWidgetProvider`, one snapshot, one entry per minute.
- **Every kind** uses `.pushHandler(CarePushHandler.self)`. The handler stages the token when any care kind is placed.
  `SnapshotPublisher` reloads every care kind (`App/CareLog.swift`).

## 3. Rendering

- **Size:** 160 × 72 pt reference. Lay out inside the container; never hard-code. Check on iPhone 17 Pro.
- **Vibrant:** the Lock Screen renders `.vibrant`, so palette colours don't apply. Match widgets § hierarchy and glyphs, not colours.
  - `.primary`: glyphs, times, feed marks, the running bar, the now dot.
  - `.secondary`: "ago", AM/PM, diaper marks, the estimate marker.
  - `.tertiary`: axis, ticks, night band.
  - Mockups approximate these with dark or white ink over wallpaper.
- **Backgrounds:** none. Gallery wells belong to the system.
- **Type:** SF Pro Rounded Bold, `.monospacedDigit()`. Hero units at 0.5 × (widgets §10).
- **Feed glyph:** always `glyph-nurse`, as StandBy (widgets §5). Bottle versus nursing is a kind (L6, ADR 0002).
- **Running feed:** the vibrant Stop chip. A `.primary` disc with `glyph-nurse` cut out at 0.6 ×.
- **Estimate glyph:** `glyph-estimate`, a dashed circle (r 8.6 in 24, 2 pt, dash [3.4, 2.6]).

## 4. Next feed estimate

Centre two equal rows vertically. Split both at the [Care times](care-times-addendum.md) midpoint.
At 160 × 72 pt, each row gets 34 pt. Centre each glyph in a 16 pt slot, then leave 5 pt.
Start both labels at 21 pt and both values at 80 pt. Short times never shift either column.

1. `glyph-nurse`, “Last feed”, “2h 05m ago”.
2. Dashed `glyph-estimate`, “Est. feed”, “5:10 PM”. [Omit “around”](https://github.com/changelog-app/changelog/issues/569#issuecomment-7969048346) on screen and in VoiceOver.

Each row fits on one line. Use 13 pt semibold labels, 18 pt bold tabular digits
and 12 pt secondary semibold suffixes (“ago” and AM/PM) on the digit baseline.
Keep AM/PM with the clock. Centre glyphs and text vertically in each row.

Keep the dashed outline and “Est. feed” label before and after the estimate, even beyond the day line.
Never fill the ring, count down, change colour, notify or say “due”, “late” or “overdue” (§1 principle 7, #453).

## 5. Rectangular (`accessoryRectangular`, Care times)

[Care times top row](care-times-addendum.md) governs alignment and fit. No change here to either head or the “Last 12 hours” line.

<img src="mockups/lock-screen/lock-screen-rectangular.png" width="300">

1. **Head row,** 22 tall:
   - Leading: `glyph-nurse` 14, 5 gap, hero at 19 ("2h 05m"). Running: Stop chip 15, "12m".
   - Trailing: `glyph-diaper` 16, 5 gap, "45m".
   - No "ago": the line under it shows the past.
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
| Nursing running | Running chip, “Feeding 12m” / “No estimate”. Resume estimate after Stop if available | Running head and bar |
| No feed logged | “Not logged” / “No estimate” | Not logged for that head |
| Last feed known, `nextFeedAround` absent | “Last feed 2h 05m ago” / “No estimate” | No marker |
| Ahead or past | “Last feed 2h 05m ago” / “Est. feed 5:10 PM” | Marker only inside window |
| Last feed over 12 h ago | Keep estimate if present and full elapsed time, e.g. “14h 20m ago” | Head stays; mark off line |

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
  - “Next feed estimate. Last feed 2 hours 5 minutes ago. Estimated feed at 5:10 PM.”
  - Keep the name in every state. Replace the estimate with “No estimate”, “Practice”, “Unavailable” or “Feed in progress, 12 minutes”.
    Read known history or “No feed logged” only when shown. Hide decorative glyphs.
  - Care times: "Last feed 2 hours 5 minutes ago. Last diaper 45 minutes ago. Last 12 hours: 5 feeds and 5 diapers."
  - Never read the hero string. Spell durations.
- **Colour never carries meaning:** the glyph and lane say feed or diaper; dashes say estimate.
- **Dynamic Type:** cap at `.xxLarge`, as widgets §11. `ViewThatFits` drop order:
  - Next feed: fit both times at the same digit size without moving the midpoint. The wider value sets the size.
    At the cap, use 14 pt labels, 18 pt digits and 13 pt suffixes for “1h 48m ago” and “12:58 PM”.
    For “14h 20m ago” at default size, use 15 pt digits on both rows. Test 24-hour time. Never truncate.
  - Care times: follow [top-row fit](care-times-addendum.md).
- **Contrast:** the system sets vibrant contrast. Check `.secondary` dots and dashes on a light and a dark wallpaper on device.

## 10. Data

- **No new `WidgetSnapshot` fields.** Uses `runningFeedStart`, `lastFeedStart`, `lastDiaper`, `nextFeedAround`, `practice` and `marks`.
- `Mark.kind` picks the lane only. The side and `lastDiaperKind` stay unused on the Lock Screen.
- The remote `widget-summary` stays times-only.

## 11. Tests and QA

- **Unit:**
  - Check §7 states, including the minute the clock passes the estimate.
  - Lock Screen families skip privacy redaction; Home and StandBy keep it.
  - Care times covers the shared lane split and estimate visibility in Core tests.
- **Previews:** each kind × family. States: idle, running, not logged, practice, no estimate.
- **Device** (Lock Screen capture is still blocked, #358):
  - Capture both gallery tiles and the placed pair on dark and light wallpapers. Check Always On and locked before Face ID.
  - Swipe with VoiceOver. Verify one stop per rectangle and fully spoken durations at `.xxLarge`.
  - The Allow Access When Locked switch off.
  - Each kind updates within seconds of a save.
- **QATour:** `widget-lock-care-times` covers idle, running, not logged and a feed older than 12 hours. The practice probe checks the capsule and times.
  Update `widget-lock-next-feed` for the rectangle in light and dark: estimate (including 170 min ahead),
  no estimate, running, practice and unavailable.
- **Care times evidence:** see the synthetic face captures and device checks in [`ARCHITECTURE.md`](../ARCHITECTURE.md). No "Updated" line; times visible while locked.

## 12. Frames

Round 4, synthetic data. [Main CI](https://github.com/changelog-app/changelog/actions/runs/50948696522) supplies the day line below the approved Care times heads.
Wallpapers and gallery are compositions, not device captures. State examples use independent clocks.

| 402 × 874 pt | Light | Dark |
|---|---|---|
| Placed pair | [Light](mockups/lock-screen/r4/placed-light.png) | [Dark](mockups/lock-screen/r4/placed-dark.png) |
| Gallery and close-ups | [Light](mockups/lock-screen/r4/gallery-light.png) | [Dark](mockups/lock-screen/r4/gallery-dark.png) |
