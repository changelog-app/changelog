# Home Screen widget backgrounds

**Approved design: Clay, round 1, variant 2.** [Owner approval on #686, 2026-12-25](https://github.com/changelog-app/changelog/issues/686#issuecomment-8076544015).
Keep [Bands](flat-addendum.md#decisions) and [#626](https://github.com/changelog-app/changelog/issues/626) layouts, actions and privacy.

| State | Light | Dark |
| --- | --- | --- |
| Idle | <img src="mockups/widget-background/clay-idle-light.png" width="320" alt="Idle Clay widgets in light mode"> | <img src="mockups/widget-background/clay-idle-dark.png" width="320" alt="Idle Clay widgets in dark mode"> |
| Nursing | <img src="mockups/widget-background/clay-running-light.png" width="320" alt="Clay widgets with nursing running in light mode"> | <img src="mockups/widget-background/clay-running-dark.png" width="320" alt="Clay widgets with nursing running in dark mode"> |

Left: indigo. Right: sunrise. Each column stacks separate Home Screen crops:
Care times large, medium, small; Quick log small, medium.

## A. One face across families

Use one warm face for Care times and Quick log. Give ordinary keys a tonal fill and a 1 pt edge.
Keep gaps between keys. Reserve the accent fill for Stop, with its word and symbol.
Draw the day line directly on the face. No tray, lane tint, shadow or app gradient.
See [Pebble §§3–5](pebble-spec.md#3-color) and [§11](pebble-spec.md#home-screen-widget).

| Shipped | Light | Dark |
| --- | --- | --- |
| Face | `#FFF3E1` | `#32251F` |
| Quick log key | `#F2DAB0` | `#5F402E` |
| Key edge | `#996027` | `#DEA573` |
| Care times chip | `#EDC992` | `#724C1F` |
| Day line | `#926239` | `#CEA076` |
| Secondary text | `#58432E` | `#E5D7C6` |
| Timer accent | `#78320C` | `#FFC676` |

This table first listed colors before iOS's shading (dark face `#23140D`). The approved boards show them after it, and the
content fill (§B) covers it. So dark ships the boards' own colors, sampled at the middle of the face
([factory decision](https://github.com/changelog-app/changelog/issues/686#issuecomment-8108183911)). Light barely changes under shading and keeps its values.
Two dark colors moved 1–2 % to reach 7:1: the chip (Practice label) and the Stop label.

The boards also set primary text, glyphs, estimate dashes and the Stop label. `pebble-tokens.json > widget.clay` holds
their exact values. In light mode Quick log uses the Care times Stop label: its own on the boards, `#F2DAB0`, reaches 6.8:1
on Stop, below the 7:1 for elapsed time.

## B. System shading

**Content fill covers the shading.** Proven after the design round, before the build
([probe on #686](https://github.com/changelog-app/changelog/issues/686#issuecomment-8087923167), iOS 27.3 simulator, large Care times).
Container `#272018` alone renders `#413B34` above and `#322B23` below. With the same color drawn as content: `#272018` at both ends.
iOS's bright edge line stays on top; its glow fades within about 6 pt.

Boards place synthetic Clay faces on [main captures](https://github.com/changelog-app/changelog/actions/runs/51699800263).
The shared [HTML template](mockups/widget-background/clay-idle-light.html) approximates the rim and shading.
Dark overlay: white at 24/255 above, 14/255 below. Never ship that overlay.

Keep the container removable. `widgetFace` draws the matching fill, only while Clay is on. No gradient.

## C. System appearances and privacy

Apply Clay only in full color with the background present. `PebblePalette.widget` decides it in one place; everything
else keeps the app's palette.
When iOS removes the container, remove any matching content fill too.
Tinted and Clear keep system rendering, accent groups and legible symbol shapes. No opaque backing.
Increase Contrast uses secondary ink for estimate dashes and stronger key and chip edges.
Keep [StandBy rules](../decisions/0002-storage.md#widget-snapshot): times only, no side, existing Quick log actions.
Leave Lock Screen unchanged.

With [details hidden](widgets-addendum.md), keep the empty axis. Hide marks, bars, times, totals, estimate and timer cues.
Use neutral chips and action names. No Stop treatment, elapsed value or spoken state leak.

## D. Capture gate

The fill makes the rendered face equal the token, so unit tests on token pairs hold for a real Home Screen
([factory decision](https://github.com/changelog-app/changelog/issues/686#issuecomment-8104344076)).
Every widget round draws the Home faces in the app: `widget-face-{small,medium,large}-{idle,running}-{light,dark}`.
No round places an installed widget. The [probe](https://github.com/changelog-app/changelog/issues/686#issuecomment-8087923167) covers the fill;
pictures of installed widgets belong in the PR.
Require 7:1 primary text and timers, 4.5:1 secondary text, 3:1 key boundaries, chip glyphs, axis and marks.
Check Stop against its own fill. Repeat with Increase Contrast. Tinted, Clear and StandBy get the app's palette.

## Rejected

- Round 1, variant 1, Ink: outline-only keys lose the filled targets that distinguish Quick log actions.
- Round 1, variant 3, Plum: reverse-contrast keys compete with Stop.
