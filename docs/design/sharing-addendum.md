# Pebble addendum: sharing a log

[Owner decision, 2026-12-21](https://github.com/changelog-app/changelog/issues/79#issuecomment-7905398900).
Practice status, direct Practice journal entry and setup steps 1–6 shipped.
Real sharing is built behind the gate and off in Release.
Extends [Settings](settings-addendum.md) and [Account](account-addendum.md).
Keep [ADR 0017](../decisions/0017-two-caregiver-sync-supabase.md).
Real entries stay local in shipped builds until the owner passes the
[trial](../sync-design.md#15-practice-trial-gate) again and a separate launch change opens the gate.

| Pick | Contract |
|---|---|
| S1 A | Same status atop Caregivers and in Settings. People and actions in grouped trays below. |
| S2 A | Practice journal opens directly from Caregivers. Switch reads “Sync practice entries” until launch. |
| S3 A | Today unchanged. No sharing badge or failure shortcut. |
| S4 B | Owner Off ends sharing for everyone without deleting the log. |

<img src="mockups/sharing/09-settings-on-practice-light.png" width="190" alt="Settings during practice"> <img src="mockups/sharing/08-owner-practice-night.png" width="190" alt="Practice status and journal at night"> <img src="mockups/sharing/08-owner-real-light.png" width="190" alt="Caregivers after launch"> <img src="mockups/sharing/12-off-owner-real-night.png" width="190" alt="Owner ends sharing without deleting the log">

## What this iPhone shares

Robin creates the log. Sage joins. Robin sees “Shared with Sage · Synced”.
Sage sees “Shared with Robin · Synced”. Prefix both with “Practice ·” during the trial.
Show last successful sync below the Caregivers status. Tap for Sync status.
“Synced” means this phone caught up with the server. Sage’s phone may still be offline.

Use the active journal, account, enrollment, roster, device history choice and matching sync diagnostics.
Today’s private session cannot report practice membership. About uses the same journal’s health.
Account reports sign-in only. Never copy caregiver names into diagnostics exports, widgets or Lock Screen labels.

| State | Row value before practice prefix | Device behavior |
|---|---|---|
| Opening | Checking sharing… | Wait for membership. Failed check offers Retry, never assumes Off. |
| No enrollment | This iPhone only · Sync off | Trial: “Practice · Not sharing · Not started”. Local logging needs no account. |
| Owner alone | Just you · Synced | Use actual health. Showing a code adds nobody. |
| Redeemed, history unresolved | Shared with Robin · Finish setup | Read access granted. Switch stays off. Resume choice before upload. |
| First pass pending | Shared with Robin · Waiting to sync | Switch on after setup. Empty queue alone cannot prove success. |
| Pending writes | Shared with Robin · 2 entries waiting | “Saved” means saved on this device. |
| Offline, stale roster | Last shared with Robin · Offline | Show last success and unsent count. Retry on reconnect. |
| Failed pass, known roster | Shared with Robin · Couldn’t sync | Keep switch on. Show Retry now and Diagnostics. Don’t assume an outage means offline. |
| Known enrollment, unknown roster | Shared log · Checking caregivers… | Retry roster lookup. Never guess a name or show “Just you”. |
| Confirmed exit | Sharing ended · Off | Clear roster and invite. Keep saved entries. Offer “Join a partner’s log” first to scan a new invite. |

Failed membership check? Show “Checking sharing…” and Retry, even offline.
Keep names in memory only. Offline after relaunch with cached enrollment, show “Shared log · Offline”
until roster lookup succeeds ([owner choice A](https://github.com/changelog-app/changelog/issues/519#issuecomment-7913241418)).
Show “Never” before first success. Include date for earlier days. Surface clock skew, held entries and conflicts.
Show conflict count and “This iPhone kept its copy.” Don’t mask unresolved work with a checkmark.

Both phones show active caregivers after redemption and history choice. Mark the current account “You”.
Show Owner or Partner once per account. Clear names on account, log or enrollment change.

## Setup

1. **Choose a path.** Caregivers opens signed out. “I’ll show the code” starts a log. “I have a code” opens the scanner.
   Switching on while signed out opens Account first. Return to setup after sign-in. Resume unfinished setup instead of creating another log.
2. **Create.** Require Sign in with Apple. Ask for a display name, 1 to 40 trimmed Unicode scalars.
   Before Create, show what uploads: new practice entries during trial, existing and new journal entries at launch.
3. **Invite.** Owner only. Before revealing the QR, explain: “Anyone who scans and signs in with Apple can read this log immediately.”
   One use, ten minutes. QR holds only the code. Keep a white quiet zone in both modes.
   Show expiry above the QR. Replace expired QR with Show a new code. Dismissing the QR doesn’t revoke it.
4. **Scan.** Continue opens the camera prompt: “Scan your partner’s invite code to join their log.” If denied, show Open Settings. Both buttons are at least 60 pt tall. Sign in with Apple if needed.
   Checking a code doesn’t consume it. New caregiver enters a name. Existing caregiver confirms “Join as Sage” without retyping.
   Use a fresh code per device. Unusable code: ask for a new one and offer Scan again.
5. **Join.** Redemption grants immediate access. No approval. If the reply is lost, check membership before retrying.
   Refresh while the QR is visible and on foreground. When a new member appears, show the roster.
   Only issue another code on request ([owner choice A](https://github.com/changelog-app/changelog/issues/520#issuecomment-7925412593)).
   Same-account joins keep role and one roster entry. Unchanged headcount cannot prove a code is unused.
6. **Choose history.** “You joined. Sync hasn’t started.” Show local count, journal and date range.
   Add merges by ID. Earlier practice samples stay local. Archive keeps a device copy for export outside the timeline and upload source.
   Every joining device chooses, even with zero entries, after rejoining or on a second owner device.
   Recheck changed counts and dates. Resume a saved choice with Continue. Never carry a receipt into a new enrollment.
   If history changes before the archive file moves, show the new summary and ask again
   ([owner choice A](https://github.com/changelog-app/changelog/issues/521#issuecomment-7946876002)).
7. **Return.** Show one row per caregiver, self marked “You” and owner marked “Owner”.
   Owner gets invite and Manage sharing. Partner gets Leave. Keep Erase this iPhone in Settings > Data.

## Trial and launch

During trial, “Today stays private” sits above the status. Open **Caregivers > Practice journal** when ready.
Show latest sample, count, Log a practice wet diaper, Start/Stop practice feed and Undo practice feed stop.
Keep save feedback separate from sync. Compare a new event across phones, not totals that include local samples.

At launch remove practice controls, seeds, counts, prefix and test instructions. Rename the switch “Sync with caregivers”.
Keep roster, history, retry and diagnostics. Require fresh opt-in. Never promote practice enrollment or upload samples.
Verify [real transport and status in isolated QA](../sync-rollout.md#real-journal-gate-524).
Create and Add exclude entries already removed on this phone.

## Turning off

- **Partner:** confirm Leave. All devices for that membership stop. Owner keeps the log.
- **Owner:** “End sharing for everyone?” Confirm with “End sharing” or Cancel.
  All devices stop. Keep the server log. Never call Delete shared log. Keep that separate, explicit action in Manage sharing.
  Use `end_sharing`. To share again, start a new log from local entries.
  In Caregivers › Manage sharing, owners can confirm “Delete ended log” for a specific ended practice log
  ([#523 choice A](https://github.com/changelog-app/changelog/issues/523#issuecomment-7955518400)).
- **Remove:** name the partner and explain all-device scope. Owner returns to solo. Removed devices show “Sharing ended” on detection.

Each device keeps its local entries. Unsent entries won’t sync. Keep the switch on until confirmation succeeds.
For an ambiguous result, recheck membership before claiming success. Sign-out isn’t Leave.

## Layout and review

Use [Settings §§3–5](settings-addendum.md#3-layout): 16 pt margins, 26 pt tray radius, 34 pt glyph chips,
64 pt minimum rows, 28 pt section gaps. Use `person.2` in Settings, the sync state glyph atop Caregivers.
Fit scanner and confirmation sheets to content plus safe areas. Expand for keyboard and large text, then scroll.
Stack trailing controls before truncating names. VoiceOver reads scope, relationship, health and last success.
Announce changes once. Speak QR expiry in minutes, never its contents.

Check long identical names, AX5, narrow iPhone and resized iPad. Check both devices after relaunch,
interrupted history, offline removal, same-account join and fresh rejoin. Confirm each person can identify the shared journal,
other caregiver and pending work without opening Diagnostics.

## Mockups

[12 steps](mockups/sharing/), each in practice and real, light and night. 402 × 874 pt at 3x.
Synthetic names, entries and nonfunctional QR. System sign-in and permission dialogs omitted.

| Frames | Path |
|---|---|
| 01–03 | Choose a path, create, show invite |
| 04–06 | Scan, join with new name or confirm existing identity |
| 07–09 | Choose history, owner roster, Settings after setup |
| 10–12 | Practice journal or real sync details, failed sync, owner Off |

## Rejected

- B: initials card and separate setup sheets. Less room for names and recovery.
- Trial controls buried in Sync status, extra Today chrome, owner Off via deletion.
