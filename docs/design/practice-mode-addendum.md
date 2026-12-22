# Pebble addendum: temporary demo

**Approved design: pending.** Round 2 follows the [owner’s naming and layout feedback](https://github.com/changelog-app/changelog/issues/596#issuecomment-7970847582).
Extends [Pebble §§10–11](pebble-spec.md#10-screens) and [sharing](sharing-addendum.md).
Current trial keeps Today local. These proposals apply only to the new mode.

## A. How do I know which journal I’m using?

Recommend **3, Temporary sample log**. It names the data and explains when it clears.
[Round 2](mockups/practice-mode/r2/round.json) compares [round 1](mockups/practice-mode/r1/round.json) options 2 and 3 on the same Today screen.

| Option | Placement and tradeoff | Light / dark |
|---|---|---|
| 1. Demo mode | High-contrast bar above log buttons. Explains erasure within thumb reach. | [Light](mockups/practice-mode/r2/demo-light.png) / [dark](mockups/practice-mode/r2/demo-dark.png) |
| 2. Temp mode | Single-line bar saves space. “Temp” could mean temperature. Use “Start session” and “End session”. | [Light](mockups/practice-mode/r2/temp-light.png) / [dark](mockups/practice-mode/r2/temp-dark.png) |
| 3. Temporary sample log | Dashed card below the title leaves timer controls clear. “Clears when you end the demo” distinguishes ending from closing the app. | [Light](mockups/practice-mode/r2/sample-light.png) / [dark](mockups/practice-mode/r2/sample-dark.png) |
| 4. Demo | Accented card puts local erasure first. Useful when two devices share the log. | [Light](mockups/practice-mode/r2/erase-light.png) / [dark](mockups/practice-mode/r2/erase-dark.png) |

Pin bars above bottom controls or the keyboard. Pin cards below the inline title.
Keep the label and **End demo** outside scrolling content, including Settings, detail views and app sheets.
In a confirmation, name the mode in the prompt. On iPad mark each window, including split views.
Wrap before truncating. Stack the action at large sizes. Keep its 44 pt target.
Read mode before screen content. Never rely on color alone ([Pebble §§14–15](pebble-spec.md#15-accessibility)).

## B. What changes on entry?

Recommend **Start demo** in Settings › Caregivers. Show scope, sample previews and erasure before the tap.
No sign-in to try it alone. Back changes nothing. If a real timer runs, ask the user to finish it first.
Never stop it for them.

Save the return location, settings and widget state. Open Today with a fresh synthetic journal.
Today shows sample feeds, diapers and estimates. Timeline shows the same events, edits and attribution.
Growth starts with sample measurements. Use separate preferences, drafts, undo history, timers and queues.
Hide real account details, files, imports, exports and destructive real-data actions.
Never copy or upload real entries. Reject writes from a previous mode, including late sync and widget actions.

Restore the mode before drawing any window after relaunch or opening a deep link.
If sample data won’t load, keep the selected indicator, **Retry** and **End demo**.
Never substitute the real journal.

## C. How does sharing work?

Recommend **opt-in inside the demo**. Caregivers starts at “Only on this device”.
Robin chooses **Invite a partner**, signs in with Apple and shows a one-use code.
Sage starts the demo on the second device, chooses **Join a partner’s log**, scans and signs in.
Before replacing local samples, ask “Replace your sample entries with the shared log?”
Cancel or expired code keeps the local copy. Replace only after a successful join. Never merge seed sets.

Show “Shared with Sage · Synced” and pending, offline or failed states in Settings and Caregivers.
Keep membership controls separate from exit. Preserve owner Off semantics from [sharing S4](sharing-addendum.md).
Recommend retiring the Practice journal page, duplicate save controls, status prefixes and Add/Archive choice.
Use normal tabs and “Sync” inside the marked mode. Factory records each removal before implementation.

For the next [§15 trial](../sync-design.md#15-practice-trial-gate), check a sample edit both ways,
start nursing on one device and stop on the other. Relaunch offline. End on one device first.
Check the other still shows the demo, then end there. Compare both restored journals and widgets with pre-entry state.
Keep the real-sync gate closed.

## D. What appears outside the app?

Recommend **Demo** on every widget and Live Activity (**Temp mode** for option 2).
Round 1 previews use the old label. Reconcile the label with ADR 0002 before implementation.
Follow [ADR 0002](../decisions/0002-storage.md#widget-snapshot) and [Pebble §11](pebble-spec.md#11-components).
Use the existing practice flag. Show the label alone for an in-memory demo or unavailable snapshot.
For enrolled devices show practice times only on Lock Screen and StandBy. Quick log opens practice in the app.
Never fall back to real values. Replace the snapshot and request refresh on both transitions.

Show the label beside elapsed time on Lock Screen and expanded Island. Show kind only when confirmed.
Use the label instead of the glyph in compact view. If the mode cannot be identified or the label cannot fit,
suppress the practice activity rather than show an ambiguous timer. Verify minimal Island feasibility before build.
No new timer cache fields. Never show names, side, amounts or notes.

## E. What gets erased?

Recommend **End demo** for this device only. Close, swipe or **Keep trying** cancels without changes.
Ask “End demo?” Explain: “This erases sample entries and your changes on this device. Your real journal and settings return. Other devices keep their copies.”
Omit the shared-log sentence for solo practice. For either shared role, disconnect this device.
Do not delete the server log, stop sharing for everyone or erase another device’s copy.

On confirmation, block new writes, end local practice activities and discard pending uploads.
Erase the local practice journal, drafts, settings, credentials for this session, snapshots and timer cache.
If cleanup fails, stay marked in practice and offer **Retry**. Resume interrupted cleanup on launch.
Only after verified erasure, restore the real journal, preferences, widgets and prior Caregivers location.
The next practice session starts fresh.
