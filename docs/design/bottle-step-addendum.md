# Pebble addendum: Bottle amount shortcuts

**Ring design, 2026-12-22.** [Owner approval](https://github.com/changelog-app/changelog/issues/572#issuecomment-7968647949), [round 1, variant 1](https://github.com/changelog-app/changelog/issues/572#issuecomment-7968671752).
[Owner shortcut feedback](https://github.com/changelog-app/changelog/issues/572#issuecomment-7968520231): edit values directly instead of picking a step.
Synthetic examples. Bottle long press only. Keep tap, Bottle sheet and widgets unchanged.
Pump's ring centers its last amount the same way ([#807](https://github.com/changelog-app/changelog/issues/807)); custom shortcuts below are Bottle's only.

<img src="mockups/bottle-step/history-light.png" width="180" alt="120 mL between 90 and 150"> <img src="mockups/bottle-step/history-dark.png" width="180" alt="Dark Bottle ring">

## A. Which amount goes in the middle?

By default, center the last bottle amount, even between steps. Amends [Quick log](quick-log-addendum.md) §§3.2, 7, 9.
Read the latest bottle when the hold starts. Freeze amounts, unit and milk through release.
Keep the middle wedge on the usual drag path. A hold alone still cancels in the hub.

- Use the Bottle volume unit. Convert before applying the step. For a compact label, round to whole mL or tenths of a fl oz.
  Use the local decimal separator and drop trailing zeros. Never snap to a step multiple.
- No usable amount on that bottle, or no bottle: start at 90 mL or 3 fl oz. No last-used dot.
  Otherwise mark the middle only if it matches the last amount exactly. Keep the last milk type if known.
- Clamp the middle to one step through 500 mL or 16 fl oz. Subtract and add one step: 30 mL or 0.5 fl oz.
  Clamp each neighbor to the same bounds. If it equals the middle, disable that slot instead of repeating a number.
  Keep all three positions. Never offer zero.
- Release writes the displayed amount and unit with the existing milk and time rules. Never change history on a unit switch.

| Last amount | Step | Less / middle / more |
|---|---|---|
| 120 mL | 30 mL | 90 / 120 / 150 |
| None | 30 mL | 60 / 90 / 120 |
| 95 mL | 30 mL | 65 / 95 / 125 |
| 4 fl oz | 0.5 fl oz | 3.5 / 4 / 4.5 |
| None | 0.5 fl oz | 2.5 / 3 / 3.5 |
| 10 mL | 30 mL | Disabled / 30 / 60, no dot |
| 490 mL | 30 mL | 460 / 490 / 500 |
| 16 fl oz | 0.5 fl oz | 15.5 / 16 / disabled |

## B. What happens at a limit?

Keep the disabled wedge. Amends Quick log §§3.2, 11.
Use the existing dashed outline and strike through “Less” or “More”.
Hover shows “Minimum is 30 mL” or “Maximum is 500 mL”. Substitute the actual bound and unit.
No time preview, selection tick or save there. Release cancels. Tap Bottle for finer amounts.

Keep T2 Slim band (§§3.3–3.6): three 46° segments, 10 pt band, 5 pt dot.
Preview the time ring only for enabled amounts when Time ring is on.
Drag out to lock the amount and choose a time. Keep the configured shortcuts, default 5/15/30 minutes.
Keep [Pebble](pebble-spec.md) §§3, 12–14 colors, motion, feedback and readout style.

## C. Where do shortcuts live?

Under Time shortcuts in Customize, “Bottle amount shortcuts” opens three editable fields.
Save three distinct positive amounts in whole mL or tenths of a fl oz, up to 500 mL or 16 fl oz.
No Save button: leaving a field or the page stores three valid amounts. Otherwise the reason shows below the row
and the last valid three stay.
The ring sorts them smallest first. These take
precedence over the history-based ring. “Use last bottle” restores the adaptive choices.
Remember each unit's values separately on this device. Switching back restores them.
Erase this iPhone resets both. The row stays available when Time ring is off.
Time shortcuts also accept custom whole minutes from 1 through 120, typed in the row.

## D. How does it work without dragging?

Expose the same enabled choices on the Bottle button. Amends Quick log §8 and Settings §9.
Follow [Pebble §15](pebble-spec.md#15-accessibility).

- Keep the ring off for VoiceOver and Switch Control. Offer each enabled amount once per valid time, including now.
  Examples: “Log 120 milliliters, formula”, “Log 3.5 fluid ounces, formula, 15 minutes ago”.
  Omit unknown milk. Never offer disabled slots. Keep Voice Control “Show actions” and the tap path.
- One Settings row, identifier `settingsBottleShortcuts`, with the current values or “Based on last bottle”.
  Each field has a distinct label, states the unit and has its reason as hint.
- AX5: wrapping title and value. Keep the whole row tappable.
  Scale the fan by 1.42 and open down from a high button. Check readout clearance on the smallest phone.
- Build checks: cover the table, both bounds in each unit, unit changes and restoration.
  Compare spoken choices with visible values. Check cancel, time off, and saving a half ounce with a shortcut.
