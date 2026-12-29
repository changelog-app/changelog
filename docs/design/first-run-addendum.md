# Pebble addendum: first run

**Approved design: pending owner choice.** Draft, round 1 for
[#885](https://github.com/changelog-app/changelog/issues/885#issuecomment-8203265282).
Apple only. Bring back a shared log on a new phone.

## A. What should the first minute feel like?

**Recommend 1.** The lighthouse leaves both sign-in choices easy to find.
No sample entry looks like a real one. The next two pages answer one question each.

| Start | Light | Dark |
|---|---|---|
| 1. One thought at a time. Welcome, how to log, when the last feed was. | [Light](mockups/first-run/r1/quiet-light.png) | [Dark](mockups/first-run/r1/quiet-dark.png) |
| 2. Start with Today. See a shared day before learning the controls. | [Light](mockups/first-run/r1/picture-light.png) | [Dark](mockups/first-run/r1/picture-dark.png) |
| 3. Try a bottle. Learn the gesture without making an entry. | [Light](mockups/first-run/r1/try-light.png) | [Dark](mockups/first-run/r1/try-dark.png) |
| All three. Setup, largest text, sign-in states, recovery and replay. | [Light](mockups/first-run/r1/setup-light.png) | [Dark](mockups/first-run/r1/setup-dark.png) |

Read across, then down. Fourth panel of each start: largest text. Shared board:

1. Begin, bring, metric with empty fields, US units with filled fields.
2. Back after joining, Settings, largest text for features and Begin.
3. Largest text for units, signing in, failure, shared log found.
4. Loading, offline, lost access, replay ending.

Use the chosen start’s art and captions throughout, including replay. Shared panels illustrate the controls.
Synthetic examples from [main](https://github.com/changelog-app/changelog/actions/runs/52388083307)
and [approved Today](around-now-addendum.md). Independent sample clocks.
Keep “around now” and “No feed logged since” per [#859](https://github.com/changelog-app/changelog/issues/859#issuecomment-8187121409).
Never extrapolate another feed. The widget shows an upcoming estimate.

## B. When does it run?

**Recommend a local checkpoint.** Show Welcome before Today only on a fresh phone without a log.
An existing log, even empty, skips introduction on update. Finishing counts even without a first entry.
Erasing everything on this iPhone clears the checkpoint. Signing out doesn't.

Resume the last unfinished page and unit choices. A completed join, import or restore takes precedence over an old page.
Never repeat a write or reopen the camera, file picker or Apple prompt on launch.
Resume interrupted recovery under [#883](https://github.com/changelog-app/changelog/issues/883#issuecomment-8203667609).
Keep sensitive fields out of progress state.

## C. Welcome and recovery

**Recommend two equal-width, 48 pt actions.** Use Apple’s native button above “Continue without account”.
Keep the reason beside them. Let the stack grow for a future provider. No empty slot.
Cancel returns to idle. Failure keeps both actions. After sign-in, Back to Welcome shows signed-in status and Continue.
Never repeat sign-in just to advance.

| Apple result | Next |
|---|---|
| No shared log, or continued without account | Features. No empty status. |
| Membership found | Insert #883’s inline offer before features. Multiple logs use its chooser. Skip declines without leaving the log. |
| Accepted | Show #883 loading. Success opens Today directly. No setup. Offline keeps the pending operation and offers Continue. |
| Access lost | Explain that entries on this iPhone stay. Continue to features. Joining needs a code. |

Use #883’s final offer, sync disclosure and recovery states unchanged. Board shows its planner proposal, not a second design.
Never promise recovery for a local-only log.

## D. Moving through the introduction

**Recommend one thumb-reachable action per page.** Full screen, real status bar, no tabs.
Use [flat bands](flat-addendum.md) and [Pebble §§6–11, 14](pebble-spec.md).
Back returns one page before commitment. Keep Skip next to Back, below the main action.
Target under a minute: five taps from Welcome to Today with defaults. No timed advance.

| Page | Main action | Skip |
|---|---|---|
| Feature 1 or 2 | Next feature, then Begin | Begin |
| Begin | Start on this phone, then setup | Same new-log path |
| Bring | Choose Huckleberry CSV | New-log path without import |
| Setup | Apply choices and open Today | Open Today with regional presets, discard unsaved edits |

Join opens the existing [scanner](sharing-addendum.md) in one tap.
Ask for camera access only there. Ask for Apple sign-in after scanning only if needed.
Bring opens the source page. Backup opens the existing restore picker directly.
Keep file previews, disclosures and confirmation steps. Cancel before commitment returns to Begin without changing the log.

After join, import or backup restore, show setup. Back now shows only the result and Continue back to setup.
Use “You joined the shared log”, “You imported your entries” or “You restored your backup”.
Never offer to start over or undo a completed operation. Open Today with its real log controls ready for the first feed.

For 3, show “Practice only. Nothing is saved.” before enabling Bottle.
Tap previews the [bottle sheet](quick-log-addendum.md); hold previews the pictured ring.
Release or finish shows “120 mL · Practice only” for the sample amount, then allows another try.
No journal, Practice mode switch, timer, permission, sync or widget change. Continue works without trying.

## E. What to ask

**Recommend units first.** Preset bottle volume and growth independently from iPhone region.
Show checks for mL or fl oz and kg, cm or lb, in. No other preferences or name.
Birth date and sex start unset. Either can stay unset. Allow clearing each.

Proposed sentence: “Changelog uses birth date and sex to show growth percentiles in Trends.”
Use [#884’s final wording](https://github.com/changelog-app/changelog/issues/884#issuecomment-8203638266) once approved.
No percentile or judgment here. Omit fields already supplied by a joined or restored log.
Never overwrite them on Skip. For shared logs, disclose server storage and visibility to everyone in the log.
Use #884’s explicit confirmation naming the values before sending. Declining leaves shared values unchanged.

## F. Replay and access

**Recommend Settings, About, Show introduction again.** Show Welcome with Continue instead of account actions,
then just the chosen features. Done or Skip returns to the row. No recovery lookup, setup, writes or checkpoint changes.

Follow [Pebble §§12, 15](pebble-spec.md). At 375 × 667 pt and AX5, scroll the body above the safe-area actions.
Stack values under labels, wrap freely, drop decorative art first. If actions crowd out content, scroll the whole page.
Keep every target at least 44 × 44 pt. Reduce Motion uses a fade instead of sliding.

VoiceOver focuses the heading, then content, then actions. Describe each picture once:
“Bottle, diaper, nursing and pump controls”, “Bottle shortcut at 120 milliliters”,
“Partner logged a bottle. Next feed estimated around now” or “Widget with last feed, diaper and next estimate”.
Hide decorative pixels. Read selected units in full. Announce recovery progress and result once each.
Offer “Try a tap” and “Try a hold” as buttons with the same outcomes for VoiceOver, Switch Control and large text.
Verify the short-phone path with VoiceOver and Reduce Motion, including Back after joining and focus after replay.
