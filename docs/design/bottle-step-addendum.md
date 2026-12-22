# Pebble addendum: Quick log shortcuts

**Approved design: pending.** Round 2 draft after [owner feedback on #572](https://github.com/changelog-app/changelog/issues/572#issuecomment-7968520231).
Replaces the [round 1](mockups/bottle-step/r1/round.json) proposal. Synthetic examples.

<img src="mockups/bottle-step/r2/shortcuts-light.png" width="180" alt="Editable Bottle, Pump and Time values"> <img src="mockups/bottle-step/r2/bottle-light.png" width="180" alt="Bottle ring with 2.5, 4 and 5 fl oz"> <img src="mockups/bottle-step/r2/shortcuts-dark.png" width="180" alt="Dark shortcut editor"> <img src="mockups/bottle-step/r2/bottle-dark.png" width="180" alt="Dark Bottle ring with a 12-minute shortcut">

## A. Which shortcuts can I change?

**Recommend one editor for all numeric rings.** Proposed [Settings](settings-addendum.md) §§3, 6, 8, 11.
In Customize, replace “Time shortcuts” with “Quick log shortcuts” below Log buttons.
Tap to open the sheet. Keep the existing Time ring switch as a separate row directly below the shortcut row.
Turning it off leaves the saved values intact. Stop still uses the time shortcuts.

| Group | First use | Example after editing |
|---|---|---|
| Bottle | 60, 90, 120 mL or 2, 3, 4 fl oz | 2.5, 4, 5 fl oz |
| Pump | 60, 90, 120 mL or 2, 3, 4 fl oz | 1.5, 3, 4 fl oz |
| Time | 5, 15, 30 minutes ago | 5, 12, 30 minutes ago |

Keep existing time choices on upgrade. Bottle and Pump follow Units › Bottle volume.
Remember independent sets for each unit on this device. Switching back restores the previous values.
Leave categorical choices, tap sheets, WHEN and widgets unchanged.

## B. How do I enter my own values?

**Recommend three number fields per group.** Tap to select the current value. Show the unit beside the group title.
Use the local decimal separator for fl oz. Keep the focused field visible above the keyboard.
Next moves through fields in reading order. Done dismisses the keyboard.

- Accept 1 to 500 whole mL or 0.1 to 16 fl oz with up to one decimal place.
  Accept any whole minute from 1 through 120. Require three distinct values within each group.
- Keep invalid text visible. Explain the first error below its group, e.g. “Enter three different amounts”
  or “Enter a value from 0.1 to 16 fl oz”. Never silently round or replace an entry.
- “Save shortcuts” applies all valid groups together and closes. If invalid, focus the first error and save nothing.
  “Restore defaults” fills the visible fields for review. Close discards unsaved edits, including a reset.
  Erase this iPhone resets all sets.

## C. What goes in the middle?

**Recommend keeping amounts where the user puts them.** Proposed [Quick log](quick-log-addendum.md) §§3.2, 7, 9, 11.
Read amounts left to right. With 2.5, 4 and 5 fl oz, the middle stays 4 even after logging 5.
The 5 pt last-used dot moves to 5. No exact match in the current unit or no history: no dot.
Sort only the time values shortest first on save. Use them on all time rings.

Freeze choices for the hold. Keep T2 Slim band, time preview, cancel hub and release rules.
Release saves the displayed amount and unit, chosen time and, for Bottle, last milk type if known.
Keep [Pebble](pebble-spec.md) §§3, 6, 12–14 colors, type, motion, feedback and readout style.

## D. How do I use it without dragging?

**Recommend matching named actions to saved choices.** Proposed Quick log §8 and Settings §9.
Follow [Pebble §15](pebble-spec.md#15-accessibility).

- VoiceOver reads group, position, value and unit, e.g. “Bottle middle, 4 fluid ounces”.
  Announce errors with their fields. Give Voice Control distinct field names.
- Keep the ring off for VoiceOver and Switch Control. Offer only enabled results, including now.
  Example: “Log 2.5 fluid ounces, formula, 12 minutes ago”. Omit unknown milk.
- At AX5, stack fields with visible position labels. Allow scrolling through Save with the keyboard open.
  Keep the existing AX fan placement and scale.
- Build checks: verify both units, decimal entry, duplicates, limits, cancel, reset and unit restoration.
  Compare visible and spoken choices after logging a different amount. Check the time switch and Stop separately.
