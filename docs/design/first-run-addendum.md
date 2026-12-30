# Pebble addendum: first run

**Approved design: pending owner choice.** Draft, round 3 for
[#885](https://github.com/changelog-app/changelog/issues/885#issuecomment-8204739594).
Apple only. Bring back a shared log on a new phone.

## A. What should the first minute feel like?

**Recommend 1.** Join and Bring have as much room as Start.
Paired examples make units easy to compare. Continue stays on the right.

| Start | Light | Dark |
|---|---|---|
| Shared Welcome: bottle lit, diaper lit, rest, Reduce Motion | [Light](mockups/first-run/r3/welcome-light.png) | [Dark](mockups/first-run/r3/welcome-dark.png) |
| 1. Continue right, three equal choices, paired examples | [Light](mockups/first-run/r3/side-light.png) | [Dark](mockups/first-run/r3/side-dark.png) |
| 2. Continue centered, Start above Join and Bring, stacked examples | [Light](mockups/first-run/r3/center-light.png) | [Dark](mockups/first-run/r3/center-dark.png) |

Read across, then down. Both variants use the same first four pages except for navigation.

1. Practice: demonstration sliding to an amount, finger down, release.
2. Shared timeline, widgets, Begin.
3. Bottle units, weight and length, optional details.

Label all samples “Example” or “Practice”. Use synthetic data only, including during replay.
Use the [cached captures](https://github.com/changelog-app/changelog/actions/runs/52388083307) for controls and widget faces.
Practice shows Bottle, Diaper, Nursing and Pump only. No Growth button anywhere in the introduction.
Show the timeline from [Today](main-screen-addendum.md) without log buttons or tabs.
Keep a full day in reverse order, 10 PM through 3 AM, with “by you” and “by Partner” under entries.
Show Home Screen Care times and Quick log, then [Lock Screen Care times and Next feed estimate](lock-screen-addendum.md)
side by side. Home and Lock Screen samples have independent clocks.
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

**Recommend one warm shimmer.** Use round 2’s lighthouse alone. No icon tile, waves or separate symbols.
Follow the [transparent artwork](icon/svg/daymark-dark-transparent.svg) and [hidden shape](icon/board.png).
Use a thin amber stroke (about 1.6 pt at 336 pt). A soft highlight follows each contour once:

1. Bottle: bridge the finial to the roof. Follow the lantern, gallery and tower back to the roof in one closed line.
   Add one short measuring mark at the left edge. Exclude the beams and ledge.
2. Diaper: follow the painted band clipped to the tower, both leg scoops and the rounded bottom. Trace the waistband seam.
3. Fade both strokes away. Leave the lighthouse still. Reduce Motion shows both strokes faintly from the start, without a sweep.

Never delay interaction. Stop on leaving Welcome.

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
Back returns one page before commitment. Put all three pills in one row, equal height, above the safe area.
Continue gets the widest, filled pill. Back and Skip use quieter fills. Follow visual order for VoiceOver.
Variant 1: Back, Skip, Continue. Variant 2: Back, Continue, Skip.
On one-tap choice pages, show only Back and Skip. Welcome keeps the two account actions instead.
Target under a minute: eight taps from Welcome to Today with defaults.

Show eight equal segments below the status bar. Fill through the current page, never by elapsed time.
Welcome is 1, practice 2, Today 3, widgets 4, Begin 5, bottle 6, weight and length 7, optional details 8.
When a log already has both details, omit page 8 and shorten the indicator once that log is known.
Recovery belongs to 1. Bring, Join and their results belong to 5. Returning restores the matching segment.
Swipe forward or tap Continue through features. Swipe back mirrors Back. Skip stays visible.
Never infer sign-in, account choice, file access or consent from a swipe. Keep explicit actions at these boundaries.

| Page | Main action | Skip |
|---|---|---|
| Practice, Today, widgets | Next page | Begin |
| Begin | Tap Start, Join or Bring directly. Start opens bottle units. | New log on this phone |
| Bring | Tap Huckleberry CSV or backup to open the picker | New-log path without import |
| Units | Keep the visible selection and advance | Keep this regional preset and advance |
| Optional details | Apply choices and open Today | Open Today without adding details |

Join opens the existing [scanner](sharing-addendum.md) in one tap.
Ask for camera access only there. Ask for Apple sign-in after scanning only if needed.
Bring opens the source page. Backup opens the existing restore picker directly.
No second confirmation of the route. Keep the checks before changing data.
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
Ask one question per page. Show “120 mL” beside “4 fl oz”, then “5 kg, 60 cm” beside “11 lb, 24 in”.
These are examples, not exact conversions or entries. Tap to change selection. Continue accepts it.
Mark the selection by outline and fill in variant 1, solid fill and contrasting text in variant 2.
Announce the selected value. Keep the regional explanation accurate after changes. No other preferences or name.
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
Stack examples, wrap freely, drop decorative art first. Let the pills grow equally tall.
If the row cannot fit full labels at AX5, wrap the actions rather than truncate. Scroll the whole page if needed.
Keep every target at least 44 × 44 pt. Reduce Motion uses a fade instead of sliding.

VoiceOver focuses the heading with position (“Log with one hand, page 2 of 8”), then content, then actions.
Hide individual segments and the animated marker. Describe each example once:
“Bottle shortcut at 120 milliliters”, “A day of feeds and diapers logged by you and Partner”,
“Last feed and next estimate”, “Quick log shortcuts”, “Lock Screen feed and diaper times” or “Estimated feed at 5:10 PM”.
Hide decorative pixels. Read selected units in full. Announce recovery progress and result once each.
Offer “Try a tap” and “Try a hold” as buttons with the same outcomes for VoiceOver, Switch Control and large text.
Verify the short-phone path with VoiceOver and Reduce Motion, including Back after joining and focus after replay.
