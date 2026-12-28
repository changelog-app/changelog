# Pebble addendum: slide to correct an amount

**Approved design: pending.** [#803](https://github.com/changelog-app/changelog/issues/803), round 1 draft.
Use the Timeline in [Today](main-screen-addendum.md) after #798. Keep [Bands](flat-addendum.md).
[Main run 52263626398](https://github.com/changelog-app/changelog/actions/runs/52263626398) supplies the real chrome, buttons and history.
Each example uses a synthetic log.

## A. Where to read the amount

**Recommend 3.** The thumb can cover either end of a row. Keep the new value above it and the original below.
Compare the same two corrections: 120 to 130 mL of formula and 95 to 85 mL pumped.

| Preview | Bottle, right | Pump, left | Bottle, dark | Pump, dark |
|---|---|---|---|---|
| 1. Grow in place | <img src="mockups/timeline-amount/r1/grow-up-light.png" width="170" alt="Large 130 mL at right"> | <img src="mockups/timeline-amount/r1/grow-down-light.png" width="170" alt="85 mL beside the pump time"> | <img src="mockups/timeline-amount/r1/grow-up-dark.png" width="170" alt="Bottle increase"> | <img src="mockups/timeline-amount/r1/grow-down-dark.png" width="170" alt="Pump decrease"> |
| 2. Step scale | <img src="mockups/timeline-amount/r1/scale-up-light.png" width="170" alt="130 between 120 and 140"> | <img src="mockups/timeline-amount/r1/scale-down-light.png" width="170" alt="85 between 75 and 95"> | <img src="mockups/timeline-amount/r1/scale-up-dark.png" width="170" alt="Bottle scale"> | <img src="mockups/timeline-amount/r1/scale-down-dark.png" width="170" alt="Pump scale"> |
| 3. Raised readout | <img src="mockups/timeline-amount/r1/float-up-light.png" width="170" alt="130 mL above the original 120"> | <img src="mockups/timeline-amount/r1/float-down-light.png" width="170" alt="85 mL above the original 95"> | <img src="mockups/timeline-amount/r1/float-up-dark.png" width="170" alt="Bottle readout"> | <img src="mockups/timeline-amount/r1/float-down-dark.png" width="170" alt="Pump readout"> |

Use [Pebble §§3, 6–8, 11](pebble-spec.md) and [Quick log §§3.5–3.7](quick-log-addendum.md#35-motion-and-haptics).
Keep the row anchored. Use `surfaceRaised`, rounded heavy digits in `runBar` and a signed change in words or figures.
Never rely on color or draw a finger marker.

1. Keep the 58 pt row. Replace details with kind, time and change. Give the amount 40 pt at default size.
2. Center the 34 pt amount above the ring's 10 pt notched band. Show two steps each side.
   Update labels under a fixed selection. Leave impossible slots empty. Overlay the extra height without moving the list.
3. Mark the row with `runBar` and “Changing amount”. Dim the surrounding list with `radialScrim`.
   Center the raised capsule 14 pt above the row. Use 34 pt for the amount and 14 pt for the change.
   Flip below if the toolbar blocks it. Clear the tabs and Stop nursing. Keep the capsule still as the finger moves.

## B. Which gesture wins

**Recommend the ring's 0.35 s hold and 10 pt tolerance.** Before recognition, tap edits, vertical movement scrolls,
and [swipe left](timeline-swipe-addendum.md) can reveal or commit Delete. Never take over an active swipe.
Only a closed bottle or finished pump row with an amount qualifies. Ignore running timers and rows without amounts.

On recognition, cancel tap, scrolling and swipe for this touch. Freeze entry identity, original amount, Settings unit and finger origin.
Show “Slide left or right”. Give one medium impact. Use the ring opening spring (0.6 scale, response 0.28, damping 0.82).
Fade selection changes over 0.12 s and exit over 0.18 s. Reduce Motion: fade in and out over 0.12 s, switch values instantly.
Cancel at 44 pt vertically in either direction, even mid-step. Restore immediately and consume through lift.
Never reveal Delete, even after cancellation. System interruption also cancels.

## C. Steps and limits

**Recommend 24 pt per step.** Count complete horizontal steps from recognition, right positive and left negative.
At 23 pt nothing changes. At 24 pt give one `.selection` tick. At 48 pt give the second.
Returning inside 24 pt restores the exact starting amount. Distance, not time, controls the count.

Use [Pump §9](pump-addendum.md#9-amount-control-bottle-and-pump) for both rows, not Bottle ring presets.
Convert once to the selected unit. Never round to a step multiple. Keep the unit visible and use local number formatting.

| Start | One left | One right | Limit |
|---|---|---|---|
| 95 mL | 85 mL | 105 mL | Stop at 5 mL going left |
| 3.2 fl oz | 2.7 fl oz | 3.7 fl oz | Stop at 0.2 fl oz going left |
| 495 mL | 485 mL | 500 mL | Reverse to 495 mL |
| 15.8 fl oz | 15.3 fl oz | 16 fl oz | Reverse to 15.8 fl oz |

Show “Minimum” at the last positive step and “Maximum” at the sheet cap. Never clear the amount.
Tick only when the value changes. Ignore extra travel beyond a limit. If conversion already exceeds the cap,
keep the original on hold and allow only a decrease to a valid amount. Never save a conversion alone.

## D. Release and recovery

**Recommend one editor correction on lift** ([Pebble §§13–16](pebble-spec.md)). Unchanged or cancelled: no write, feedback or Undo.
Keep time, milk, duration, side and attribution. If the entry changed remotely, use the editor's conflict handling.
Only after local success give `.success`, refresh the row and show “Changes saved” with Undo above the tabs or nursing accessory.
Undo restores the exact old amount and unit. Refresh totals, widgets, estimate and shared log as for a sheet edit in both directions.
Pump never counts as a feed. On failure keep the original, give `.warning` and show the normal error with recovery actions.

## E. Access and fit

**Recommend row actions and a stacked fallback** ([Pebble §15](pebble-spec.md#15-accessibility)).
With VoiceOver or Switch Control, replace the hold with “Increase amount” and “Decrease amount”.
Keep Edit as default and Delete separate. Each action commits one valid step with Undo. Omit blocked directions.
Keep focus on the entry. Announce the result once with expanded units and any limit. Make Undo reachable without a timed gesture.

At accessibility sizes, replace the row contents with kind, amount and hint or limit on separate lines.
Keep the amount away from the touch, wrap units as needed and never shrink or truncate. Keep 44 pt minimum targets.
Check AX5, Reduce Motion and both actions on device. Verify left after hold never deletes and Undo restores the starting value.

| State | Light | Dark |
|---|---|---|
| Bottle held | <img src="mockups/timeline-amount/r1/bottle-held-light.png" width="180" alt="120 mL before sliding"> | <img src="mockups/timeline-amount/r1/bottle-held-dark.png" width="180" alt="Bottle hold hint"> |
| Pump held | <img src="mockups/timeline-amount/r1/pump-held-light.png" width="180" alt="95 mL before sliding"> | <img src="mockups/timeline-amount/r1/pump-held-dark.png" width="180" alt="Pump hold hint"> |
| Bottle, AX5 | <img src="mockups/timeline-amount/r1/bottle-max-ax5-light.png" width="180" alt="500 mL maximum"> | <img src="mockups/timeline-amount/r1/bottle-max-ax5-dark.png" width="180" alt="Maximum in dark mode"> |
| Pump, AX5 | <img src="mockups/timeline-amount/r1/pump-min-ax5-light.png" width="180" alt="0.5 fl oz minimum from 1 fl oz"> | <img src="mockups/timeline-amount/r1/pump-min-ax5-dark.png" width="180" alt="Minimum in dark mode"> |
| Bottle saved | <img src="mockups/timeline-amount/r1/bottle-saved-light.png" width="180" alt="130 mL formula with Undo"> | <img src="mockups/timeline-amount/r1/bottle-saved-dark.png" width="180" alt="Bottle correction saved"> |
| Pump saved | <img src="mockups/timeline-amount/r1/pump-saved-light.png" width="180" alt="85 mL with Undo"> | <img src="mockups/timeline-amount/r1/pump-saved-dark.png" width="180" alt="Pump correction saved"> |
