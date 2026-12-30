# Pebble addendum: returning to a shared log

**Approved design: pending.** Draft, round 1 for [#883](https://github.com/changelog-app/changelog/issues/883).
[Owner direction](https://github.com/changelog-app/changelog/issues/883#issuecomment-8203263547): Apple sign-in only. Current members can use their log without a code.
Section numbers refer to [Pebble](pebble-spec.md). Keep [flat Settings bands](flat-addendum.md) and [Account](account-addendum.md) navigation.

| Round 1 | Light | Dark |
|---|---|---|
| 1. Inline action, unchanged roster | [Row](mockups/log-return/r1/row-light.png) | [Row](mockups/log-return/r1/row-dark.png) |
| 2. Action band, several devices | [Band](mockups/log-return/r1/band-light.png) | [Band](mockups/log-return/r1/band-dark.png) |
| 3. Caregiver first, device count | [Names](mockups/log-return/r1/people-light.png) | [Names](mockups/log-return/r1/people-dark.png) |
| All three: choice, progress and access | [States](mockups/log-return/r1/states-light.png) | [States](mockups/log-return/r1/states-dark.png) |

[Main run 52388083307](https://github.com/changelog-app/changelog/actions/runs/52388083307). Independent synthetic examples. Read down each column.
Left: Account, Caregivers, then Account without a log. Right: another caregiver’s view, then the offer at AX5.
Shared board left: several logs, history, interruption. Right: loading, lost access, same message at AX5.
Panels crop unchanged rows. AX5 shows the section scrolled to the top.

## A. Where does the offer go? (§§8, 10, 14)

Recommend 2. The full-width action separates returning from creating or joining. Use `chipFill`, `timer` text and a 56 pt minimum row.
Option 1 keeps the usual leading action. Option 3 leads with the other caregiver’s name and puts the action at the trailing edge.

After Sign in with Apple, check current membership. For one match show this below Account status and above Share in Caregivers:

> Your log is on the server. Use it on this phone?
>
> New entries on this iPhone will sync with the shared log.
>
> **Use this log**

Keep Create and Join usable. No popup or dismissal. Back leaves sharing off. Signing in alone uploads nothing.
Never offer a local-only journal. Joining someone else’s log still needs a fresh code. Keep [scanner and invite rules](sharing-addendum.md#setup).

## B. Which log and whose entries? (§§10, 16)

Recommend one button per active log when several match. Show other caregivers’ names and the localized start date.
For a sole caregiver use “Your log” with the date. No default selection. Each row does the same work as Use this log.
Recheck access for the chosen log. Keep the caregiver’s name and role. No name field, invite or partner approval.

Empty phone: load in one tap. Otherwise open the existing Caregivers history choice before sync.
Count only saved entries missing from that log. Show count and dates. Ask once per unchanged set.
“Add to the log” merges by ID and warns about entries and notes from earlier logs.
“Archive on this iPhone” keeps an exportable copy outside the timeline and upload set.
Keep removed entries local. Drafts stay out. Recheck changed history before moving anything.
This exception to the zero-entry question applies only to returning through Apple, not joining by code.

## C. What if loading stops? (§§11, 12, 16)

Recommend replacing the offer in place with “Loading your shared log…” and one progress indicator.
Both pages reflect the same operation. Keep the journal intact until the full log is ready.
Offline or interrupted: show “Loading paused” and Continue. Resume automatically when online or on next launch.
Continue retries now. Recheck account and membership first. Resume the saved choice without duplicate uploads.
Before a match, a failed lookup stays unverified. Retry later without claiming access or removal.

On success use the existing shared status and roster. Start syncing new entries. Clear stale offers and names on sign-out or account change.

## D. Who sees a message? (§§14, 16)

Recommend silence for an account that never belonged to a log. Keep the signed-in Account page unchanged.
Only confirmed departure, removal or ended sharing with no active log gets this inline message:

> This account is no longer in a shared log. You need a code to join one. Your entries stay on this iPhone.

Stop a pending return on lost access. Keep local entries. Show no former names, dates or device details.
If other active logs remain, offer only those.

## E. What do other caregivers see? (§§6, 15)

Recommend 2: append “on more than one device” to the role only when confirmed for this log.
One person, one row. Option 1 leaves the role alone. Option 3 gives the count, such as “2 devices”.
Never infer a device from a sign-in. Omit unknown hints. No device names, activity times or extra Remove actions.

## F. How does it read? (§§6, 15)

Recommend a scrolling column with wrapping text through AX5. Stack role, hint and Remove when space runs out.
Use native buttons. Read the question and sync consequence before the button. Read each log’s names and date together.
Keep Remove separate. With VoiceOver, check one announcement at loading start and one per result:
“Loading paused”, “Your shared log is ready” or the access message. No repeat on redraw or page change.
At AX5 verify both messages and the action remain reachable in either palette.
