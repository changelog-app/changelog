# Pebble addendum: Bottle amount step

**Approved design: pending.** Round 1 draft for [#572](https://github.com/changelog-app/changelog/issues/572).
Synthetic examples. Bottle long press only. Keep tap, sheet presets, Pump and widgets unchanged.

<img src="mockups/bottle-step/r1/history-light.png" width="180" alt="120 mL between 90 and 150"> <img src="mockups/bottle-step/r1/step-light.png" width="180" alt="Bottle amount step under Time shortcuts"> <img src="mockups/bottle-step/r1/history-dark.png" width="180" alt="Dark Bottle ring"> <img src="mockups/bottle-step/r1/step-dark.png" width="180" alt="Dark Customize tray">

## A. Which amount goes in the middle?

**Recommend the last bottle, even between steps.** Proposed [Quick log](quick-log-addendum.md) §§3.2, 7, 9.
Read the latest bottle when the hold starts. Freeze amounts, unit, milk and step through release.
Keep the middle wedge on the usual drag path. A hold alone still cancels in the hub.

- Use the Bottle volume unit. Convert before applying the step. For a compact label, round to whole mL or tenths of a fl oz.
  Use the local decimal separator and drop trailing zeros. Never snap to a step multiple.
- No usable amount on that bottle, or no bottle: start at 90 mL or 3 fl oz. No last-used dot.
  Otherwise mark the middle only if it matches the last amount exactly. Keep the last milk type if known.
- Clamp the middle to one selected step through 500 mL or 16 fl oz. Subtract and add one step.
  Clamp each neighbor to the same bounds. If it equals the middle, disable that slot instead of repeating a number.
  Keep all three positions. Never offer zero.
- Release writes the displayed amount and unit with the existing milk and time rules. Never change history on a unit switch.

| Last amount | Step | Less / middle / more |
|---|---|---|
| 120 mL | 30 mL | 90 / 120 / 150 |
| None | 30 mL | 60 / 90 / 120 |
| 95 mL | 15 mL | 80 / 95 / 110 |
| 4 fl oz | 0.5 fl oz | 3.5 / 4 / 4.5 |
| None | 1 fl oz | 2 / 3 / 4 |
| 10 mL | 30 mL | Disabled / 30 / 60, no dot |
| 490 mL | 30 mL | 460 / 490 / 500 |
| 16 fl oz | 1 fl oz | 15 / 16 / disabled |

## B. What happens at a limit?

**Recommend keeping the disabled wedge.** Proposed Quick log §§3.2, 11.
Use the existing dashed outline and strike through “Less” or “More”.
Hover shows “Minimum is 30 mL” or “Maximum is 500 mL”. Substitute the actual bound and unit.
No time preview, selection tick or save there. Release cancels. Tap Bottle for finer amounts.

Keep T2 Slim band (§§3.3–3.6): three 46° segments, 10 pt band, 5 pt dot.
Preview the time ring only for enabled amounts when Time ring is on.
Drag out to lock the amount and choose a time. Keep the configured shortcuts, default 5/15/30 minutes.
Keep [Pebble](pebble-spec.md) §§3, 12–14 colors, motion, feedback and readout style.

## C. Where does the step live?

**Recommend a value menu under Time shortcuts.** Proposed [Settings](settings-addendum.md) §§3, 6, 11 and Quick log §9.
Customize keeps Log buttons and Time shortcuts first. Insert “Bottle amount step” before any later rows.
Reuse the Bottle volume chip and §4 whole-row menu with trailing value and paired chevrons.
Check the current choice. Picking closes the menu and updates the row and next hold immediately.

| Units › Bottle volume | Menu | Recommended default |
|---|---|---|
| mL | 10 mL, 15 mL, 30 mL | 30 mL |
| fl oz | 0.5 fl oz, 1 fl oz | 0.5 fl oz |

Remember each unit's choice separately on this device. Switching back restores it.
Erase this iPhone resets both. Keep the row available when Time ring is off.

## D. How does it work without dragging?

**Recommend the same enabled choices on the Bottle button.** Proposed Quick log §8 and Settings §9.
Follow [Pebble §15](pebble-spec.md#15-accessibility).

- Keep the ring off for VoiceOver and Switch Control. Offer each enabled amount once per valid time, including now.
  Examples: “Log 120 milliliters, formula”, “Log 3.5 fluid ounces, formula, 15 minutes ago”.
  Omit unknown milk. Never offer disabled slots. Keep Voice Control “Show actions” and the tap path.
- One Settings menu, identifier `bottleAmountStep`, label “Bottle amount step”, value “30 milliliters” or “0.5 fluid ounces”.
  Read the selected option. Keep focus on the row after selection.
- AX5: chip above wrapping title, value below, leading aligned. Keep the whole row tappable.
  Scale the fan by 1.42 and open down from a high button. Check readout clearance on the smallest phone.
- Build checks: cover the table, both bounds in each unit, unit changes and restoration.
  Compare spoken choices with visible values. Check cancel, time off, and saving a half ounce with a shortcut.

## Round 1 detail views

| State | Light | Dark |
|---|---|---|
| First bottle | [90 mL](mockups/bottle-step/r1/first-light.png) | [90 mL](mockups/bottle-step/r1/first-dark.png) |
| Fractional neighbors | [4 fl oz](mockups/bottle-step/r1/ounces-light.png) | [4 fl oz](mockups/bottle-step/r1/ounces-dark.png) |
| Less disabled | [30 mL](mockups/bottle-step/r1/lower-light.png) | [30 mL](mockups/bottle-step/r1/lower-dark.png) |
| More disabled | [500 mL](mockups/bottle-step/r1/upper-light.png) | [500 mL](mockups/bottle-step/r1/upper-dark.png) |
| Time ring | [15 min ago](mockups/bottle-step/r1/time-light.png) | [15 min ago](mockups/bottle-step/r1/time-dark.png) |
| Bottle AX5 | [Ring](mockups/bottle-step/r1/ring-ax5-light.png) | [Ring](mockups/bottle-step/r1/ring-ax5-dark.png) |
| Customize | [0.5 fl oz](mockups/bottle-step/r1/step-oz-light.png) | [0.5 fl oz](mockups/bottle-step/r1/step-oz-dark.png) |
| Metric menu | [mL](mockups/bottle-step/r1/menu-light.png) | [mL](mockups/bottle-step/r1/menu-dark.png) |
| Imperial menu | [fl oz](mockups/bottle-step/r1/menu-oz-light.png) | [fl oz](mockups/bottle-step/r1/menu-oz-dark.png) |
| Customize AX5 | [Row](mockups/bottle-step/r1/step-ax5-light.png) | [Row](mockups/bottle-step/r1/step-ax5-dark.png) |
