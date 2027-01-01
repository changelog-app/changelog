# Pebble addendum: returning to a shared log

**Approved design: full-width action band and device hint.** [Factory judge, round 1, variant 2](https://github.com/changelog-app/changelog/pull/894#issuecomment-8205414062) for [#883](https://github.com/changelog-app/changelog/issues/883).
[Owner direction](https://github.com/changelog-app/changelog/issues/883#issuecomment-8203263547): Apple sign-in only. Current members can use their log without a code.
Section numbers refer to [Pebble](pebble-spec.md). Keep [flat Settings bands](flat-addendum.md) and [Account](account-addendum.md) navigation.

| Approved boards | Light | Dark |
|---|---|---|
| Offer and device hint | <img src="mockups/log-return/band-light.png" alt="Offer and caregiver row in light mode" width="320"> | <img src="mockups/log-return/band-dark.png" alt="Offer and caregiver row in dark mode" width="320"> |
| Choice, progress and access | <img src="mockups/log-return/states-light.png" alt="Recovery states in light mode" width="320"> | <img src="mockups/log-return/states-dark.png" alt="Recovery states in dark mode" width="320"> |

[Main run 52388083307](https://github.com/changelog-app/changelog/actions/runs/52388083307). Independent synthetic examples. Read down each column.
Left: Account, Caregivers, then Account without a log. Right: another caregiver’s view, then the offer at AX5.
Recovery board left: several logs, history, interruption. Right: loading, lost access, same message at AX5.
Panels crop unchanged rows. AX5 shows the section scrolled to the top.

## A. Where does the offer go? (§§8, 10, 14)

Center “Use this log” in a full-width band. Use `chipFill`, `timer` text and a 56 pt minimum row.

After Sign in with Apple, check current membership. For one match show this below Account status and above Share in Caregivers:

> Your log is on the server. Use it on this phone?
>
> New entries on this iPhone will sync with the shared log.
>
> **Use this log**

Keep Create and Join usable. No popup or dismissal. Back leaves sharing off. Signing in alone uploads nothing.
Never offer a local-only journal. Joining someone else’s log still needs a fresh code. Keep [scanner and invite rules](sharing-addendum.md#setup).

## B. Which log and whose entries? (§§10, 16)

When several logs match, show one button per active log. Show other caregivers’ names and the localized start date.
For a sole caregiver use “Your log” with the date. No default selection. Each row does the same work as Use this log.
Recheck access for the chosen log. Keep the caregiver’s name and role. No name field, invite or partner approval.

Empty phone: load in one tap. Otherwise open the existing Caregivers history choice before sync.
Count only saved entries missing from that log. Show count and dates. Ask once per unchanged set.
“Add to the log” merges by ID and warns about entries and notes from earlier logs.
“Archive on this iPhone” keeps an exportable copy outside the timeline and upload set.
Keep removed entries local. Drafts stay out. Recheck changed history before moving anything.
This exception to the zero-entry question applies only to returning through Apple, not joining by code.

## C. What if loading stops? (§§11, 12, 16)

Replace the offer in place with “Loading your shared log…” and one progress indicator.
Both pages reflect the same operation. Keep the journal intact until the full log is ready.
Offline or interrupted: show “Loading paused” and Continue. Resume automatically when online or on next launch.
Phone not registered on the server yet: say “Try again when you’re back online.” The choice stays, also after relaunch. Dropped only once the server says the account isn't in that log.
Continue retries now. Recheck account and membership first. Resume the saved choice without duplicate uploads.
Before a match, a failed lookup stays unverified. Retry later without claiming access or removal.

On success use the existing shared status and roster. Start syncing new entries. Clear stale offers and names on sign-out or account change.

## D. Who sees a message? (§§14, 16)

If the account never belonged to a log, leave the signed-in Account page unchanged.
No row for an account whose log is gone: encrypted logs leave no trace to tell it by.
A phone that was in the log says “Sharing ended” as before.

Stop a pending return on lost access. Keep local entries. Show no former names, dates or device details.
If other active logs remain, offer only those.

## E. What do other caregivers see? (§§6, 15)

Append “on more than one device” to the role only when confirmed for this log.
Keep one row per caregiver. Don’t show a device count.
Never infer a device from a sign-in. Omit unknown hints. No device names, activity times or extra Remove actions.

## F. How does it read? (§§6, 15)

Use a scrolling column with wrapping text through AX5. Stack role, hint and Remove when space runs out.
Use native buttons. Read the question and sync consequence before the button. Read each log’s names and date together.
Keep Remove separate. With VoiceOver, check one announcement at loading start and one per result:
“Loading paused”, “Your shared log is ready” or the access message. No repeat on redraw or page change.
At AX5 verify both messages and the action remain reachable in either palette.

## G. What if the key isn't here? (§§10, 14, 16)

Same section on Account, Caregivers and first run. Order fixed: what is missing, “Scan a code”, iCloud Keychain and where to turn
it on (no time promised), number of other caregivers ([#939](https://github.com/changelog-app/changelog/issues/939), owner choice A: number only, no names), then
“No other iPhone with this log? Then nobody can read it, and the key can’t be replaced.” with “Start a new shared log”.

- Page open and app active: look every 5 s, this iPhone's Keychain only, no request. Also on foreground and launch. Not while the scanner is open; once when it closes.
- Key comes, nothing chosen yet → row turns into “Use this log”. Return already chosen → goes on by itself. Say it once.
- Keychain unreadable: “can’t read the key right now”. Never “missing” or “found”.
- Scan takes only the key of the log it was opened for, from a [key code](sharing-addendum.md#encrypted-log) or the owner's invite. Invite stays
  unused. Any other code: refusal inside the section, page stays.
- Several logs without key: each with its own Scan and “Start a new shared log”.
- First run: “Skip” also while waiting for the key. Same section later in Settings.

**Start a new shared log.** Ask the server for the role, then confirm. Owner: “End the old log”, ends for everyone, server copy
deleted for good. Partner: “Leave the old log”, stays for the others, back only with a new invite. Entries here stay.
Key found, Keychain unreadable, offline or role changed → stop, nothing changed, say why or ask again. Afterwards the usual Create page.
Same offer on an iPhone that lost the key while sharing.

## Rejected

- Round 1, variant 1: the unchanged roster hides use on another phone.
- Round 1, variant 3: the trailing action loses the full-width band, and the exact device count adds unnecessary detail.
