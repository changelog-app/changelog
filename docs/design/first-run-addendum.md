# Pebble addendum: first run

**Approved design: pending owner choice.** Draft, round 2 for
[#885](https://github.com/changelog-app/changelog/issues/885#issuecomment-8204156833).
Apple only. Bring back a shared log on a new phone.

## A. What should the first minute feel like?

**Recommend 2.** The bottle and diaper give the lighthouse context before anyone reads the first line.
Only the Welcome drawing changes. Both use the same six pages.

| Start | Light | Dark |
|---|---|---|
| 1. Lighthouse alone | [Light](mockups/first-run/r2/beacon-light.png) | [Dark](mockups/first-run/r2/beacon-dark.png) |
| 2. Lighthouse with bottle, diaper and waves | [Light](mockups/first-run/r2/shore-light.png) | [Dark](mockups/first-run/r2/shore-dark.png) |
| Shared story | [Light](mockups/first-run/r2/story-light.png) | [Dark](mockups/first-run/r2/story-dark.png) |

Read across, then down. The first five panels show **one page**:

1. Gesture demonstration, touch down, slide.
2. Release, Reduce Motion still, shared timeline on Today.
3. Home and Lock Screen widgets, Begin, setup.

Label all samples “Example” or “Practice”. Use synthetic data only, including during replay.
The [cached captures](https://github.com/changelog-app/changelog/actions/runs/52388083307) predate
[one continuous Today](main-screen-addendum.md). The board places real controls above the day line and entries.
Show [Growth enabled](quick-log-addendum.md#51-rule-d9) in the full-width fifth slot without changing anyone’s settings.
Example clock: 4:30 AM, 70 minutes after the 3:20 AM bottle. The widget examples have independent clocks.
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

Use #883’s final offer, sync disclosure and recovery states unchanged.
Never promise recovery for a local-only log.

## D. Moving through the introduction

**Recommend one thumb-reachable action per page.** Full screen, real status bar, no tabs.
Use [flat bands](flat-addendum.md) and [Pebble §§6–11, 14](pebble-spec.md).
Back returns one page before commitment. Keep Skip next to Back, below the main action.
Target under a minute: six taps from Welcome to Today with defaults.

Show six equal segments below the status bar on every page. Fill through the current page, never by elapsed time.
Welcome is 1, practice 2, Today 3, widgets 4, Begin 5 and setup 6.
Recovery belongs to 1. Bring, Join and their results belong to 5. Returning restores the matching segment.
Swipe forward or tap Continue through features. Swipe back mirrors Back. Skip stays visible.
Never infer sign-in, account choice, file access or consent from a swipe. Keep explicit actions at these boundaries.

| Page | Main action | Skip |
|---|---|---|
| Practice, Today, widgets | Next page | Begin |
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

### How does the demonstration become practice?

**Recommend one silent pass.** A touch marker presses Bottle for 0.35 s, slides to 120 mL and lifts.
Show the amount, then rest on Bottle. Animation never advances the page.
Reduce Motion starts with the still ring and instructions. No moving marker.

Touching Bottle at any point stops the demo immediately. Use that same touch as the practice origin.
Keep Bottle fixed. Give practice the whole gesture until lift or cancellation, even across the page edge.
Tap previews the [bottle sheet](quick-log-addendum.md). Hold opens the real ring with its normal thresholds.
Release over a choice shows “You chose 120 mL” for the example amount and “Practice · Nothing was saved”.
Release in the hub or interrupt to reset. Allow unlimited retries. Never restart the animation over a touch.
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
then practice, Today and widgets. Use four segments. Done or Skip returns to the row.
No recovery lookup, setup, writes or checkpoint changes.

Follow [Pebble §§12, 15](pebble-spec.md). At 375 × 667 pt and AX5, scroll the body above the safe-area actions.
Stack values under labels, wrap freely, drop decorative art first. If actions crowd out content, scroll the whole page.
Keep every target at least 44 × 44 pt. Reduce Motion uses a fade instead of sliding.

VoiceOver focuses the heading with position (“Log with one hand, page 2 of 6”), then content, then actions.
Hide individual segments and the animated marker. Describe each example once:
“Bottle shortcut at 120 milliliters”, “Today with Growth and your partner’s entries”,
“Last feed and next estimate”, “Quick log shortcuts” or “Lock Screen feed and diaper times”.
Hide decorative pixels. Read selected units in full. Announce recovery progress and result once each.
Offer “Try a tap” and “Try a hold” as buttons with the same outcomes for VoiceOver, Switch Control and large text.
Verify the short-phone path with VoiceOver and Reduce Motion, including Back after joining and focus after replay.
