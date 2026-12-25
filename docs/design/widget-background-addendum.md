# Home Screen widget backgrounds

**Approved design: pending owner pick.** Draft, [#686](https://github.com/changelog-app/changelog/issues/686), [round 1](mockups/widget-background/r1/round.json).
Keep [Bands](flat-addendum.md#decisions) and [#626](https://github.com/changelog-app/changelog/issues/626) layouts, actions and privacy.

## A. One face across families

**Recommend Ink.** Keep cream in light mode. In dark mode, start near black so the brighter top still separates from amber.
Outline ordinary keys. Only Stop gets a solid fill. Keep its word and symbol.
Draw the day line directly on the face. No tray, lane tint, shadow or app gradient.
See [Pebble §§3–5](pebble-spec.md#3-color) and [§11](pebble-spec.md#home-screen-widget).

Proposed full-color values before iOS shading, light / dark:

| Direction | Face | Quick log keys | Day line |
| --- | --- | --- | --- |
| 1. Ink | `#FFF8EC` / `#080A0E` | Face with 1.5 pt `#826747` / `#B8B4AC` outline | `#856F55` / `#AAA59D` |
| 2. Clay | `#FFF3E1` / `#23140D` | `#F2DAB0` / `#53311E` with 1 pt `#996027` / `#DC9D67` edge | `#926239` / `#CB996C` |
| 3. Plum | `#F8EFF9` / `#20172A` | Reverse polarity: dark `#392940` / pale `#F2DFCC` with contrasting labels | `#825E83` / `#C1A5C7` |

Clay keeps filled targets but gives each equal weight. Plum separates actions most strongly but competes with Stop.
Keep secondary ink `#58432E` / `#E3D4C1` and timer accent `#78320C` / `#FFC16B` on the face.

## B. System shading

**Content-fill probe unproven.** No iOS Simulator on this Linux runner.
[#686](https://github.com/changelog-app/changelog/issues/686) reports `#272018` rendering near `#3F3932` above and `#342D25` below.
That measures the container, not a fill drawn inside content.

Boards use real [main captures](https://github.com/changelog-app/changelog/actions/runs/51699800263), not simulator results for the proposals.
Left: indigo. Right: colorful sunrise. Each column stacks separate Home Screen crops:
Care times large, medium, small; Quick log small, medium.
Each direction shows idle and one nursing timer in both appearances.
Real synthetic widget faces replace the original widgets. The large chart loses its old tray.
The shared [HTML template](mockups/widget-background/r1/ink-idle-light.html) approximates the rim and shading on those replacements.
Dark overlay: white at 24/255 above, 14/255 below. Never ship that overlay.

**Recommend keeping the removable container** unless a simulator comparison proves the content fill works.
Compare the same widget, wallpaper and state with container alone, then with identical opaque content fill.
Sample clear patches just inside both edges, excluding the rim. Require matching top and bottom medians for a flat result.
If shading persists, match the picked shaded board. Never counter it with a gradient.

## C. System appearances and privacy

**Recommend limiting the change to full color with the background present.**
When iOS removes the container, remove any matching content fill too.
Tinted and Clear keep system rendering, accent groups and legible symbol shapes. No opaque backing.
Increase Contrast uses secondary ink for estimate dashes and stronger key and chip edges.
Keep [StandBy rules](../decisions/0002-storage.md#widget-snapshot): times only, no side, existing Quick log actions.
Leave Lock Screen unchanged.

With [details hidden](widgets-addendum.md), keep the empty axis. Hide marks, bars, times, totals, estimate and timer cues.
Use neutral chips and action names. No Stop treatment, elapsed value or spoken state leak.

## D. Capture gate

**Recommend a Home Screen pixel test before shipping.** Repeat the board matrix on the simulator.
Use [Pebble §15](pebble-spec.md#contrast) on rendered pixels, not token pairs.
Compare solid foreground cores against adjacent fill at each element’s height. Exclude antialiasing and the system rim.
Record the worst result per family, including top chips, middle marks and bottom keys or captions.
Require 7:1 primary text and timers, 4.5:1 secondary text, 3:1 key boundaries, chip glyphs, axis and marks.
Check Stop against its own fill. Repeat with Increase Contrast. Verify removal, Tinted, Clear, StandBy and redaction separately.
