# Pebble addendum: sharing a log

[Owner decision, 2026-12-21](https://github.com/changelog-app/changelog/issues/79#issuecomment-7905398900).
Real sharing is on since 2026-12-24; practice sharing left the app ([#525](https://github.com/changelog-app/changelog/issues/525)).
Extends [Settings](settings-addendum.md) and [Account](account-addendum.md).
Keep [ADR 0017](../decisions/0017-two-caregiver-sync-supabase.md).
Entries stay local until someone creates or joins a log on that device
([§15](../sync-design.md#15-real-sharing)).

| Pick | Contract |
|---|---|
| S1 A | Same status atop Caregivers and in Settings. People and actions in grouped trays below. |
| S2 A | Superseded by [#525](https://github.com/changelog-app/changelog/issues/525): no Practice journal. Switch reads “Sync with caregivers”. |
| S3 A | [#690](https://github.com/changelog-app/changelog/issues/690) supersedes the no-shortcut rule. Today shows one offline button only when the shared log is unreachable. No healthy badge. |
| S4 B | Owner Off ends sharing for everyone without deleting the log. |

<img src="mockups/sharing/08-owner-real-light.png" width="190" alt="Caregivers after launch"> <img src="mockups/sharing/12-off-owner-real-night.png" width="190" alt="Owner ends sharing without deleting the log">

## What this iPhone shares

Robin creates the log. Sage joins. Robin sees “Shared with Sage”.
Sage sees “Shared with Robin”. An owner alone sees “Just you”.
Healthy sync has no label, icon, last-sync line, or announcement.

Use the active journal, account, enrollment, roster, device history choice and matching sync diagnostics.
Account reports sign-in only. Never copy caregiver names into diagnostics exports, widgets or Lock Screen labels.

| State | Row value | Device behavior |
|---|---|---|
| Opening | Checking sharing… | Wait for membership. Failed check offers Retry, never assumes Off. |
| No enrollment | This iPhone only | No sync status. Local logging needs no account. A phone from practice sharing starts here. |
| Owner alone, healthy | Just you | Show only after the roster confirms it. Showing a code adds nobody. |
| Redeemed, history unresolved | Shared with Robin · Finish setup | Read access granted. Switch stays off. Resume choice before upload. |
| First pass pending | Shared with Robin · Waiting to sync | Switch on after setup. Empty queue alone cannot prove success. |
| Pending writes | Shared with Robin · Waiting to sync | “Saved” means saved on this device. Count only finished entries that still need sending. |
| Offline, roster loaded this launch | Last shared with Robin · Offline | Retry on reconnect. |
| Other sync failure | Shared with Robin · Couldn't sync | Only if the last pass failed; a lost live connection alone says nothing. Keep switch on. Without a loaded roster, use “Shared log”. Keep Diagnostics available. |
| Kept conflict, passes succeed | Shared with Robin · Sync conflict | Settings only, no Retry: another pass can't settle it. Nothing on Today. |
| Known enrollment, unknown roster | Shared log · Checking caregivers… | Retry roster lookup. Never guess a name or show “Just you”. |
| Confirmed exit | Sharing ended | Clear roster and invite. Keep saved entries. Offer “Join a partner’s log” first to scan a new invite. |

When sync is pending or has a problem, show last successful sync, unsent count and Retry in
Settings and Caregivers. Include the date for earlier days. Show “Never” only when this phone has never synced that log and the history is known.
If history is unknown, omit the time line. Keep the last sync and unsent count for the matching
enrollment across failed checks. Never count a running timer as unsent.

A failed membership check never means sharing is off or the owner is alone.
Cached enrollment preserves display details, not verified membership.
Keep names in memory only. After relaunch without a loaded roster, use “Shared log” with the applicable status,
such as “Shared log · Offline” ([owner choice A](https://github.com/changelog-app/changelog/issues/519#issuecomment-7913241418)).
Without known enrollment, use “Checking sharing…” with Retry.

Keep clock warnings, held-entry details and conflicts visible. Show conflict count and
“This iPhone kept its copy.” Hide routine detail on the Sync status and Diagnostics screens when healthy.
Exported diagnostics keep the state word ([rules](../sync-design.md#8-realtime-and-transport)).

Both phones show active caregivers after redemption and history choice. Mark the current account “You”.
Show Owner or Partner once per account. Clear names on account, log or enrollment change.

## Setup

1. **Choose a path.** Caregivers opens signed out. “I’ll show the code” starts a log. “I have a code” opens the scanner.
   Switching on while signed out opens Account first. Return to setup after sign-in. Resume unfinished setup instead of creating another log.
2. **Create.** Require Sign in with Apple. Ask for a display name, 1 to 40 trimmed Unicode scalars.
   Before Create, show what uploads: existing and new entries. Say that they may include
   entries and notes from earlier shared logs. Same for Add, unless this phone has no entries.
   Birth date or sex saved here: ask separately, on Create below the name, on Add in a drawer. No default,
   cancel sends nothing ([growth percentiles D](growth-percentiles-addendum.md#d-what-leaves-this-iphone--10-14)).
3. **Invite.** Owner only. Before revealing the QR, explain: “Anyone who scans and signs in with Apple can read this log immediately.”
   One use, ten minutes. QR holds the invite code, log ID and key, no link or entries. Keep a white quiet zone in both modes.
   Show expiry above the QR. Replace expired QR with Show a new code. Dismissing the QR doesn’t revoke it.
4. **Scan.** Continue opens the camera prompt: “Scan your partner’s invite code to join their log.”
   If denied, show Open Settings.
   Both buttons fill the sheet width with 16 pt side margins. Minimum height
   60 pt. Labels have padding and wrap as needed. Sign in with Apple if needed.
   Checking a code doesn’t consume it. New caregiver enters a name. Existing caregiver confirms “Join as Sage” without retyping.
   Use a fresh code to join. A member’s own new phone needs none: [return addendum](log-return-addendum.md). Unusable code: ask for a new one and offer Scan again.
5. **Join.** Redemption grants immediate access. No approval. If the reply is lost, check membership before retrying.
   Refresh while the QR is visible and on foreground. When a new member appears, show the roster.
   Only issue another code on request ([owner choice A](https://github.com/changelog-app/changelog/issues/520#issuecomment-7925412593)).
   Same-account joins keep role and one roster entry. Unchanged headcount cannot prove a code is unused.
6. **Choose history.** “You joined. Sync hasn’t started.” Show local count, journal and date range.
   Add merges by ID. Archive keeps a device copy for export outside the timeline and upload source.
   Every device joining by code chooses, even with zero entries or on a second owner device. Coming back to the same log
   asks only if this phone has something new, and counts only what the log lacks.
   Recheck changed counts and dates. Resume a saved choice with Continue.
   If history changes before the archive file moves, show the new summary and ask again
   ([owner choice A](https://github.com/changelog-app/changelog/issues/521#issuecomment-7946876002)).
7. **Return.** Show one row per caregiver, self marked “You” and owner marked “Owner”.
   Owner gets invite and Manage sharing. Partner gets Leave. Keep Erase this iPhone in Settings > Data.

## Launch

No practice controls, seeds, counts, prefix or test instructions. Fresh opt-in on each device.
Never promote practice enrollment or upload samples.
Verify [transport and status in isolated QA](../sync-rollout.md#real-journal-checks-524).
Create and Add exclude entries already removed on this phone.

## Encrypted log

[ADR 0028](../decisions/0028-encrypted-shared-logs.md) decides. Create says once who can read the log and how it can be lost.
Code warning: the code holds the key.
“Show a code for a new iPhone”: owner and partner. QR holds log ID and key, no invite, so no expiry and nothing sent.
Say it only works for someone already in the log, same warning, “Hide code”. Gone on leaving the page. Only one code open:
it closes an open invite, and the invite closes it. App switcher cover hides both.
Someone not in the log scans it: “Ask the log’s owner for an invite.”
Key missing on a phone: say so, offer Scan of either code, then “Start a new shared log”:
[return addendum G](log-return-addendum.md#g-what-if-the-key-isnt-here--10-14-16). End sharing needs the key.
First launch after a readable log: one alert, “Share your log again”. It stays until read.

## Turning off

- **Partner:** confirm Leave. All devices for that membership stop. Owner keeps the log.
- **Owner:** “End sharing for everyone?” Confirm with “End sharing” or Cancel.
  Load what is new first, then delete the log on the server ([ADR 0028](../decisions/0028-encrypted-shared-logs.md#end-sharing)).
  Loading fails: delete nothing, say so. To share again, start a new log from local entries.
  No list of ended or practice logs.
- **Remove:** name the partner and explain all-device scope. Owner returns to solo. Removed devices show “Sharing ended” on detection.

Each device keeps its local entries. Unsent entries won’t sync. Keep the switch on until confirmation succeeds.
For an ambiguous result, recheck membership before claiming success. Sign-out isn’t Leave.

## Layout and review

Use [Settings §§3–5](settings-addendum.md#3-layout): 16 pt margins, 26 pt tray radius, 34 pt glyph chips,
64 pt minimum rows, 28 pt section gaps. Use `person.2` in Settings. No healthy sync glyph atop Caregivers.
Fit scanner and confirmation sheets to content plus safe areas. Expand for keyboard and large text, then scroll.
Stack trailing controls before truncating names. VoiceOver reads scope and relationship.
Read sync details only while there is pending work or a problem. Speak QR expiry in minutes, never its contents.

Check long identical names, AX5, narrow iPhone and resized iPad. Check both devices after relaunch,
interrupted history, offline removal, same-account join, and rejoin with and without new entries. Confirm each person can identify the shared journal,
other caregiver and pending work without opening Diagnostics.
For [#690](https://github.com/changelog-app/changelog/issues/690), capture Today,
Settings and Caregivers online and offline, in light and dark, at default text size and AX5.
Use synthetic data. Check both offline VoiceOver labels, healthy silence and automatic recovery.

## Mockups

[12 steps](mockups/sharing/), light and night. Practice frames and healthy sync copy are history. 402 × 874 pt at 3x.
Synthetic names, entries and nonfunctional QR. System sign-in and permission dialogs omitted.

| Frames | Path |
|---|---|
| 01–03 | Choose a path, create, show invite |
| 04–06 | Scan, join with new name or confirm existing identity |
| 07–09 | Choose history, owner roster, Settings after setup |
| 10–12 | Sync details, failed sync, owner Off |

## Rejected

- B: initials card and separate setup sheets. Less room for names and recovery.
- Trial controls buried in Sync status, persistent Today sync chrome, owner Off via deletion.
