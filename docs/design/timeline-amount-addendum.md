# Pebble addendum: slide to correct an amount

**Approved design: Grow the amount in the row.** [Factory judge, round 1, variant 1](https://github.com/changelog-app/changelog/pull/812#issuecomment-8148831687).
Use the Timeline in [Today](main-screen-addendum.md) after #798 for [#803](https://github.com/changelog-app/changelog/issues/803).
[Main run 52263626398](https://github.com/changelog-app/changelog/actions/runs/52263626398) supplies the real chrome, buttons and history.

## A. Inline preview

Keep the [flat row](flat-addendum.md) anchored. Use `surfaceRaised` across its width, 24 pt side insets and a 58 pt minimum height.
At default size, show kind and time at 16 pt with the signed change below at 14 pt in `textSecondary`.
Align the new amount and unit to the trailing edge in 40 pt heavy rounded type, tabular digits and `runBar`.
Keep surrounding entries visible. Never rely on color alone. See [Pebble §§3, 6–8, 11](pebble-spec.md).

| Correction | Light | Dark |
|---|---|---|
| Bottle, right | <img src="mockups/timeline-amount/grow-up-light.png" width="220" alt="Bottle at 3:20 AM, up 10 mL to 130 mL"> | <img src="mockups/timeline-amount/grow-up-dark.png" width="220" alt="Bottle increased to 130 mL in dark mode"> |
| Finished pump, left | <img src="mockups/timeline-amount/grow-down-light.png" width="220" alt="Pump at 2:50 AM, down 10 mL to 85 mL"> | <img src="mockups/timeline-amount/grow-down-dark.png" width="220" alt="Pump decreased to 85 mL in dark mode"> |

## B. Which gesture wins

Use the [ring's](quick-log-addendum.md#31-trigger-and-thresholds) 0.35 s hold and 10 pt tolerance.
Before recognition, tap edits, vertical movement scrolls, and [swipe left](timeline-swipe-addendum.md) can reveal or commit Delete.
Never take over an active swipe. Only a closed bottle or finished pump row with an amount qualifies.
Ignore running timers and rows without amounts.

On recognition, cancel tap, scrolling and swipe for this touch. Freeze entry identity, original amount, Settings unit and finger origin.
Show the original amount with “Slide left or right” in the change line. Give one medium impact.
Use the ring opening spring (0.6 scale, response 0.28, damping 0.82) on the amount.
Fade selection changes over 0.12 s and exit over 0.18 s. Reduce Motion: fade in and out over 0.12 s, switch values instantly.
Cancel at 44 pt vertically in either direction, even mid-step. Restore immediately and consume through lift.
Never reveal Delete, even after cancellation. System interruption also cancels.

## C. Steps and limits

Count complete 24 pt horizontal steps from recognition, right positive and left negative.
At 23 pt nothing changes. At 24 pt give one `.selection` tick. At 48 pt give the second.
Returning inside 24 pt restores the exact starting amount. Distance, not time, controls the count.

Use [Pump §9](pump-addendum.md#9-amount-control-bottle-and-pump) for both rows: 10 mL or 0.5 fl oz per step.
Convert once to the selected unit. Never round to a step multiple. Keep the unit visible and use local number formatting.

| Start | One left | One right | Limit |
|---|---|---|---|
| 95 mL | 85 mL | 105 mL | Stop at 5 mL going left |
| 3.2 fl oz | 2.7 fl oz | 3.7 fl oz | Stop at 0.2 fl oz going left |
| 495 mL | 485 mL | 500 mL | Reverse to 495 mL |
| 15.8 fl oz | 15.3 fl oz | 16 fl oz | Reverse to 15.8 fl oz |

Replace the signed change with “Minimum” at the last positive step or “Maximum” at the sheet cap. Never clear the amount.
Tick only when the value changes. Keep measuring from the original hold, even beyond a limit.
On reversal, leave the limit only after crossing back inside the threshold that reached it.
For example, from 495 mL, sliding right 72 pt shows 500 mL. Returning to 24 pt still shows 500 mL; 23 pt restores 495 mL.
If the original already exceeds the cap, keep it on hold and allow only a decrease. The first step left goes to the cap or one step below the original, whichever is less: 600 mL → 500 mL → 490 mL.
Never save a conversion alone.

## D. Release and recovery

Commit one editor correction on lift ([Pebble §§13–16](pebble-spec.md)). Unchanged or cancelled: no write, feedback or Undo.
Keep time, milk, duration, side and attribution. If the entry changed remotely, use the editor's conflict handling.
Only after local success give `.success`, refresh the row and show “Changes saved” with Undo above the tabs or nursing accessory.
Undo restores the exact old amount and unit. Refresh totals, widgets, estimate and shared log as for a sheet edit in both directions.
Banner and Undo stay 8 s; Undo ends early on any later save. The button says “Undo”; a removal keeps “Undo removal”.
Pump never counts as a feed. On failure keep the original, give `.warning` and show the normal error with recovery actions.

## E. Access and fit

With VoiceOver or Switch Control, replace the hold with “Increase amount” and “Decrease amount”.
Keep Edit as default and Delete separate. Each action commits one valid step with Undo. Omit blocked directions.
Keep focus on the entry. Announce the result once with expanded units and any limit. Make Undo reachable without a timed gesture.

At accessibility sizes, stack kind, time, amount and change, hint or limit inside the row.
Wrap units as needed and never shrink or truncate. Keep 44 pt minimum targets ([Pebble §15](pebble-spec.md#15-accessibility)).
Check AX5, Reduce Motion and both actions on device. Verify left after hold never deletes and Undo restores the starting value.

## Rejected

- Variant 2, sliding scale: neighboring values compete with the amount that release saves.
- Variant 3, raised readout: dimming the list and floating the amount above it break the flat row treatment.
