# Pebble addendum: temporary demo

**Approved design:** [Round 2, variant 3](https://github.com/changelog-app/changelog/issues/596#issuecomment-7971154775), 2026-12-22.
Extends [Pebble §§10–11](pebble-spec.md#10-screens) and [sharing](sharing-addendum.md).
This contract applies to the new demo, not yet shipped.
Owner, 2026-12-23 ([#525](https://github.com/changelog-app/changelog/issues/525)): the demo has no sharing. Section C and every shared-demo rule below no longer apply.

## A. How do I know which journal I’m using?

<img src="mockups/practice-mode/sample-light.png" width="201" alt="Today with the temporary sample log card in light mode"> <img src="mockups/practice-mode/sample-dark.png" width="201" alt="Today with the temporary sample log card in dark mode">

Pin a dashed card below the inline title: **Temporary sample log** above “Clears when you end the demo”.
Place **End demo** on the right. Leave log buttons and timer controls in place.
Keep the label and **End demo** outside scrolling content, including Settings, detail views and app sheets.
In a confirmation, name the mode in the prompt. On iPad mark each window, including split views.
Wrap before truncating. Stack the action at large sizes. Keep its 44 pt target.
Read mode before screen content. Never rely on color alone ([Pebble §§14–15](pebble-spec.md#15-accessibility)).

## B. What changes on entry?

Offer **Start demo** in Settings › Caregivers. Show scope, sample previews and erasure before the tap.
No sign-in to try it alone. Back changes nothing. If a real timer runs, ask the user to finish it first.
Never stop it for them.

Save the return location, settings and widget state. Open Today with a fresh synthetic journal.
Today shows sample feeds, diapers and estimates. Timeline shows the same events, edits and attribution.
Trends starts with sample entries and measurements. Use separate preferences, drafts, undo history, timers and queues.
Hide real account details, files, imports, exports and destructive real-data actions.
Never copy or upload real entries. Reject writes from a previous mode, including late sync and widget actions.

Restore the mode before drawing any window after relaunch or opening a deep link.
If sample data won’t load, keep the card and **End demo** visible. Offer **Retry**.
Never substitute the real journal.

## C. How does sharing work?

Sharing is opt-in inside the demo. Caregivers starts at “Only on this device”.
Robin chooses **Invite a partner**, signs in with Apple and shows a one-use code.
Sage starts the demo on the second device, chooses **Join a partner’s log**, scans and signs in.
Before replacing local samples, ask “Replace your sample entries with the shared log?”
Cancel or expired code keeps the local copy. Replace only after a successful join. Never merge seed sets.

Show “Shared with Sage · Synced” and pending, offline or failed states in Settings and Caregivers.
Keep membership controls separate from exit. Preserve owner Off semantics from [sharing S4](sharing-addendum.md).
Retire the Practice journal page, duplicate save controls, status prefixes and Add/Archive choice.
Use normal tabs and “Sync” inside the marked mode. Factory records each removal before implementation.

For a shared trial, check a sample edit both ways,
start nursing on one device and stop on the other. Relaunch offline. End on one device first.
Check the other still shows the demo, then end there. Compare both restored journals and widgets with pre-entry state.

## D. What appears outside the app?

Use **Demo** on every widget and Live Activity. Reconcile the label with ADR 0002 before implementation.
Follow [ADR 0002](../decisions/0002-storage.md#widget-snapshot) and [Pebble §11](pebble-spec.md#11-components).
Use the existing practice flag. Show the label alone for an in-memory demo or unavailable snapshot.
For enrolled devices show demo times only on Lock Screen and StandBy. Quick log opens the demo in the app.
Never fall back to real values. Replace the snapshot and request refresh on both transitions.

Show the label beside elapsed time on Lock Screen and expanded Island. Show kind only when confirmed.
Use the label instead of the glyph in compact view. If the mode cannot be identified or the label cannot fit,
suppress the demo activity rather than show an ambiguous timer. Verify minimal Island feasibility before build.
No new timer cache fields. Never show names, amounts or notes. Side follows the [timer addendum](live-activity-addendum.md#b-lock-screen).

## E. What gets erased?

**End demo** applies to this device only. Close, swipe or **Keep trying** cancels without changes.
Ask “End demo?” Explain: “This erases sample entries and your changes on this device. Your real journal and settings return. Other devices keep their copies.”
Omit the last sentence for solo demos. For either shared role, disconnect this device.
Do not delete the server log, stop sharing for everyone or erase another device’s copy.

On confirmation, block new writes, end local demo activities and discard pending uploads.
Erase the local demo journal, drafts, settings, credentials for this session, snapshots and timer cache.
If cleanup fails, keep the demo card visible and offer **Retry**. Resume interrupted cleanup on launch.
Only after verified erasure, restore the real journal, preferences, widgets and prior Caregivers location.
The next demo starts fresh.

## Rejected

- Round 1: [Owner requested new names and variations](https://github.com/changelog-app/changelog/issues/596#issuecomment-7970847582) on the bottom bar and card.
- Round 2, variant 1: The high-contrast bar competes with log buttons.
- Round 2, variant 2: “Temp” could mean temperature and gives no clear end point.
- Round 2, variant 4: “Clears here when you end it” leaves the action less explicit than “end the demo”.
