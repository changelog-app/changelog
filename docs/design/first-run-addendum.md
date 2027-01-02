# Pebble addendum: first run

**Approved design: seven pages, round 4, variant 1.**
[Owner approval on #885](https://github.com/changelog-app/changelog/issues/885#issuecomment-8206344585).
Apple only. Bring back a shared log on a new phone.

## A. What should the first minute feel like?

“Start a new log” spans the width above Join and Bring.
Both measurement questions fit on one page. Continue stays on the right.

| Start | Light | Dark |
|---|---|---|
| Welcome: bottle lit, diaper lit, rest, Reduce Motion | <img src="mockups/first-run/welcome-light.png" width="300" alt="Four lighthouse states in light mode"> | <img src="mockups/first-run/welcome-dark.png" width="300" alt="Four lighthouse states in dark mode"> |
| Practice through Open Today | <img src="mockups/first-run/story-light.png" width="300" alt="Practice, timeline, widgets and setup in light mode"> | <img src="mockups/first-run/story-dark.png" width="300" alt="Practice, timeline, widgets and setup in dark mode"> |

Read across, then down on the second board:

1. Practice: demonstration sliding to an amount, finger down, release.
2. Shared timeline, widgets, Begin.
3. Two regional presets for the same units page, then optional details.

Label all samples “Example” or “Practice”. Use synthetic data only, including during replay.
Use the [cached captures](https://github.com/changelog-app/changelog/actions/runs/52388083307) for controls and widget faces.
Practice shows Bottle, Diaper, Nursing and Pump only. No Growth button anywhere in the introduction.
Show the timeline from [Today](main-screen-addendum.md) without log buttons or tabs.
Above the eight entries, plot that day’s four bottles, one nursing and three diapers.
Keep reverse order, 10 PM through 3 AM, with “by you” and “by Partner” under entries.
Align all three widget rows to the same margins. Medium Care times spans the first row.
Pair small Quick log with small Care times, then [Lock Screen Care times and Next feed estimate](lock-screen-addendum.md)
in equal columns. Home and Lock Screen samples have independent clocks.
Keep “around now” and “No feed logged since” per [#859](https://github.com/changelog-app/changelog/issues/859#issuecomment-8187121409).
Never extrapolate another feed. The widget shows an upcoming estimate.

## B. When does it run?

Save progress on this phone. Show Welcome before Today only on a fresh phone without a log.
An existing log, even empty, skips introduction on update. Finishing counts even without a first entry.
Erasing everything on this iPhone clears the checkpoint. Signing out doesn't.
Deleting the app and installing it again starts signed out
([owner choice A](https://github.com/changelog-app/changelog/issues/885), from chat). A shared log needs a new Apple sign-in.

Erase opens page 1 once it has fully worked. Unconfirmed removal comes first: “Before you start again”, the
[existing warning](settings-addendum.md#erase-this-iphone) and OK. It returns after a relaunch until OK.

Resume the last unfinished page and unit choices. A completed join, import or restore takes precedence over an old page.
Never repeat a write or reopen the camera, file picker or Apple prompt on launch.
Resume interrupted recovery under [#883](https://github.com/changelog-app/changelog/issues/883#issuecomment-8203667609).
Keep sensitive fields out of progress state.

## C. Welcome and recovery

Show the lighthouse alone. No icon tile, waves or separate symbols.
Follow the [transparent artwork](icon/svg/daymark-dark-transparent.svg) and [hidden shape](icon/board.png).
Use a thin amber stroke (about 1.6 pt at 336 pt). A soft highlight follows each contour once:

1. Bottle: bridge the finial to the roof. Follow the lantern, gallery and tower back to the roof in one closed line.
   Add one short measuring mark at the left edge. Exclude the beams and ledge.
2. Diaper: follow the painted band clipped to the tower, both leg scoops and the rounded bottom. Trace the waistband seam.
3. Fade both strokes away. Leave the lighthouse still. Reduce Motion shows both strokes faintly from the start, without a sweep.

Never delay interaction. Stop on leaving Welcome.

Use two equal-width, 48 pt actions. Place Apple’s native button above “Continue without account”.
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

Use the full screen with the system status bar and no tabs.
Use [flat bands](flat-addendum.md) and [Pebble §§6–11, 14](pebble-spec.md).
Back returns one page before commitment. Put all three pills in one row, equal height, above the safe area.
Continue gets the widest, filled pill. Back and Skip use quieter fills. Follow visual order for VoiceOver.
Order: Back, Skip, Continue. On the last page, replace Continue with “Open Today”.
On one-tap choice pages, show only Back and Skip. Welcome keeps the two account actions instead.
Target under a minute: seven taps from Welcome to Today with defaults.

Show seven equal segments below the status bar. Fill through the current page, never by elapsed time.
Welcome is 1, practice 2, Today 3, widgets 4, Begin 5, units 6, optional details 7.
When a log already has both details, omit page 7 and shorten the indicator once that log is known.
Recovery belongs to 1. Bring, Join and their results belong to 5. Returning restores the matching segment.
Swipe forward or tap Continue through features. Swipe back mirrors Back. Skip stays visible.
Never infer sign-in, account choice, file access or consent from a swipe. Keep explicit actions at these boundaries.

| Page | Main action | Skip |
|---|---|---|
| Practice, Today, widgets | Next page | Begin |
| Begin | Tap Start, Join or Bring directly. Start opens units. | New log on this phone |
| Bring | Tap Huckleberry CSV or backup to open the picker | New-log path without import |
| Units | Keep both visible selections and advance | Use both regional presets and advance |
| Optional details | Apply choices, then Today or the reports page | Same way on, without adding details |

Join opens the existing [scanner](sharing-addendum.md) in one tap.
Ask for camera access only there. Ask for Apple sign-in after scanning only if needed.
Bring opens the source page. Backup opens the existing restore picker directly.
No second confirmation of the route. Keep the checks before changing data.
Keep file previews, disclosures and confirmation steps. Cancel before commitment returns to Begin without changing the log.

After join, import or backup restore, show setup. Back now shows only the result and Continue back to setup.
Use “You joined the shared log”, “You imported your entries” or “You restored your backup”.
Never offer to start over or undo a completed operation. Open Today with its real log controls ready for the first feed.

### How does the demonstration become practice?

Play once without sound. A touch marker presses Bottle for 0.35 s, slides to 120 mL and lifts.
Show the amount, then rest on Bottle. Animation never advances the page.
Reduce Motion starts with the still ring and instructions. No moving marker.

Touching Bottle at any point stops the demo immediately. Use that same touch as the practice origin.
Keep Bottle fixed. Give practice the whole gesture until lift or cancellation, even across the page edge.
Tap previews the [bottle sheet](quick-log-addendum.md). Hold opens the real ring with its normal thresholds.
Release over a choice shows “You chose 120 mL” for the example amount and “Practice · Nothing was saved”.
Release in the hub or interrupt to reset. Allow unlimited retries. Never restart the animation over a touch.
No journal, Practice mode switch, timer, permission, sync or widget change. Continue works without trying.

## E. What to ask

Ask about units first. Preset bottle volume and growth independently from iPhone region.
Show “120 mL” beside “4 fl oz” above “5 kg, 60 cm” beside “11 lb, 24 in” on the same page.
These are examples, not exact conversions or entries. Tap to change either selection independently.
Use a light fill and outline on each selected choice. Explain the iPhone region once below both pairs.
Announce the selected value. Keep the regional explanation accurate after changes. No other preferences or name.
Birth date and sex start unset. Either can stay unset. Allow clearing each.

Explain the optional fields: “Changelog uses birth date and sex to show growth percentiles in Trends.”
Use [#884’s final wording](https://github.com/changelog-app/changelog/issues/884#issuecomment-8203638266) once approved.
No percentile or judgment here. Omit fields already supplied by a joined or restored log.
Never overwrite them. For shared logs, say above the button that everyone in the log sees them. Open Today, or
Continue before the reports page, saves without confirmation ([#982](https://github.com/changelog-app/changelog/issues/982)).

### The last page: crash and usage reports

Owner 2027-01-01, from chat: a step of its own, near the end ([ADR 0029](../decisions/0029-crash-and-usage-reports.md)). Page 8, after the optional details, 7 without them.
Only in a build that can send reports and while nobody has answered. “Open Today” on the page before becomes “Continue”.
Two equal cards, neither filled: “Share” and “Don’t share”. Either opens Today. Back below, no Skip: “Don’t share” is as easy.
Asked again when the question changes (2027-01-02, live reports), except after a no.
What is never sent, where it goes and the privacy policy stand under the cards.

People who update get the same page without segments and Back, over Settings, on their first tap on its tab. Never while a feed, backup or
account action runs or something else is open, never on Today or Trends. Whoever accepted a shared log on page 1 skips setup and gets it there, too.

## F. Replay and access

In Settings under About, add “Show introduction again”. Show Welcome with Continue instead of account actions,
then practice, Today and widgets. Use four segments. Done or Skip returns to the row.
No recovery lookup, setup, writes or checkpoint changes.

Follow [Pebble §§12, 15](pebble-spec.md). At 375 × 667 pt and AX5, scroll the body above the safe-area actions.
Stack examples, wrap freely, drop decorative art first. Let the pills grow equally tall.
If the row cannot fit full labels at AX5, wrap the actions rather than truncate. Scroll the whole page if needed.
Keep every target at least 44 × 44 pt. Reduce Motion uses a fade instead of sliding.

VoiceOver focuses the heading with position (“Log with one hand, page 2 of 7”), then content, then actions.
Hide individual segments and the animated marker. Describe each example once:
“Bottle shortcut at 120 milliliters”, “A day of feeds and diapers logged by you and Partner”,
“Last feed and next estimate”, “Quick log shortcuts”, “Lock Screen feed and diaper times” or “Estimated feed at 5:10 PM”.
Hide decorative pixels. Read selected units in full. Announce recovery progress and result once each.
Offer “Try a tap” and “Try a hold” as buttons with the same outcomes for VoiceOver, Switch Control and large text.
Verify the short-phone path with VoiceOver and Reduce Motion, including Back after joining and focus after replay.

## Rejected

- [Round 1](https://github.com/changelog-app/changelog/issues/885#issuecomment-8204156833): No single direction combined a quiet welcome, a visual tour and hands-on practice.
- [Round 2](https://github.com/changelog-app/changelog/issues/885#issuecomment-8204739594): Separate symbols obscured the shapes inside the lighthouse. Growth distracted from practice.
- [Round 3](https://github.com/changelog-app/changelog/issues/885#issuecomment-8205144129): Separate unit pages added a tap. Quick log alone left space for another widget.
