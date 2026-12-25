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

| Before iOS shading | Light | Dark |
| --- | --- | --- |
| Face | `#FFF3E1` | `#23140D` |
| Quick log key | `#F2DAB0` | `#53311E` |
| Key edge | `#996027` | `#DC9D67` |
| Care times chip | `#EDC992` | `#694022` |
| Day line | `#926239` | `#CB996C` |
| Secondary text | `#58432E` | `#E3D4C1` |
| Timer accent | `#78320C` | `#FFC16B` |

## B. System shading

**Content-fill probe unproven.** No iOS Simulator on this Linux runner.
[#686](https://github.com/changelog-app/changelog/issues/686) reports `#272018` rendering near `#3F3932` above and `#342D25` below.
That measures the container, not a fill drawn inside content.

Boards place synthetic Clay faces on [main captures](https://github.com/changelog-app/changelog/actions/runs/51699800263).
The shared [HTML template](mockups/widget-background/clay-idle-light.html) approximates the rim and shading.
Dark overlay: white at 24/255 above, 14/255 below. Never ship that overlay.

Keep the container removable. Use a matching content fill only if the simulator proves it covers the shading.
Compare the same widget, wallpaper and state with container alone, then with identical opaque content fill.
Sample clear patches just inside both edges, excluding the rim. Require matching top and bottom medians for a flat result.
If shading persists, match the shaded Clay board. Never counter it with a gradient.

## C. System appearances and privacy

Apply Clay only in full color with the background present.
When iOS removes the container, remove any matching content fill too.
Tinted and Clear keep system rendering, accent groups and legible symbol shapes. No opaque backing.
Increase Contrast uses secondary ink for estimate dashes and stronger key and chip edges.
Keep [StandBy rules](../decisions/0002-storage.md#widget-snapshot): times only, no side, existing Quick log actions.
Leave Lock Screen unchanged.

With [details hidden](widgets-addendum.md), keep the empty axis. Hide marks, bars, times, totals, estimate and timer cues.
Use neutral chips and action names. No Stop treatment, elapsed value or spoken state leak.

## D. Capture gate

Test Home Screen pixels before shipping. Repeat the board matrix on the simulator.
Use [Pebble §15](pebble-spec.md#contrast) on rendered pixels, not token pairs.
Compare solid foreground cores against adjacent fill at each element’s height. Exclude antialiasing and the system rim.
Record the worst result per family, including top chips, middle marks and bottom keys or captions.
Require 7:1 primary text and timers, 4.5:1 secondary text, 3:1 key boundaries, chip glyphs, axis and marks.
Check Stop against its own fill. Repeat with Increase Contrast. Verify removal, Tinted, Clear, StandBy and redaction separately.

## Rejected

- Round 1, variant 1, Ink: outline-only keys lose the filled targets that distinguish Quick log actions.
- Round 1, variant 3, Plum: reverse-contrast keys compete with Stop.
