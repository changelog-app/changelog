# Encrypted shared logs

Status: Accepted. Owner decision 2026-12-31 ([from chat](https://github.com/changelog-app/changelog/pull/933)): encrypt shared logs so that nobody with server access can read them, himself included.
A breaking change is fine.

Replaces "No app-level end-to-end encryption" in [ADR 0017](0017-two-caregiver-sync-supabase.md) and the server row for birth date and sex from
[#884](https://github.com/changelog-app/changelog/issues/884). The journal rules of [ADR 0002](0002-storage.md) stay.

Describes the code since the switch below, except its step 4.

## Context
A shared log is stored on Supabase in readable form. Every phone keeps the full journal, so the server only has to carry data, never to understand it.

Terms: **key** = one log's secret. **Box** = data only the key opens. **Upload** = one row on the server.
**Encrypted log** = a log with a key. **Readable log** = one from before.

## Decision

1. A log gets one random 256-bit key on the phone that creates it. The key never changes and never reaches the server.
2. Everything a person enters leaves the phone in a box: entries, names, birth date, sex, widget content.
3. The QR code carries log ID, key and one-time invite. The joining phone sends only the invite.
4. Another iPhone of the same person gets the key from a code on any iPhone in the log. iCloud Keychain can bring it without a code; nothing depends on that.
5. Remove stops access. It changes no key. New key = new log.
6. End sharing deletes the server copy at once.
7. New app versions know encrypted logs only. The server ends readable logs at the switch and deletes them 30 days later. No conversion.

### Key

- `SymmetricKey(size: .bits256)`. One per log, for the log's whole life. So two phones can't change it at once.
- The creating phone also picks the log ID (random UUID). It stores the key under that ID before it calls the server:
  a lost reply or a killed app never leaves a log without a key.
- [HKDF](https://developer.apple.com/documentation/cryptokit/hkdf)-SHA256 with the log ID (16 bytes) as salt gives four
  independent 32-byte values:

| `info` | For | Who has it |
|---|---|---|
| `changelog/1/log` | Boxes with uploads and names | App |
| `changelog/1/widget` | Widget box | App and widget extension |
| `changelog/1/id` | Upload IDs | App |
| `changelog/1/check` | `logs.key_check`: tells a phone whether its key fits this log | Server too. Says nothing about the others |

- A phone compares `key_check` before it joins, returns, uploads or opens anything. Another value → it has no key.
- The log ID comes from the QR code or this phone's Keychain, never from an answer. An answer about another log stops the phone.
  So a wrong answer can stop a phone, but not make it use another key or another log.

### Where the key is stored

| Keychain item (generic password, account = log ID) | Class | Synced |
|---|---|---|
| `com.kivarsha.changelog.logkey` | [`AfterFirstUnlockThisDeviceOnly`](https://developer.apple.com/documentation/security/ksecattraccessibleafterfirstunlockthisdeviceonly) | No |
| `com.kivarsha.changelog.logkey.icloud` | [`AfterFirstUnlock`](https://developer.apple.com/documentation/security/ksecattraccessibleafterfirstunlock) | [`kSecAttrSynchronizable`](https://developer.apple.com/documentation/security/ksecattrsynchronizable) |
| `com.kivarsha.changelog.widget` (exists, App Group): one more field, the widget value | `AfterFirstUnlockThisDeviceOnly` | No |

- Both key items: the app's own [access group](https://developer.apple.com/documentation/security/sharing-access-to-keychain-items-among-a-collection-of-apps)
  (the session's too). No call names it: iOS uses the first group the signature allows, and the release check stops if
  that isn't the app's own. Before 2027-01-02 an Info.plist value named it. Release archives are unsigned, so it had no team
  prefix, and iOS refused every call with that name on real iPhones (`errSecMissingEntitlement`). No new entitlement.
- The widget value is never sent. `WidgetCredentials.Access.key` stays what it is: random per device, sent as `x-widget-key`. Two fields, never mixed up. The extension never gets the log key.
- Siri, Quick log and background uploads run in the app process (`allowedExecutionTargets: .main`). After the first unlock they read the key while the phone is locked.
- Two copies, because the synced one can go away: signing out of iCloud
  [asks whether to delete Keychain data from the device](https://support.apple.com/en-us/109016).
- Every read, add and check of the synced item sets `kSecAttrSynchronizable`; [without it Apple returns no synced item](https://developer.apple.com/documentation/security/ksecattrsynchronizable). "Already there" on adding → read it and check it like any other.
- Read: local copy first. Missing or not fitting `key_check` → synced copy → copy it here.
- Write: local copy, read back. Fails → nothing starts. Synced copy once the server confirmed the membership, and at launch if missing or wrong, only for the log this phone is in.
  Fails → sharing goes on, next launch tries again.
- [Changing or deleting a synced item does so on every device](https://developer.apple.com/documentation/security/ksecattrsynchronizable).
  So the app never deletes it. It replaces it in one case: it doesn't fit `key_check` and the local copy does. Erase this iPhone and a fresh start delete the local
  copy only. A key alone opens nothing: the data needs membership too.
- `errSecInteractionNotAllowed` (before first unlock) = not now. Never treat it as a missing key.
- [Apple can't read iCloud Keychain](https://support.apple.com/en-us/102651), also without Advanced Data Protection.
- **iCloud Keychain is a convenience.** Apple documents no way to ask whether it's on or when an item arrives, and a simulator can't show it. Every path works if the synced copy never comes. The app looks again every 5 s while the
  waiting page is open, on foreground, at launch.
- Never in logs, diagnostics, files, `UserDefaults`, pasteboard, JSON backup or a push.

### Box

[`AES.GCM`](https://developer.apple.com/documentation/cryptokit/aes/gcm) with a 256-bit key and CryptoKit's random nonce.
`ChaChaPoly` would be as safe; web and Android have AES-GCM built in. A log makes fewer than 10^5 boxes a year; random 96-bit nonces are fine up to 2^32.

```
box     = version 0x01 | AES.GCM.SealedBox.combined     (nonce 12 | ciphertext | tag 16)
content = length (UInt32) | bytes | zeros up to a fixed size
bound   = "changelog" (9) | version (1) | purpose (1) | log ID (16) | context (16)
```

Numbers big endian, UUIDs as their 16 bytes, KiB = 1024. `bound` = `authenticating:` data. Another value than at sealing → the box doesn't open.

| Purpose | Bytes | Context | Fixed content sizes |
|---|---|---|---|
| 1 upload | Lines, verbatim, joined by `\n` | Upload ID | 2, 8, 32, 128, 512 KiB |
| 2 name | UTF-8 | Account ID | 256 bytes |
| 3 widget | `WidgetContent` JSON | ID of the newest upload it covers | 8 KiB |

Doesn't open, so the phone notices: an upload moved to another log or ID, a name given to another account, a widget box claimed for other uploads, mixed-up purposes, a changed byte, cut or joined
boxes. The same upload delivered twice changes nothing: merge by event ID.

Not noticed: uploads the server leaves out, an older name of the same person, an older widget box shown together with its own old upload ID.

### One request, one box

Phone puts everything one request sends (whole entries, up to 100 lines, a longer entry alone, as today) into one box. Reasons:

- A nursing feed is a start, a stop and its switches. Several rows would tell the kind. A diaper, a bottle, a
  feed with up to 7 switches and a new birth date all fill 2 KiB.
- Whole or not at all by itself. No start without its stop.
- Event IDs stay inside. An imported ID is computed from the entry (`HuckleberryID`).

Upload ID = first 16 bytes of HMAC-SHA256(`changelog/1/id` value, attempt byte | the lines as they go into the box, without length and zeros). Same lines again → same ID → stored once, also if the first request commits after its timeout.
Any other content → another ID, so two versions of an entry never share a row. Grouped differently → a second row; merge still shows each entry once. Nothing to remember on disk. Without the key it's a random number. Attempt = 0; +1 only if this phone has seen the row with that ID and couldn't open it. After attempt 3 → “Couldn’t sync”, no endless resending.

Every request that is alone in its pass carries a widget box, also for a note. Otherwise a missing one would tell the kind.

An entry that doesn't fit 512 KiB stays here and is shown like a conflict. The others go on.

### Birth date and sex

One line in the upload box, `v` 2, type `birthDetails`, with the `changes` object `put_birth_details` takes: birth date, sex or both, each with ID, value or removed, clock, `seen`, `agreed`. Both fields count against the same starting `revision`.
Not a journal entry; the phone sorts it out. Up to 32 KiB, because `seen` grows with changes made offline.

Every phone reads uploads in the same order. It runs the rules of [sync design §3.7](../sync-design.md#birth-date-and-sex) (`BirthDetailsServer`) over the changes in that order and gets the same result as every other phone.
Clock cap = the upload's server time, the same for all. The log's values, decided IDs and the waiting change stay in one file (`birth-details.json`), written before the cursor moves. Reading a change twice does nothing: its ID is decided. A waiting change ends in the same write that decides it.
Create and Add send saved values without a question ([owner](https://github.com/changelog-app/changelog/issues/982#issuecomment-8297677383), 2027-01-01; choice A, from chat).
Whether they still count is judged only once everything is read. A phone with an upload it couldn't open adds its entries and sends neither. An impossible value (date after the upload's UTC day + 1, unknown
sex) is ignored.

Accepted: if two phones join with values at once, the later value isn't used, but it is in its box. Someone in the log could dig it out, like a removed entry.
The same goes for every corrected or removed value: its upload stays until sharing ends. The app shows only the current one; anyone in the log, also who joins
later, could find the old one. Owner decision ([#942](https://github.com/changelog-app/changelog/issues/942), choice A, from chat).

Goes: table `birth_details`, its function, its live channel and request. The server doesn't see that a save was a birth date. "Older builds would count it as unreadable" no longer matters: they don't sync.

### Rules that move to the phone

Core sees no encryption. One row = cursor + accepted lines + number of refused lines; the app's transport opens and seals.

- **One gate** for every line from outside (catch-up, join, return), before anything else looks at it: one line, 4096 bytes, `v`, ID, clock with a counter
  at most 2^31−1, no correction that observes itself. The clock moves to the next millisecond when its counter is full; replay only ever looks at fewer corrections than before.
  Replay limit per entry: 4096 + number of its corrections, in folds. Above it, that entry goes by clock order, the rule for old corrections without a list. Otherwise a modified app could freeze the other phone. A bad line or a box that doesn't open is skipped and never blocks
  the rest. Its upload ID stays in the checkpoint, Settings shows the number, and this phone publishes no widget box. The same gate runs before sealing: what others would refuse isn't sent and is shown like a conflict.
- **Sent** = an upload came back from the server, opened, and merge counts its line as equal ([§3.1](../sync-design.md#31-merge)). Another version under the same event ID → conflict: this phone keeps its own and doesn't call it sent. A pass: catch up, send each waiting request once, catch up again. The separate read-back by ID goes.
- Reading stays as it is: up to the newest upload, then one merge, then the cursor. Pages of 50, the look at the newest row without its box.
- **Conflicts stay conflicts.** Two phones can store two versions of the same event ID, in any order. A later equal copy no longer clears one.
- Box version unknown → stop before it, keep the cursor, ask for an update.
- **No author check** (nobody logs under another member's name). Decided by factory: members trust each other, because everyone in the log can change and remove every entry anyway. An unsent entry of the other person on
  this phone goes up under its true author.
- **Names.** Trimmed, 1–40 characters, checked on the phone before sealing and after opening. A name that doesn't open shows “Unknown caregiver”,
  Remove still works. A member invented on the server shows up like that and has no key.
- **Retry by timer** only after network and server failures. No key, damaged, newer version, answer in an unknown form: wait until something changes that can help.

### Joining, a second phone, a lost key

QR text: `CL1.` + base64url without padding of `0x01 | log ID (16) | key (32) | invite (16, optional)`. The invite is the server's 32 hex characters as bytes; the phone turns only those 16 bytes back into hex before it sends them. No link.

- **Join.** Scan → look at the invite: log ID and `key_check` must fit the code → store the key on this phone → accept. The server learns only the
  invite. It works once and for ten minutes. The key in the picture has no end.
- **Code without an invite.** Every phone in the log can show one: log ID and key, for a phone whose account is already in the log. Nothing reaches the
  server. The owner's invite does the same job. Someone else can't join with it.
- **Take the key from a code.** One step for a new phone and for one that lost its key while sharing: the account is in the log, ID and `key_check` fit → store the key. This step asks nothing and changes nothing else. Already sharing → goes on.
  New phone → the [return](https://github.com/changelog-app/changelog/issues/883) continues, with Add or Archive if this phone has entries the log lacks.
- **Same person, new phone.** Sign in, the server names the log, the key comes from a code or from iCloud Keychain, then the return. The phone registers only once it has the key.
- **Restored from a backup.** Such a phone finds its membership by its old recovery nonce, without the return offer. Same check, same waiting page. The membership file isn't in backups. So: no membership file
  → drop the sync checkpoint, read the log from the start, write the file last. Merge by ID makes that harmless, a crash in between starts over.
- App killed in between: a key without a log is harmless and stays. A log without a reply is found by the recovery nonce, and its key is already here. It then asks about entries as after joining.

### Who logged it, after sharing again

Each account has one caregiver ID, kept in a private table apart from the logs until the account is deleted. `start_log` and `join_log` use it. So “by you” and the partner's name stay on entries from an earlier log, also once that log is
gone. The phone sends nothing for it. The server learns nothing new: `members` holds such a random number per person and log today. The switch fills the table from the readable log each account came to last, practice logs excluded. The ID stays after the last log is gone, until the account is deleted
([#937 choice A](https://github.com/changelog-app/changelog/issues/937#issuecomment-8255798120)).

- First log, or the account has used a code for this same log before → a new random ID, kept from then on. Someone removed and invited again keeps being a new enrollment, so an old phone can't slip back in. Each pass asks `my_log_by_nonce` first and compares the caregiver ID: `log_status` can't tell an account's phones apart.
- A phone never picks the ID. Else someone could join under another person's.
- An ID alone no longer names one stretch of sharing. Phone: join receipts and “which stretch ends” go by log ID and caregiver ID.
- The partner's name appears once the partner has joined. Someone who doesn't: no name, as for anyone who isn't in the log.

### End sharing

End sharing deletes the server copy at once (owner decision 2026-12-31, [from chat](https://github.com/changelog-app/changelog/pull/935)). For encrypted logs this replaces [#518 choice A](https://github.com/changelog-app/changelog/issues/518#issuecomment-7906721756), which kept it.

- The owner's phone deletes the `logs` row. Uploads, boxes, members, invites and devices go with it. An encrypted log is there or gone, never “ended”. “Delete the shared log” and the list of ended logs leave the app.
- Every phone keeps all entries. The others ask `log_status`, a pass `my_log_by_nonce`; a log that isn't there = removed → “Sharing ended. Entries stay on this iPhone.” Works weeks later too. Entries another phone hasn't sent stay there.
- Answer lost → ask `log_status`. Gone = done.
- The app asks first: “Every iPhone stops syncing and keeps its entries. The copy on the server is deleted and can’t be brought back. Entries another iPhone hasn’t sent yet stay on that iPhone.”
- The owner's delete policy covers encrypted logs only. Readable ones wait their 30 days, see [the switch](#the-switch).

### Removal

Remove and Leave take effect on the server at once: no reading, no writing, no pushes. The key stays.

Decided by factory: Remove changes no key, because the access rules are enough. A removed person already has everything up to that moment. For anything newer they need the boxes, and the server no longer
gives them any. Only the removed person **and** the server's data together could open newer entries: someone running the server helps them,
or its data leaks. The app says after Remove: “(Name) keeps what’s already on their iPhones and gets nothing new. For a new key, end sharing and share again.” Someone who is invited again also sees what was logged in between.

Ending and sharing again = new log, new key, remaining people scan a code. Usual log = two people: after a removal nobody has
to scan. Same way out after a stranger used a photographed code.

Rejected: a new key on every removal, sent through the server. It needs a public key per phone. The server hands those out and could slip in its own, so people
would have to compare numbers on two phones. Plus key generations, races and phones that missed a change.

## What the server holds

| Readable log | Encrypted log |
|---|---|
| `events`: line, kind, time, author, clock; one row per event | `uploads`: `log_id`, `id`, `box`, `created_by`, `created_at`; one row per request. Every stored upload marks the others for a push |
| `summary`: times, `content` | `widget_boxes`: `log_id`, `box`, `through`, and who stored the first one, for the limits. Every new box marks the widgets |
| `birth_details` | In the uploads |
| `members.display_name` | `name_box`, handed out with its account ID: it doesn't open without. Sorted by role and join date |
| `la_sessions`, `retired_channels`, `activity_tokens` (unused since 2026-12-24) | None |

Stays readable: account (Apple's ID for this app), who is in which log since when and as what, one caregiver ID per account, invites (hash, expiry, used by), device IDs, push tokens and push times,
time, uploader and size step of each upload. Supabase's request logs: address, time, path.

Amended 2027-01-02 (owner): reports to Sentry, only after a yes, name the kind of each saved entry and its time ([ADR 0029](0029-crash-and-usage-reports.md)). Server still can't tell.

Shape check in the table: version byte `0x01` and one of the fixed sizes (content + 29 bytes). Keeps a JSON line out. It can't prove that a box is encrypted; tests on the app do that.
Limits per account count rows and bytes, never content ([sync design §12](../sync-design.md#12-free-plan-behavior-and-limits)). 2 KiB per save: about 20 MB per family and year in uploads (25 saves a day), plus table overhead.

| Function | Who | Does |
|---|---|---|
| `start_log(log_id, key_check, name_box, device_nonce)` | Apple account | Log + owner. Same request again → that log |
| `look_at_invite(code)` | Apple account | Log ID, `key_check`, own name box if already in it. Doesn't use the code |
| `join_log(code, name_box, device_nonce)` | Apple account | Uses the code. Members keep name, role and ID |
| `my_logs()`, `my_log_by_nonce(device_nonce)` | Apple account | Own active encrypted logs: IDs, `key_check`, start, others' name boxes |
| `log_status(log_id)` | Apple account | Owner, active or removed. A log that isn't there: removed |
| `log_people(log_id)` | Member | Roster with name boxes |
| `add_upload(log_id, id, box, seen, widget_box)` | Member | One row. ID already there → no-op. Takes the widget box only if `seen` was the newest upload right before this one, whoever sent it. One transaction. Answers: stored or there, widget box taken or not |
| `put_widget_box(log_id, through, box)` | Member | Answers taken, covered (a box already covers the newest upload) or behind (`through` isn't the newest: catch up first) |
| `read_widget_box(key_hash)` | `widget-summary?v=2` | ID and time of the newest upload. The box only if it covers that one |

Answers and refusals, field by field: [sync design §7.1](../sync-design.md#71-encrypted-logs) and
[`encrypted_log.json`](../../supabase/tests/examples/encrypted_log.json), which server and app tests both read.

A phone owes a widget box after every catch-up that moved its cursor, unless its own box was taken for exactly that upload. The debt sits in the checkpoint (`summaryRevision`), survives a restart and ends with taken or covered. Behind → catch up first. A phone with a gap owes nothing.

The widget compares upload IDs, not times: same ID as at this phone's last catch-up → local snapshot. Newer, a box it can open, and the server had all this phone shows (`shared` revision) → that. Newer otherwise → what this phone knows, its own unsent
entries and timers included, totals hidden. No answer → local snapshot.
This phone skipped something (`unreadable` in the checkpoint) → totals hidden in every case, also without an answer. Its own entries and timers stay.

No phone may call the new functions before the switch. Phones read `uploads` through row-level security, `is_member`. Order = commit order (per-log lock).
`create_invite`, `return_to_log`, devices and push slots stay. End = delete the `logs` row.

**Deleted in the last step:** `events`, `summary`, `birth_details`, `members.display_name`; `read_event_line`, `enqueue`'s 24-hour rule, `add_events`,
`put_summary`, `put_birth_details`, `takes_birth_detail`, `widget_content`, `widget_changed`, `entries_arrived`, `read_widget`, `read_widget_summary`, old `create_log`,
`accept_invite`, `invite_member_name`, `account_logs`, `membership_for_caregiver`, `log_roster`, `approve_member`, `end_sharing` with `logs.ended_at` and the member status `pending`; Live Activity tables, their functions (`push_plan`, `push_activity_*`,
`register_timer_token`), the channel sweep and their part of the `push` function; the field list in `widget-summary`;
`supabase-sync-check.yml` with its script (counts practice entries). `push_lease` selects from `events`: replace it in the first step, else pushes stop with the deletion. `membership_status` stays as one line that answers `removed`, for versions that come back late.
Lookups of older versions stay until then and answer with nothing: `membership_for_caregiver`, `membership_status`, `account_logs`.
In the app, with the switch: `refused`, one-by-one upload, `keepHere`, `23505`/`23514` handling, `BirthDetailsRequests`, server times in widgets, the reread for builds before #745.

## When a phone has no key or a wrong one

A key problem stops sending and receiving, nothing else. No key code writes, moves or archives the journal. Unsent entries stay marked as not sent and
go up when the key is back.

| Case | Person sees | Can do |
|---|---|---|
| New or restored phone without the key | “Your log is encrypted, and its key isn’t on this iPhone yet. Scan a code from another iPhone in the log. With iCloud Keychain on, the key can also come by itself.” | Scan. Or wait: Settings › your name › iCloud › Passwords |
| No iPhone has the key anymore | Below that: “No other iPhone with this log? Then nobody can read it, and the key can’t be replaced.” | Start a new shared log with the entries on this iPhone. That first ends the old one (owner) or leaves it |
| Key gone while sharing | “This iPhone lost the key to your log. Scan a code from another iPhone in the log. Until then new entries stay here. Afterwards they’re sent.” | Scan. Goes on by itself if the synced copy arrives |
| Before the first unlock after a restart | Nothing | Nothing. Next unlock or save tries again |
| Code of another log, or a damaged one | “This code doesn’t fit. Show a new one on the other iPhone.” | Scan again. Invite not used, key not kept |
| Key can't be saved on this iPhone at Create or Join | “Couldn’t save the key on this iPhone. Sharing hasn’t started.” | Try again. Nothing was sent |
| One upload or line doesn't open | Settings: “1 save from the shared log can’t be read on this iPhone.” | Compare with the other iPhone. End sharing and share again merges everything |
| Written by a newer version | “Update Changelog to keep sharing. New entries stay on this iPhone until then.” | Update |
| New app scans an old code | “That iPhone has an older version of Changelog. Update it, then show a new code.” | Update there |
| Old app scans a new code | “This invite can’t be used. Ask your partner for a new code.” (exists). It refuses any text that isn't 32 characters on the phone, so nothing of the code is sent | Update here |
| Widget without key | What this phone knows. Totals hide if the log is newer | Open the app |
| Removed, left, ended | No change | No change |

Create says once, before anything leaves: “Only iPhones in this log can read it. A new iPhone gets the key from another iPhone in the log. If every iPhone with this log and every backup is gone, nobody can get it back.”

App text says “encrypted”, never “locked”: that reads like “blocked”.

## The switch

1. **Server adds** the new tables and functions, closed. Done, `20270102000000_encrypted_logs.sql`. No encrypted log could exist before step 2, so the old tables and functions need no rule for them.
2. **Switch: a small migration and the app.** Done: the app first, then [`20270103000000_encrypted_switch.sql`](../../supabase/migrations/20270103000000_encrypted_switch.sql). The migration ends every readable log exactly as End sharing does until then (`ended_at`, memberships off, recovery nonces retired, invites expired) and closes the old way in:
   old functions answer “no log” or refuse, `events`, `summary`, `birth_details` and names take no more writes. In the same step it opens the new functions. A phone without the new build doesn't share from then on.
   - Old versions say “Sharing ended. Entries stay on this iPhone.” They ask for their membership before every pass, so they send no entry anymore. Create and Join fail there: “Couldn’t set up sharing. Your entries are
     safe on this iPhone.” (Create still sends the typed name first; the server doesn't keep it.) They have no way to say “update”.
   - The new version waits until the new functions answer; before that it changes nothing. Then it runs the cleanup for an ended log once and says: “Shared logs are now encrypted, so only your iPhones can read them. Share yours again: one of you starts it, the other scans the code. All your entries are on this iPhone. The old copy on the server isn’t encrypted. It’s deleted after 30 days.”
     It keeps its membership in a new file, so going back to an older build finds no log and sends nothing.
   - One phone starts the log with all its entries, the others scan and choose Add. Same event IDs, so nothing doubles. Never uploaded entries go up too, running timers when they stop.
   - Decided by factory, 2027-01-01: two pull requests instead of one change, because the review can't show all of it at once. App first, then the server's migration, the step that can't be undone. Safe in between: the new app changes nothing until the server's new functions answer, and nobody shares a log right now (owner, from chat).
3. **New iPhones** get the key from any phone in the log, or from iCloud Keychain.
4. **Server deletes** the readable rows and everything that read them, 30 days after step 2: 2027-01-31 at the earliest if step 2 goes live on 2027-01-01, later if that slips ([#966](https://github.com/changelog-app/changelog/issues/966)).

**The 30 days.** Readable rows stay closed on the server: no app reads, changes or deletes them (Delete account does). Each phone has the full log, and what only one phone has arrives when it joins the new one. If something is still missing, it can be brought back from the rows until
day 30. Decided by factory: a waiting time instead of comparing phones and server first, because it needs nobody to check anything. Accepted: an entry whose only copy was on the server and that nobody misses for 30 days is gone. So is one that was only on a lost iPhone and never uploaded.

One small thing people can notice: an entry removed just before the switch can show again on a phone that hadn't heard of it. Remove it there once more.

The deletion needs one exception in `scripts/check-migrations.sh`, by file name. All other migrations stay add-only. The Free plan has
[no backups](https://supabase.com/docs/guides/platform/backups), so deleted is deleted.

Later formats: new version byte. Phones that don't know it ask for an update.

## What this can't protect against

Basis of the [privacy policy](../PRIVACY.md), the text people get:

> The people who run the server can see which accounts share a log, when each of you saves something, roughly how much at once, and your devices' push addresses. From the times they
> can guess when you are awake. They can't see what you saved, your names, or your baby's birth date and sex.
>
> They could delete your data, hold entries back, show an older widget or switch the server off. Your iPhones keep the full log. When you end sharing, the copy on the server is deleted.
>
> Anyone in your log can read and copy all of it, and change it. Someone you remove keeps what they already have. They get nothing new from us. If you want a new key as well, end sharing and share again.
>
> The code on the screen contains the key. Within ten minutes a stranger could join with a photo of it. After that the photo no longer lets anyone in, but the key in it stays valid. Together with a copy of the
> server's data it would open your log. So don't photograph the code or take a screenshot. If it happened, end sharing and share again.
>
> Whoever can unlock your iPhone or gets into your Apple Account can read your log. Your iPhone's own iCloud backup contains it too. Apple can read that backup unless you turn on Advanced Data Protection.
>
> You trust the app. It holds the key, so a manipulated version could give it away. The code is public.
>
> If every iPhone with the log and every backup is gone and iCloud Keychain was off, nobody can recover it. Neither can we.

## Rejected

- Key wrapped by a one-time secret and kept on the server for ten minutes. An old photo of the code would then be worthless. But the key would be on the server, and an operator
  could keep it.
- Recovery phrase or password. One more secret to lose, and people pick weak ones.
- Encrypting only the line, with kind and time readable. Tells nearly everything.
- Encryption in Postgres (Vault, pgsodium). The server has the key.
- Own row per event with hashed IDs. Rows per save still tell the kind.
- Readable and encrypted logs side by side for a while. Every old function would need a rule for encrypted logs.
- A box of its own for birth date and sex, with a counter. The server would see each change, and two phones at once need a second protocol.
- Author check on the phone. Needs the roster in every background pass and a path for refused entries.
- The phone sends its old caregiver ID. It could send someone else's.
- An “ended” encrypted log that stays on the server. Nobody can reach it, and it needs a state, a list and a second delete.
- [`HPKE`](https://developer.apple.com/documentation/cryptokit/hpke): nothing here is sent to a public key.

## Consequences
- Owner and Supabase can't read, repair or export an encrypted log. Support = “look on your iPhone”.
- Wrong access rule or stolen server access exposes boxes and the metadata above, no entries.
- Losing the key is a way to lose the server copy. Every phone still has the whole journal.
- A few more wakes: a pump or a note also reloads the other widgets.
- Between the server part of the switch and the new build on a phone, that phone doesn't share. Entries wait in its journal.
- Only real iPhones can show that the key arrives through iCloud Keychain, and what is left of it after signing out of iCloud, reinstalling or restoring. Pull requests name that; nothing waits for it.
- Android would use the code for a second phone: no iCloud Keychain there.
- Threat model, sync design, ADR 0002 and owner setup change with each step.
