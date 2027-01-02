# Two-caregiver sync: design

Status: decided 2026-12-15 (owner), amended 2026-12-20 for invites,
[2026-12-21 for sharing setup](https://github.com/changelog-app/changelog/issues/79#issuecomment-7905398900)
and 2026-12-23 for real entries ([#525](https://github.com/changelog-app/changelog/issues/525)).
Synthetic examples only ("Partner", "Caregiver 1"). Bundle ID
`com.kivarsha.changelog`. iOS 27 deployment target. Facts marked (doc) were
checked against official docs on 2026-12-15; sources at the end.

## 0. Decisions this design implements

| Topic | Owner decision |
|---|---|
| Backend | Supabase Free: Postgres + RLS, Realtime, Auth, Edge Functions. No card, no paid plan |
| Encryption | Only phones in a log can read it: one key per log, never on the server ([ADR 0028](decisions/0028-encrypted-shared-logs.md), §7.1). Readable logs ended with `20270103000000_encrypted_switch.sql`; their rows stay, closed, for 30 days. Sections on `events`, `summary`, `add_events`, `create_log`, `accept_invite` describe those rows and functions, which refuse or answer “no log” now |
| Quiet-week pause | Accepted (no keep-awake job) |
| Running timers | Stay on the device that started them. No pushed Live Activity on other devices (owner 2026-12-23, [#662](https://github.com/changelog-app/changelog/issues/662#issuecomment-8019061330)) |
| Server deploys | Automatic after merge to `main`; no reviewer gate; post-merge privacy scan stays |
| Invites | Sign in with Apple. A valid QR grants immediate access. An active member's other phone needs no code: signing in offers the log ([#883](https://github.com/changelog-app/changelog/issues/883#issuecomment-8203263547)). The same account keeps its caregiver identity. |
| Local entries at join | Show count and date range on each joining device. Add merges by ID; Archive keeps them on that device for export. |
| Start | Real entries on, no further practice round (owner 2026-12-23, [#525](https://github.com/changelog-app/changelog/issues/525)). Off on each device until someone turns it on there |
| Demo and practice | Demo mode has no sharing. Practice sharing is gone from the app (owner 2026-12-23, [#525](https://github.com/changelog-app/changelog/issues/525)) |
| Pumping | No timer since [#807](https://github.com/changelog-app/changelog/issues/807): a pump is one finished entry. `pumpStart`, `pumpStop` come from older versions only (`docs/design/pump-addendum.md`) |

## 1. Architecture

```
iPhone A  journal (source of truth) ──upload──▶ Supabase Postgres (events, RLS)
   ▲  Realtime (postgres_changes) ◀──────────────┤
   │                                             ├─ trigger → marks → pg_net → Edge Function `push`
iPhone B  journal (source of truth) ◀─ Realtime ─┘                         │
   ▲  background / widget pushes ◀── APNs (HTTP/2, ES256) ─────────────────┘
```

- Every phone keeps the full journal. The server is a relay and a replica, never
  the source of truth. "Saved" means saved on this iPhone (unchanged rule).
- Core stays framework-free. Supabase SDK lives in the App target only.
- Sync is off by default. A device shares only after Create or Join on it (section 15).

## 2. Event format v2

One JSON object per journal line. Same shape in the journal, backups (#234),
the `events.line` column and Realtime payloads. v1 lines stay readable.

```json
{"v":2,"id":"5f0c6a1e-2b7d-4c1a-9a51-0d9f1c2b3a40","type":"nursingStart","at":1767583560000,
 "by":"c1a2b3c4-0000-4000-8000-000000000001","hlc":[1767583560123,0],"side":"left"}
```

Common fields: `v` (2), `id` (UUID, lowercase), `type`, `at` (Unix ms, when it
happened, rounded to whole ms at creation), `by` (caregiver ID: random UUID per
person per log; `null` for legacy entries), `hlc` (`[wallMs, counter]`).
Local writes use `by: null` until sync assigns a caregiver. Journal stamps
`hlc` from its §3.2 clock on every local write. Decoding v2 preserves both
fields. `CareEvent ==` skips `hlc` (caller's copy predates the stamp); merge
compares it too.

| `type` | Extra fields |
|---|---|
| `bottle` | `amountValue?`, `amountUnit?` (`ml`, `floz`), `milk?` (`breast`, `formula`) |
| `nursingStart` | `side?` (`left`, `right`, `both`) |
| `nursingSwitch` | `start` (start ID), `side` |
| `nursingStop` | `start` |
| `pumpStart` | none |
| `pumpStop` | `start` |
| `pump` | finished pump: `at` = end, `durationSec?`, `amountValue?`, `amountUnit?` |
| `pumpAmount` | `stop` (stop ID or pump ID), `amountValue`, `amountUnit` |
| `stopUndone` | `stop` (nursing or pump stop ID) |
| `diaper` | `diaper` (`wet`, `dirty`, `mixed`) |
| `growth` | `measurement` with `weight?` (`value`, `unit: "grams"`), `length?` and `headCircumference?` (`value`, `unit: "centimeters"`) |
| `note` | `text` |
| `correction` | `entry` (entry ID), `replacement` (entry object or `null` = delete), `observed` (array of event IDs) |

Entry objects (`replacement`), entry ID = original event ID (sessions: start ID):
`{"kind":"bottle","at":..,"amountValue":..,"amountUnit":..,"milk":..}`,
`{"kind":"nursing","start":..,"end":..|null,"side":..}`,
`{"kind":"pump","start":..|null,"end":..|null,"durationSec":..,"amountValue":..,"amountUnit":..}`,
`{"kind":"diaper","at":..,"diaper":..}`,
`{"kind":"growth","at":..,"measurement":..}`,
`{"kind":"note","at":..,"text":..}`. Open pumps carry `start` and `end: null`;
finished pumps carry `start: null` and `end`. Legacy corrections have no
observations; they decode with `observed: []`.

Rules:

- Events are immutable. Compare decoded values, not bytes, across devices.
  Stored quantity and unit both count, including in correction replacements.
  Receiving a line does not convert it. The separate one-time local
  [growth upgrade](decisions/0002-storage.md#growth-and-notes) changes storage
  units, not event IDs, dates, caregiver IDs or clocks. If the
  converted line would exceed 4096 bytes or decode to a different event, keep
  the readable original.
- Keep valid unknown types, enum values and future versions verbatim. Skip
  them during replay. `Journal.skippedLineCount()` counts lines, not entries.
  For the [update notice](design/newer-entries-addendum.md), count distinct
  roots identified by known v2 schemas, including targets of unreadable
  edits. Omit deleted entries unless a correction could undo the deletion.
  If any identity is uncertain, say “Some entries”. Never infer a count
  from sync status. Unsupported lines outside the remote format stay local
  without blocking known entries. Malformed history still stops replay.
- A malformed complete line blocks reads and writes. Ignore the final fragment
  without a newline; truncate it on the next append.
- Maximum line length 4096 bytes, excluding the newline. This applies to
  complete v1 lines too. An oversized line blocks replay without changing the
  file. A new note or correction can exceed the byte limit even when its text
  fits the editor's character limit; the journal rejects it before writing.

### 2.1 Upgrade of existing history

At sync opt-in, rewrite the journal once with a staged atomic rewrite (verified
temp file, then `rename(2)` over the old file; same helper #234 needs). Not
`replaceItemAt`: Linux Foundation 6.2 renames the wrong way (6.4.2, CI's now, doesn't). v1 events become v2 with the
same `id` and `at`, `by: null`, `hlc: [at, 0]`. Identical v1 histories upgrade
identically. Legacy entries show without attribution.

`Journal.upgradeToV2()`: one actor call, no `await` between read and swap.
v2 and unknown lines stay verbatim; torn last line dropped. Corrupt middle
line or v2 line over 4096 bytes: throws, no rewrite. No v1 line: no-op, so
twice = once. Old file kept beside journal as protected copy
`v1-history-<ms>` for 7 days, then deleted on next open
([recorded choice B](https://github.com/changelog-app/changelog/issues/278#issuecomment-7751071769)).

## 3. Merge and conflict rules

### 3.1 Merge

`Journal.merge(_ lines: [String]) throws -> MergeResult`

- New IDs: append verbatim in one batch, one `synchronize`, read-back verify.
  No transition validation (remote events record what happened elsewhere).
- Known ID, semantically equal: skip. `hlc` counts, except for the same Huckleberry file imported on
  two phones: import ID (UUIDv8), no `by`, same time and payload, weights compared in grams. Each
  phone keeps its own line and clock ([#745](https://github.com/changelog-app/changelog/issues/745)).
  Imported in another time zone: other times, so a conflict.
- Known ID, different: keep local, count an integrity conflict, never overwrite.
  Same ID twice in one batch: first wins, later one is the conflict.
- Shared log: one read, one atomic verified write (§8). Never part of an entry.
- Accepted record: one physical line, ≤ 4096 bytes, replay-valid, `v == 2`,
  lowercase `id`, `hlc` = two non-negative ints. Else rejected, counted,
  never written. Unknown types kept verbatim; equality by parsed JSON value.
- Future `hlc` kept, quarantined (§3.2). Clock receives each accepted stamp,
  then checkpoints.
- `MergeResult`: `appended`, `unknownKept`, `duplicates`, `conflicts`,
  `rejected`; one bucket per input line.
- Sync state beside journal, journal protection, staged writes:
  `sync-state.json` (clock, conflict IDs: re-delivered line counts once),
  `confirmed-ids.json` (server-confirmed IDs; pending = journal IDs minus these).

### 3.2 HLC

- Local event: `w = max(lastW, nowMs)`; `c = lastC + 1` if `w == lastW`, else 0.
- Receive: `w = max(lastW, remoteW, nowMs)`; `c = max(lastC, remoteC) + 1` if
  `lastW == remoteW == w`; `lastC + 1` if only `lastW == w`; `remoteC + 1` if
  only `remoteW == w`; else 0. Persist both.
- `c` at most 2^31−1 (server column is `integer`). Full → next millisecond, `c = 0`, for local events and on receive.
- Order: `(w, c, id)`.
- Persisted in `sync-state.json`. On open: clock = max(persisted, newest
  non-quarantined stamp in journal), so a crash before the checkpoint never
  moves time back. Failed checkpoint after a verified write: save still true.
- Quarantine: remote `w` more than 24 h ahead of `nowMs` doesn't advance the
  local clock and doesn't win correction ordering until local time reaches it.

### 3.3 Projection

Pure function of the event set. Property test: every permutation of the same
events gives the same Timeline and Summary.
Cases: `fixtures/sync/*.json` (`events` = v2 lines; `expect` = timeline,
`openSessions`, `held`, `clamped`, `endedBy`). Core tests run every order up to
7 events, seeded shuffles above.

- Display order and recency use `at`; HLC never drives display.
- Sessions are grouped by start ID. Kinds: `nursing`, `pumping` (older versions only).
  - End = `max(start.at, earliest stop.at)`. If clamped, Timeline shows "Check
    this feed's times". Equal stops: attribute to lower HLC, then lower ID.
  - Nursing side: switches with `start.at <= switch.at <= end`; latest by `at`,
    tie by HLC then ID.
  - Stop, switch, correction, pump amount or stop undo whose target hasn't
    arrived: held, invisible, counted (`Timeline.heldCount`).
  - Stop before the start: kept, end clamped to the start (`Session.clamped`).
  - Concurrency: after an offline race, two nursing sessions can be open;
    Summary exposes `openSessions` (newest first). Today shows the
    newest in its slot and "Another nursing timer is running,
    started 3:04 AM by Partner" with its own Stop. Never auto-stop or merge.
- Corrections are snapshots plus what the editor had seen:
  - `observed` = IDs of that entry's raw events and corrections present on the
    editor's phone. About 90 fit one line. An entry with more events can't be edited or deleted:
    the save fails, nothing changes. Never shorten the list to fit or write an empty list.
    One exception: when an editor explicitly picks the stored side of a finished split feed,
    omit that feed's switch IDs. The closed replacement ignores these switches, so both old and
    new builds show one side. Keep all correction IDs so supersession and undo work as before.
  - Correction X supersedes Y if Y ∈ X.observed. Concurrent corrections: higher
    HLC wins, tie by ID. Quarantined HLC can't win (`Timeline(events:now:)`).
  - Replay always ends. What a correction had seen never includes itself, so each step looks at fewer
    corrections. An edit that lists itself never wins; a delete that lists itself still deletes.
    Limit per entry: 4096 + number of its corrections, in folds. Above it (only made-up histories, like many
    deletes that list each other), that entry goes by HLC order as if every correction had seen all earlier ones.
    The count doesn't depend on arrival order.
  - Legacy corrections (no `observed`) saw every earlier event of the entry by
    HLC order, so single-phone history keeps its old result. They always saw an imported feed's
    stop, whose HLC differs per phone (§3.1).
  - Raw stops and switches not in the winning correction's `observed` apply only
    if its replacement is still open. A deleted entry stays deleted; a set end is
    never reverted.
  - Finished nursing time edits keep the folded stretches when the replacement keeps
    the stored side. Only the outer times move. The stored side is still the last
    recorded side, not the side shown for a folded split.
  - Undo of a delete, and "Undo stop" (pump addendum section 4), are corrections
    that observe what they reverse. Undo stop = replacement with `end: null`,
    same start ID.
  - Delete wins ([recorded choice A](https://github.com/changelog-app/changelog/issues/279#issuecomment-7751070179)): concurrent edits (any HLC) and later
    ordinary edits never revive it. Undo = correction that observes the delete
    and restores exactly the value it removed. Local validator rejects any other
    edit of a deleted entry.
  - Undo of an edit = correction with the value before it (#882). For nursing, `observed` leaves out the one edit
    it reverses: Undo wins by HLC, and the switches the edit had seen count again, so a replaced split comes back.
    No format change; older builds replay it the same. Undo of an old pound or inch value writes grams and centimeters.
- #240 validation (end before start, future, overlap) applies to local edits only.
  Overlap is per kind: nursing may overlap pumping.
- Pumps are not feeds: excluded from "last feed", the estimate and widgets.
- Shared log holds finished entries only, so another phone's timer never shows as running.
  An arriving entry that would (its stop conflicts, or an old start has none) waits in the
  checkpoint and in "Held events". Retried with every later read. Unfinished pumps wait too, never converted here:
  only the phone that started one finishes it, at its start, when it updates (#807). That entry then uploads.
- A timer running here wins over what arrives. Partner edited or stopped its earlier version:
  the same atomic write reopens it with this phone's values. Too many events for that correction
  to fit: only that entry's arriving lines wait in the checkpoint until the timer stops here. Partner deleted it: deletion
  stays (choice A above); the timer goes on as a new entry with the original start, side
  and switches. Stop saves that one. New entry = new Live Activity: starts at once in the
  foreground, else when the app next opens.

### 3.4 Local actions against merged state

- `append` validates against the projection by session ID
  (`openSessions.contains(startID)`), not against file order. It returns
  `AppendOutcome`: `.saved`, or `.alreadyStopped(by:at:)` when the session already
  ended (nothing written). Unknown, deleted or wrong-kind start ID: throws.
  Check and write share one actor turn with every other write, merge included.
- Stop or Switch on a session another phone already ended writes nothing and
  shows "Already stopped by Partner at 3:10 AM" with no success haptic (pump
  addendum section 4). Same when a retried stop finds the session closed.
- Start is offered per kind only when no session of that kind is open.

### 3.5 Clock skew

At each successful upload compare the response's server time with the local
clock when the response arrives. Two consecutive gaps over 120 s show "This
iPhone’s clock may be off. Check Date & Time in Settings." on the Sync status page. Remote `at` up to
60 s ahead shows "just now"; never negative ages.

### 3.6 Worked example

Caregiver 1 starts nursing S at 3:06. Partner stops S at 3:20. Caregiver 1,
offline, stops S at 3:21. After sync: "ended 3:20 AM by Partner" on Caregiver
1's phone and "by you" on Partner's; the 3:21 stop stays, unused. Caregiver 1,
offline, had also edited S to start at 3:00 (`observed` = [S]): the stop isn't
observed and the replacement is open, so the stop applies: 3:00 to 3:20.

### 3.7 Birth date and sex
<a id="birth-date-and-sex"></a>

One row per log, not entries ([#884](https://github.com/changelog-app/changelog/issues/884)): older builds would count an unknown entry as unreadable and stop
exporting. They ignore the row.

What each side keeps, per field:

| Where | What | Ends when |
|---|---|---|
| Phone, `own` | Last change made while sharing nothing | User changes it, or sharing stops |
| Phone, `row` | Log's last answer | Newer answer |
| Phone, `waiting` | One change not decided yet: ID, value or removed, `(wall, counter)`, `seen`, `agreed` | Log answered to this very change, a newer change here replaced it, or sharing stops. From “include” also: answer changed to no or sign-out before joining, or the phone read another `revision` than `agreed` |
| Server, row | Last change taken, `revision` | Newer change taken |
| Server, `decided` | ID of every change decided about, plus all in its `seen` | Log deleted |

- `seen`: the change this phone showed when the user made the new one. If that one still waited, also its `seen`.
- Settings show `waiting`, else `row`. A phone sends the same change until answered, so lost requests and lost
  replies need no case of their own.
- Server decides about each change once. ID in `decided` → no effect, whatever arrived since.
- `seen` holds the log's current change → taken, clocks don't matter. Else neither knew of the other: removal wins
  over value, later `(wall, counter, id)` wins of two values, first of two removals stays. Server caps `wall` at its own clock.
- Create and Add ask first, only if this phone has a value and the log has none. “Include” makes waiting changes
  for exactly the shown values, with `agreed` = the log's revision at the question. Values or row changed before the
  answer → asked again. Nothing leaves before joining has finished. A retry and the step before `finishJoin` read the
  row again and compare both: changed → nothing sent, asked again; both values removed → answer dropped. `finishJoin`
  itself refuses changed values. After joining, every pass reads before it sends: other revision → the included values
  stay here, the log's details show. Changed between that read and the request → the server doesn't take them. A later
  change in Settings carries no `agreed`: the drawer says that everyone sees it. Archive, resume and a silent return
  send nothing.
- Skipped or not asked: this phone's own values stay here, hidden while it shares. They come back when
  sharing stops, unless the log ever had details.
- Changes wait in `birth-details.json`, bound to account, log and enrollment, and go out at the end of a sync pass,
  after entries. A failure there never holds entries back, a request that hangs holds the next pass 15 s at most. A later
  pass tries again.
- Sharing stops (sign-out, Leave, End, removal): what Settings showed, removals too, replaces this phone's own. A change
  still waiting then stays on this phone. Erase removes both.
- Same rules in `put_birth_details` and `BirthDetailsServer`: tests and QA today, every phone in an encrypted log
  ([§7.1](#71-encrypted-logs)). `BirthDetailsSequenceTests` plays every
  short and many long sequences of two phones against the latter: lost, late and repeated messages, relaunch, fast clock,
  leaving and joining again. It judges what is sent, taken, shown and kept in the file.

## 4. Attribution

`by` = caregiver ID from `members.caregiver_id`. "by you" when equal to this
phone's caregiver ID; else that member's `display_name` if in the log now. Anyone else,
and legacy `null`: no name. An entry can come from an earlier log, an own one included:
never guess. Never rewrite a stored line to change its author. "By" means who logged it.

## 5. Deletion semantics

- Join: scan, sign in with Apple, then enter a name or confirm “Join as (name)”
  for an existing account in this log. Show the journal, visible entry count
  and date range. Every joining device chooses, even at zero or on a second
  owner device. Require a completed receipt for this enrollment before upload.
  Continue resumes the saved choice. Recheck count and dates before the first
  receipt and until Archive moves the file. Ask again on change.
  Add merges by event ID. Archive keeps a copy for export on this iPhone,
  outside the timeline and upload source. Either way the shared log is this
  phone's log from then on.
  Hide empty archives from export. Later entries stay in the timeline.
- Return by Apple sign-in ([#883](https://github.com/changelog-app/changelog/issues/883#issuecomment-8203263547)), no code: `CaregiverFlow+Return` looks
  up the account's active logs when the known-phone check finds none, on foreground and
  every 5 minutes. A failed lookup shows nothing. One tap saves a pending return (account,
  log, join ID once known), registers the phone, loads all lines and compares.
  Nothing missing from the log → no question, sync starts. Else Add or Archive, counting only what
  the log lacks. The answer covers that exact set of entry IDs, not their number:
  compared again before the merge, asked again on change. The membership file appears only when finished.
  Interrupted: journal untouched. An accepted return retries every 10 s while the app is
  open, on foreground and launch. A return not registered yet goes on after relaunch while the server says the
  account is in the log. Not in it, refused or another join ID: drop it, look up again.
  Key missing: no registration, no network timer. Visible page looks in this phone's Keychain every 5 s, also on foreground and launch
  (`CaregiverFlow+Key`). Or a scanned code brings the key: of the log the scan was opened for, nothing else.
- No iPhone has the key ([ADR 0028](decisions/0028-encrypted-shared-logs.md)): `CaregiverFlow+GiveUp` asks for the role, then
  checks account, log, role and Keychain again right before deleting (owner) or leaving (partner) by log ID. Only status "not in
  it" counts as done. No intent on disk: a relaunch never deletes, it shows what the server has.
  Sign-out, account deletion and account change cancel it and wait. Joining by code
  keeps its count, its question at zero entries and its manual Continue.
- Archive never moves a running timer or anything it depends on: start, switches, stops,
  undos, corrections. The count leaves it out: it's logged once stopped, and uploads then
  after either answer. Every other entry moves whole. A retry after a crash moves what the first run
  chose, with edits made since; newer entries stay.
- An answer covers one unbroken stretch: this account, this log, this caregiver ID, until sharing stops on this
  phone (sign-out, Leave, End, removal, another account or log). Stopping deletes the receipt
  and keeps `stopped-<account>-<log>.json`: the choice, IDs removed before sharing, and the
  event IDs on the phone. Back to the same log (sign-in, rejoin, cold start, push):
  nothing new since → resume, no question. Logged and removed meanwhile: stays local, undo included.
  Anything else logged, changed or merged from another log
  → same Add or Archive screen, counting only entries the log lacks or has in another version. Nothing uploads
  until answered. Relaunch, outage or a killed app never asks. Every request directly follows a disk
  operation that rechecks the receipt.
- One answer at a time, in `join-<caregiver ID>.json`, with the log inside. An account can keep its caregiver ID
  across logs, so account, log and caregiver ID all count. Another log: asked for itself, whatever was answered before;
  starting it ends the earlier stretch, finished or not. A sync still running for the earlier log is refused. An open
  Leave, End or Remove question counts only for the log it was asked about.
- Create and Add: keep entries removed before sharing local, including their
  corrections and later undo ([#524 choice A](https://github.com/changelog-app/changelog/issues/524#issuecomment-7973166569)).
  Store excluded IDs with the receipt, not the disposable checkpoint. They outlive it.
- Unreadable local entries stay out of the join count and upload. Once an update
  can read them, share eligible entries without asking again
  ([#656 choice A](https://github.com/changelog-app/changelog/issues/656#issuecomment-8049664845)).
  The removed-entry exclusion still applies.
- Create and Add take every other finished entry, including ones other people logged in an
  earlier shared log, notes included. Say so before Create, and before Add when there is an
  entry to add. "May": several accounts can use one phone, and old entries can lack an author.
  Never upload: archived entries, practice samples, entries removed before sharing or before
  they were ever sent.
  Both phones may bring the same old entries, imported ones too: same IDs, stored once, no conflict.
- Builds before #745 took such imports for conflicts. After the update the phone checks once (§8):
  edits and deletions that got stuck go up without asking, notes included
  ([choice A](https://github.com/changelog-app/changelog/issues/745#issuecomment-8090265459)), and the
  joined page shows only the conflicts left. Coming back to a log could also list a removal made while
  sharing as one made before. It goes up if this enrollment made every removal of that entry. Otherwise
  nobody can tell the two apart: it stays private, and the partner still sees the entry.
  Only for a log this phone shared before. In a new one a removal under the same caregiver ID is from an earlier log:
  joining writes `clashes` at once, so the check never runs there.
- Delete one shared entry: correction with `replacement: null`. Payload remains in
  journals, device backups and the server (`events` is append-only).
- Leave (non-owner) or remove a caregiver (owner): delete the non-owner’s
  membership. This deletes all their recovery nonces and `devices` for that
  log, including each device's `activity_tokens`. Each iPhone keeps its local entries. The owner
  keeps the shared log. If another device rejoins first, the old phone checks
  its own roster ID after nonce recovery misses. A different join ID ends only
  the old local enrollment. After Leave or Remove, only a new invite brings the log back.
- Owner Off ([S4 B](https://github.com/changelog-app/changelog/issues/79#issuecomment-7905398900)):
  confirm End sharing. Stop future sync for everyone. Keep the server log
  and all local copies. Call `end_sharing` (§7), never Delete.
- Delete shared log (owner): deletes the log row (cascades). Other phones show
  "Sharing ended. Entries stay on this iPhone." Any caregiver can start a new log
  from their copy.
- Delete account: section 11.
- Practice sharing (gone 2026-12-24): that device opens as not sharing and shows its
  own entries. Its practice journal stays on the phone, unread and never uploaded, until
  Erase. The owner deletes the leftover log under Caregivers › Manage sharing. An active
  shared log never appears there.

### Erase this iPhone

Keep the server log, account, membership, other iPhones and earlier backups intact.

1. Block erase during unfinished account deletion. Before cleanup, record the phase
   and device and account IDs needed for removal. Exclude this record from backups.
   Block binding saves, widget key creation and token uploads. Stop sync and drain writes.
2. Allow 5 seconds total for the device queue, token refresh and this device's
   `DELETE`. Success, even with zero rows, means `removed`. No registration means
   `notRegistered`. Offline, timeout or server error means `unconfirmed`. Continue
   in all three cases without waiting for cancelled work.
3. Block session writes before logout. Limit the network wait to another 5 seconds.
   Clear local credentials, including the shared Keychain widget key and this iPhone's copies of log keys
   ([ADR 0028](decisions/0028-encrypted-shared-logs.md)). Log keys in iCloud Keychain stay: deleting
   one there deletes it on every device. The check doesn't look at them. Verify
   credentials are absent before clearing stores and again afterward.
4. End local and legacy practice Live Activities. Clear journals (including practice, archives and upgrade copies),
   sync state and widget data. Verify stores, binding, `PendingDeviceRevocation`
   and staged `WidgetRegistration` are gone. Reset [settings](ARCHITECTURE.md#first-run) to their start.
   Save that page 1 comes next, for `unconfirmed` with the warning (outcome and role, no IDs). A log reopened
   empty can't hide it. Delete the erase record last and
   verify its absence. Only then report success. Keep no IDs for automatic retry.
5. Open the [first run](design/first-run-addendum.md). For `unconfirmed`, first
   [warn by role](design/settings-addendum.md#erase-this-iphone)
   that device removal was not confirmed. The warning stays until OK, also after relaunch. Keep the steps to stop sharing.
   The [finished-entry policy](decisions/0017-two-caregiver-sync-supabase.md#amendment-finished-entries-only-2026-12-23)
   does not allow remote timer starts. A signed-out background wake only ends unmatched timers.

On relaunch, a present or unreadable erase record blocks sync, push registration,
widget publication and sign-in. Allow local logging, but only dismiss timers
without a matching open local session. Do not start Live Activities or update them
from the journal; Switch side still confirms on its card. Show the failure in Data.
Never resume automatically. Confirm again, retry device removal and repeat the
warning if removal remains unconfirmed.

## 6. Schema (Postgres, `public`)

Migrations in `supabase/migrations/`, additive only (section 14).

```sql
create table logs (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users on delete cascade,
  practice boolean not null default false,
  ended_at timestamptz,
  created_at timestamptz not null default now()
);
create table members (
  log_id uuid references logs on delete cascade,
  user_id uuid references auth.users on delete cascade,
  caregiver_id uuid not null,
  display_name text not null check (length(display_name) between 1 and 40),
  role text not null check (role in ('owner','member')),
  status text not null check (status in ('pending','active')),
  created_at timestamptz not null default now(),
  primary key (log_id, user_id),
  unique (log_id, caregiver_id)
);
create table invites (
  id uuid primary key default gen_random_uuid(),
  log_id uuid not null references logs on delete cascade,
  code_hash bytea not null unique,
  expires_at timestamptz not null,
  consumed_by uuid references auth.users on delete cascade
);
create table events (
  log_id uuid references logs on delete cascade,
  id uuid,
  line text not null check (octet_length(line) <= 4096),
  type text not null, at_ms bigint not null, by_caregiver uuid,
  hlc_w bigint not null, hlc_c int not null,
  created_by uuid not null default auth.uid(),
  created_at timestamptz not null default now(),
  primary key (log_id, id)
);
create index events_log_created on events (log_id, created_at);
create table devices (
  id uuid primary key,                 -- random install ID
  log_id uuid not null,
  user_id uuid not null,
  apns_token text, pts_token text, widget_token text,
  widget_key_hash bytea unique check (octet_length(widget_key_hash) = 32),
  last_bg_push_at timestamptz, previous_bg_push_at timestamptz,
  bg_dirty boolean not null default false,
  last_widget_push_at timestamptz, widget_dirty boolean not null default false,
  widget_source_at timestamptz,       -- unused since 2026-12-24
  updated_at timestamptz not null default now(),
  foreign key (log_id, user_id) references members on delete cascade
);
create table activity_tokens (
  device_id uuid references devices on delete cascade,
  session_id uuid, token text not null,
  primary key (device_id, session_id)
);
create table summary (
  log_id uuid primary key references logs on delete cascade,
  last_feed_at_ms bigint, last_diaper_at_ms bigint,
  nursing_since_ms bigint, nursing_by uuid,
  hlc_w bigint not null, hlc_c int not null,
  updated_at timestamptz not null default now(),
  content jsonb,                       -- what a widget shows (§9.4)
  content_through timestamptz          -- `created_at` of the newest entry it covers
);
create table birth_details (
  log_id uuid primary key references logs on delete cascade,
  revision bigint not null,            -- +1 per request that changed a field
  birth_date date, birth_date_id uuid, birth_date_wall bigint, birth_date_counter bigint,
  sex text, sex_id uuid, sex_wall bigint, sex_counter bigint,
  decided uuid[] not null              -- change IDs that no longer count (§3.7)
);
-- function-only tables (RLS on, no client policies)
create table membership_private.stored (
  user_id uuid primary key references auth.users on delete cascade,
  rows bigint not null, bytes bigint not null  -- written by this account, still stored (§12)
);
-- encrypted logs, closed until the switch (§7.1). A box: version 1, then bytes only the log's key opens
alter table logs add key_check bytea;     -- 32 bytes. Set = encrypted: no practice, never ended
alter table members add name_box bytea;   -- 285 bytes. With it display_name is '-'
create table uploads (
  log_id uuid references logs on delete cascade, id uuid,
  box bytea not null,                     -- 2077, 8221, 32797, 131101 or 524317 bytes
  created_by uuid not null, created_at timestamptz not null,
  primary key (log_id, id), unique (log_id, created_at)
);
create table widget_boxes (
  log_id uuid primary key, box bytea not null,  -- 8221 bytes
  through uuid not null,                  -- newest upload it covers
  created_by uuid not null,               -- who stored the log's first one: it counts for them
  foreign key (log_id, through) references uploads on delete cascade
);
create table membership_private.caregivers (
  user_id uuid primary key references auth.users on delete cascade, caregiver_id uuid not null unique
);
create table push_jobs (
  event_id uuid primary key, log_id uuid not null references logs on delete cascade,
  source_event_id uuid, unique (log_id, source_event_id),
  state text not null default 'pending', attempts int not null default 0,
  planned boolean not null default false, lease uuid, lease_until timestamptz,
  created_at timestamptz not null default now()
);
create table push_deliveries (
  id bigserial primary key, event_id uuid not null references push_jobs on delete cascade,
  device_id uuid references devices on delete cascade,
  kind text not null check (kind in ('background','widget','la_start','la_update','la_end','channel_create','channel_delete')),
  state text not null default 'pending', attempts int not null default 0,
  recipient uuid, token_hash bytea, claim_lease uuid,
  last_status int, last_reason text,
  created_at timestamptz not null default now(), sent_at timestamptz,
  unique (event_id, device_id, kind)
);
create table la_sessions (
  log_id uuid references logs on delete cascade, start_id uuid,
  channel_id text, state text not null check (state in ('open','ended')),
  started_at_ms bigint not null, started_by uuid,
  created_at timestamptz not null default now(), ended_at timestamptz,
  channel_deleted_at timestamptz,
  primary key (log_id, start_id)
);
create table apns_token_cache (id int primary key check (id = 1), jwt text not null, issued_at timestamptz not null);
```

Clients insert only `log_id` and `line`. The server sets `created_by` and `created_at`.
Arrival order = commit order: the trigger takes a per-log advisory lock until commit, then
sets `created_at` to the clock, always later than the log's newest row. A late commit can't
land behind a cursor. Rows of one upload keep their order. One request, one log (`22023`).
The app names its device in the `x-device-id` request header, read only during the
request (§9.2). Missing or malformed: nothing is skipped, nothing fails.
`events` BEFORE INSERT trigger (`security definer`): parse `line::jsonb`; require
`v = 2`, `id` and `type` present; set `id`, `type`, `at_ms`, `by_caregiver`,
`hlc_w`, `hlc_c` from it; require an active membership of `log_id`, checked again after
the lock. Practice logs: `by` = the caller's `caregiver_id`. Real logs also accept `by: null`
and an ID nobody in the log has now (an earlier log). Reject another current
member's ID on a new line (`23514`): nobody logs under the other person's name. Same line stored
already: no-op. Different line, same ID: `23505`. Keep `created_by = auth.uid()`.
Real entries older than 24 hours enqueue no push. No UPDATE or DELETE on `events` for clients.

## 7. Row-level security

RLS enabled on every table. Helper `is_member(log uuid) returns boolean`
(`security definer`, `stable`): caller has an `active` row in `members`.

| Table | Select | Insert | Update | Delete |
|---|---|---|---|---|
| `logs` | `is_member(id)` or owner | via RPC only | `end_sharing` only | owner |
| `members` | `is_member(log_id)` or own row | via RPC only | own `display_name` (column grant) | non-owner row: self or log owner |
| `invites` | none | via RPC only | none | none |
| `events` | `is_member(log_id)` | `is_member(log_id)` and `created_by = auth.uid()` | none | none |
| `devices` | own rows | own rows, `is_member(log_id)` | own APNs, push-to-start and widget tokens | own rows |
| `activity_tokens` | own (via device) | own | own | own |
| `summary` | `is_member(log_id)` | via RPC `put_summary` | via RPC | none |
| `birth_details` | `is_member(log_id)` | via RPC `put_birth_details` | via RPC | none |
| `push_*`, `la_sessions`, `apns_token_cache` | none | none | none | none |

RPCs (`security definer`, `search_path = ''`, check `auth.uid()`):

- `create_log(display_name, caregiver_id, practice bool) returns uuid`: log +
  owner membership (`active`). For create and accept, the `caregiver_id`
  argument is a private recovery nonce scoped to this project and account.
  The server assigns a separate random caregiver ID for public attribution.
- `create_invite(log_id, practice)` returns `code` and `expires_at` to the owner.
  Store only `sha256(code)` and the ten-minute expiry. The in-person QR holds
  only the random 128-bit code.
- `invite_member_name(code, practice)`: require Sign in with Apple. Return only
  the caller's name for a valid invite to a log they already belong to.
  Otherwise return null. Never consume the code.
- `accept_invite(code, display_name, caregiver_id, practice) returns uuid`:
  require Sign in with Apple. Lock the invite. Reject unknown, expired, used
  or wrong-practice codes (`22023`). Insert new members as `active`; require
  1–40 characters after trimming (`22004`). Existing members and owners keep
  their role, name and caregiver ID. Ignore the supplied name for them.
  Register the device nonce and consume the invite in one transaction,
  even for an owner self-scan. A failed transaction never consumes an invite.
- `account_logs(practice)`: require Sign in with Apple. Return the caller's active logs that
  haven't ended: log ID, join ID, start date, other active members' names. `was_in_log`: the
  caller used a code for a log still on the server, or belongs to an ended one. Nothing new
  is stored; a deleted log leaves no proof.
- `return_to_log(log_id, device_nonce, practice)`: require Sign in with Apple. Lock the log,
  then the membership; it must be active. Add the nonce, return the unchanged join ID.
  Safe to repeat. Removed, ended, foreign and invented logs, and a nonce of another log: `22023`.
- `members_on_several_devices(log_id, practice)`: active members only. Accounts with two or
  more registered devices with a push token in this log. A best guess: an erased phone counts
  until Apple reports its token gone, a phone without a token is missed.
- `membership_private.device_recovery` supports multiple nonces per membership.
  Backfill from `membership_private.recovery` and mirror new log creation.
  Reusing a nonce for the same log with a fresh invite succeeds.
  A different log for the same account
  and practice flag conflicts (`22023`).
- `membership_status(log_id, practice)` returns the caller's status without
  granting pending members access to journal lines.
- After an interrupted create or accept, recover only the caller's membership
  for this nonce and practice flag. Consent follows §5.
- Migration activates existing `pending` rows. Keep `approve_member` for old
  clients; already active memberships return `22023`. Unexpected `pending`
  allows refresh only, never Add/Archive or uploads.
- `log_roster(log_id, practice)` requires active membership in the matching log.
  Return active accounts with display name, role and join ID, owner first. Entries and direct
  reads show these IDs already; a phone needs them to name current members (§4). Only the
  owner can remove. Remove matches the displayed enrollment.
  Keep names in memory only. Direct table reads stay unchanged
  ([choice B](https://github.com/changelog-app/changelog/issues/517#issuecomment-7906722967)).
- `put_summary(log_id, fields, hlc_w, hlc_c)`: member; writes only if
  `(hlc_w, hlc_c)` is greater than stored, or `fields` has widget content that covers the
  log's newest entry. Never replaces a row whose content covers as much or more (§9.4).
- `add_events(log_id, lines, seen, fields, hlc_w, hlc_c)`: member; inserts the lines under the
  same rules, policies and error codes as a table insert, then calls `put_summary` if nobody
  else's entry is newer than `seen`. One transaction. Returns whether that worked; if not, the
  entries are stored and the phone publishes with `put_summary` after catching up.
- `read_widget(key_hash)`: service role only. The four times and `content` for an active member's
  own device on a log that hasn't ended.
- `register_widget_key(device_id, key_hash)`: own device.
- `put_birth_details(log_id, changes)`: active members of a log that hasn't ended. Decides about each field by the
  rules in §3.7, answers with the row as stored.

Leave, removal and log deletion use table DELETE policies, not RPCs
([owner choice A](https://github.com/changelog-app/changelog/issues/282#issuecomment-7751066215)).
Keep [explicit owner deletion](https://github.com/changelog-app/changelog/issues/286#issuecomment-7751063411)
separate from [Owner Off (#79 S4 B)](https://github.com/changelog-app/changelog/issues/79#issuecomment-7905398900).

Removing a member, not leaving, expires the log's unused invites (trigger `end_codes`).

`end_sharing(log_id, practice)` locks the matching owner's log or fails with `42501`.
It sets `ended_at`, expires unused invites and marks every membership `pending`,
including the owner's. The status constraint allows only `active` and `pending`.
On ended logs, `membership_status` returns `removed` for everyone. No event or
summary access, widget reads or push eligibility. Retry after a lost reply:
the RPC returns the original `ended_at`. `removed` alone cannot confirm end.

End is final. Invite creation, preview, redemption and legacy approval lock
the log and reject ended logs. Retire both recovery bindings so the same
journal can start or join a new log without restoring the old membership.
The owner can still select the log row for `DELETE ... RETURNING`.
Keep the log and events until the owner deletes the log or their account
([#518 choice A](https://github.com/changelog-app/changelog/issues/518#issuecomment-7906721756)).

### 7.1 Encrypted logs

In the database since `20270102000000_encrypted_logs.sql`, open since `20270103000000_encrypted_switch.sql`, the only way to
share ([ADR 0028](decisions/0028-encrypted-shared-logs.md#the-switch)).
Contract for the app: the functions here, field by field with every refusal in
[`encrypted_log.json`](../supabase/tests/examples/encrypted_log.json). Its database and function tests compare each
example with the real answer; the app's tests read the same file. Answers are JSON, bytes are `\x` + hex, both ways.
Box sizes in bytes: upload 2077, 8221, 32797, 131101, 524317; name 285; widget 8221.

| Function | Answer |
|---|---|
| `start_log(log_id, key_check, name_box, device_nonce)` | A log |
| `join_log(code, name_box, device_nonce)` | A log |
| `my_logs()` | List of logs, newest first |
| `my_log_by_nonce(device_nonce)` | A log or `null` |
| `look_at_invite(code)` | `log_id`, `key_check`, `name_box`: own one if already in the log, else `null` |
| `log_status(log_id)` | `log_id`, `status`: `owner`, `active`, `removed` |
| `log_people(log_id)` | `log_id`, `people`: `user_id`, `caregiver_id`, `role` (`owner`, `member`), `name_box`. Owner first, then by join date |
| `add_upload(log_id, id, box, seen, widget_box)` | `log_id`, `id`, `upload`: `stored`, `there`; `widget_box`: `taken`, `not_taken` |
| `put_widget_box(log_id, through, box)` | `log_id`, `widget_box`: `taken`, `covered`, `behind` |
| `GET uploads` | `log_id`, `id`, `box`, `created_at`. No other column is readable |
| `widget-summary?v=2` | `upload_id`, `uploaded_at_ms`, `box`; each can be `null`. 401: no phone in an encrypted log has this key. Any other status: no answer. Both without a body |

A log = `log_id`, `key_check`, `caregiver_id` (own), `started_at_ms`, `others`: `user_id` and `name_box` of the other
people.

These requests stay as they are for readable logs, with `practice` false:

| Request | Answer |
|---|---|
| `DELETE logs?id=eq.<log>&select=id` | End sharing. The row, or an empty list: not there, or not the owner |
| `DELETE members?…&select=user_id,caregiver_id` | Leave, Remove. The same way |
| `create_invite(log_id, practice)` | `code`: 32 hex characters, `expires_at` |
| `return_to_log(log_id, device_nonce, practice)` | Own caregiver ID as a string. `22023`: not in the log, or the nonce belongs to another |
| `members_on_several_devices(log_id, practice)` | List of account IDs |
| Device registration | None. `42501` unless the caregiver ID is the current one |

Refusals: go by `code` in the body, not by the HTTP status or the message. Before the switch the message is Postgres' own.

| Code | Means | Try again |
|---|---|---|
| `42501` | No Apple account, not active in this encrypted log, or before the switch | After asking `log_status`, a pass `my_log_by_nonce` |
| `22023` | Code unknown, used, expired or of a readable log | With a new code. A lost answer may have used it: `my_log_by_nonce` |
| `23505` | Log ID or phone nonce belongs to another log | Look up first |
| `23514` | Not a box of version 1, wrong size, key check not 32 bytes | Never |
| `22004` | ID or nonce missing | Never |
| `54000` | Account at a limit (§12) | Slower |

- **Order.** `add_upload` and `put_widget_box` lock log row, own member row, then a queue per log, and check
  membership again. `created_at` = clock, at least 1 µs after the newest. So `(log_id, created_at)` is unique, only
  grows, and nothing commits behind a row already read. Who waits for a deletion or for their own removal
  holds up nobody. No upload waits for a phone that registers.
- **Same ID again:** nothing stored, nobody marked, widget box not taken, whatever is in the request.
- **Widget box:** taken only if `seen` is the upload right before this one, null for the first, and not if the account
  has room for the upload but not for the log's first box. `behind` before
  `covered`: `through` must be the newest upload.
- **Marks:** each stored upload one for phones, each widget box taken one for widgets. No age, no content (§9.2).
- **Join** locks log row, own member row, account, code. A removal takes the member, then the log's codes. Code and nonce
  are used only if everything worked.
- **Caregiver ID:** ADR 0028, "Who logged it, after sharing again". The account's row is the lock: started and joined at
  once still gives one ID.
- **Start** again with the same ID, account, key check and nonce → the log it started, with who is in it by now. A late
  start of a second log on the same phone → `23505`.
- A readable log that has ended counts as one of the 50 an account may own until its rows go, 30 days after the switch.
- **After the switch** older apps get answers they know: `membership_for_caregiver` no row, `membership_status`
  `removed`, `account_logs` no log. What writes is refused with `42501`. A request that was waiting meanwhile meets
  a trigger that refuses it. Readable rows stay, out of reach for everyone but Delete account.

App side: in use. Before the switch the server refuses every call, and the app changes nothing.

- **Requests** (`EncryptedLogRequests`): one account each. Account and unfinished erase checked before and after. No
  retry by itself. Answer about another log or in an unknown form → failure, never success. Sealing and opening take
  only a key that fits the log's `key_check`.
- **Sending** (`PackedUploads`): whole entries, at most 100 lines and 512 KiB per upload, a longer entry alone. Handed
  back with the reason: refused line, too large, no attempt left. Attempt 0 to 3 = the first whose ID isn't among the
  uploads this phone saw and couldn't open.
- **Reading** (`uploads(after:with:)`): newest row without its box, then pages of 50 up to it. All or an error. Page empty
  too early, wrong order, row twice → error. Newer box version → rows before it, and that it stopped.
- **Start, Join, Take the key, End** (`LogMembership`): no step saved. Each run first asks the server, by recovery nonce
  or `log_status`, so it can stop anywhere and run again. Key saved and read back before a membership starts.
- **Birth date, sex** (`BirthDetailsLine`): one line per change, decided in upload order with the upload's server time as
  clock cap. Decided IDs stay in `birth-details.json`. Date after the upload's UTC day + 1 or unknown sex: decided,
  no effect. “Include” judged only at the end of the log.
- **Widget** (`WidgetLogRequest`, `WidgetSnapshot.showing`): `v=2`, 5 s, no redirect. Box opened with the widget value
  from the widget's Keychain item. Extension has no code that gets the log's key.
- **Tests**: `PretendLogServer`, debug builds only, gives the example answers. Loses answers, stores late, goes offline.

## 8. Realtime and transport

- Publication: `events` and `birth_details` in `supabase_realtime`, inserts and updates only. A deleted log
  shows as `removed` at the next membership check.
- Subscribe `postgres_changes` INSERT on `public.events` and any change of `public.birth_details` (inserts and
  updates arrive), filter `log_id=eq.<log>`; RLS applies (doc). A change is only a doorbell: it starts a catch-up
  and its payload is ignored. Realtime has no replay; catch up on subscribe, foreground and reconnect too.
- No live connection while the app is open: start a catch-up every 10 s, also after a failed one, so
  entries still come in. Reconnect after 1 s, doubling to 60 s, from 1 s again once it was connected. A
  drop starts one catch-up at once, a failed attempt none. A lost live connection alone is no sync
  failure ([#744](https://github.com/changelog-app/changelog/issues/744)).
- One reader for join, catch-up and background push. Take the log's newest `(created_at, id)`
  once. Read up to it in pages of 500 in that order, starting after the durable cursor.
  Then one verified atomic merge, then move the cursor. Interrupted: nothing saved, start over.
- Upload finished entries only. A running timer stays on the phone that started it: no
  sync status, not counted as waiting. Stopped: the whole session uploads. An undone stop
  stays local too; other devices keep the last finished version until the next stop.
  Deleting a reopened session still uploads.
- When a save uploads: at once while the app is open. Leaving the app with entries waiting, or in
  the middle of a save, holds iOS background time (`beginBackgroundTask`, doc) until that upload
  ends. So does a save from the Quick log widget or Siri; a later Lock Screen or Live Activity
  button inherits it by saving through `finishSave`. Save and confirmation never wait for the
  network. Offline, out of time or suspended: the entry stays marked as not sent. It goes up when
  the app opens, with the next save outside the app or on the next background push, whose wake
  uploads as well as catches up. Best effort: with a quiet partner and nothing else logged, that
  can take a while. iOS refusing the time doesn't stop the try. Same membership, consent and erase checks every time ([ADR
  0017](decisions/0017-two-caregiver-sync-supabase.md#amendment-uploads-while-the-app-is-closed-2026-12-24)).
  A phone that doesn't share asks for no time and sends nothing.
- An entry uploads whole or not at all: one insert. Small entries share a request up to
  100 lines; a longer entry gets its own. Only the ID read-back is split (100 per URL).
- Send `x-device-id`, this phone's registered device, with uploads and `put_summary` (§9.2).
- Batch insert pending `{log_id, line}` records. Read back the stored rows,
  including on duplicate key. Confirm only semantically equal lines. Keep
  same-ID conflicts locally; the rest of such an entry stays local too.
- `23514` (two people used this phone, one is in the log now, their unsent entry is still here): send
  entries one by one in that pass. The refused one stays local and counts as a conflict until the
  log has the same line; the rest go up.
- Conflicts from a build before #745: the log's lines are behind the cursor. Read the whole log once
  more, in one go. Interrupted: next pass starts over. Lines that match now clear their conflict; refused
  entries and real conflicts stay. Until then no upload, and the widget trusts only the server.
- Scope confirmations, conflicts, cursor and pending summary work by account
  and log. Drop late results when that scope changes. Retry `put_summary`
  after a successful catch-up in the current pass, even if no upload remains. If only that fails, the
  pass still counts: entries are through. Retry silently after 1 s, doubling to 60 s.
  A failed read leaves the summary pending.
- Answer in an unknown form, for a pass, its widget box, a return or the membership check: no timer tries again.
  Opening the app, Retry or something new does. HTTP 408, 429 and 5xx count as server failures, so they retry.
- `.unauthorized` pass (no matching enrollment, other account, `pending`): ask for the membership
  first, at most 10 s. Ended, pending or another enrollment: stop. Still a member, no answer or a
  failed check: retry like any failed pass, as `401` and `403` do without asking. Same for a pass of a
  push, widget or Siri save while the app is open; off screen, the next opening asks.
- [Status (Pebble)](design/sharing-addendum.md#what-this-iphone-shares): healthy sync stays silent.
  “Couldn’t sync” means one thing: the last pass failed, so entries don't go up or don't come in. The
  next good pass clears it. A kept conflict shows in Settings only. Until the first pass after opening
  ends, Settings shows the state of the last sync.
  Show pending work and problems in Settings and Caregivers. Today uses
  the [offline button](design/pebble-spec.md#offline-button); only unsent finished entries get row icons.
  Never claim the partner has seen something. Exported diagnostics carry one state word: `failed` for a
  failed pass or a kept conflict, `synced` if only the live connection or the summary fails
  ([decided on #744](https://github.com/changelog-app/changelog/issues/744)).
- Check membership before each live sync pass, on foreground, and every five
  minutes while active. A pass asks `my_log_by_nonce`, not `log_status`: that one goes by account and says `active` to
  a removed iPhone whose account came back on another one. Answer `null`, another log or another caregiver ID than
  the stored one: sets Core's `sharingEnded` state before anything is read or sent. So does `removed` on foreground. Clear the scoped checkpoint and
  binding; keep the journal. Network, token and server failures keep the binding.
- For a failed check, retain last sync and pending count for the matching enrollment.
  Cached enrollment does not verify membership. Keep roster names in memory only.
- Diagnostics screen: show last sync, pending count, held events, integrity
  conflicts and last error code while work is pending or there is a problem. No entry data.

## 9. Push pipeline

### 9.1 Flow

1. Triggers on `events` and `summary` leave a mark in the transaction that changes the
   log (§9.2). The hook then calls `net.http_post` to
   `<project_url>/functions/v1/push` with body `{"sweep":"dirty"}`, header
   `x-hook-secret` carrying an HMAC-SHA256 of the action and `x-hook-expiry`
   (Unix seconds, 60-second lifetime). Vault holds the signing key,
   `push_hook_secret`. The queue contains no reusable secret.
   `timeout_milliseconds := 15000`.
   `pg_net` queues in unlogged tables, defaults to a 2 s timeout and documents no
   retries (doc), so step 4 is the safety net.
2. `push` (`verify_jwt = false`, verifies the signature and expiry using `PUSH_HOOK_SECRET`)
   turns marks into one job per due device (`push_dirty`), leases each job
   (`lease_until = now() + 30 s` where pending and lease expired) and claims each
   delivery (`pending` → `sending`) before sending. Immediately before send, recheck active membership, log, device binding and
   the token from the sweep. Drop stale destinations. Record `last_status` and
   `last_reason`. Apple acceptance means `sent`, not proof the phone woke.
   Only explicit APNs 429/500/503 responses permit retry. An ambiguous send
   (timeout, lost response or worker crash) becomes `unknown`, never resent.
3. Permanent token errors (`400 BadDeviceToken`, `410 Unregistered`) clear that
   token only if the device still holds the rejected value.
4. `pg_cron` job `push-sweep`, every minute: if any job or delivery is pending
   with an expired lease and younger than 10 minutes, `net.http_post` body
   `{"sweep":"pending"}`; if a mark waits, or a dirty device is due (§9.2), body
   `{"sweep":"dirty"}`; if any `la_sessions` row ended more
   than 12 h ago with a live channel, `{"sweep":"channels"}` (reserved for
   Live Activities). The pending sweep also runs to prune jobs older than
   1 day; deliveries cascade. No function call while idle.
5. Older than 10 minutes: dropped, never sent late.

### 9.2 Planning per event

A change inserts one row into `push_private.marks`, in its own transaction, and touches no
device. So an upload never waits for a registration, removal or erasure. The dirty sweep turns
rows into device flags (`bg_dirty`, `widget_dirty`) and sends what is due. A push never beats its
data; a batch (a finished session's start and stop) is one push; a row stored during a sweep
stays for the next; a busy device makes its whole log wait for the next sweep.

- `events` insert, once per statement → `bg_dirty`. Real entries older than 24 hours mark
  nothing.
- `summary` insert or update → `widget_dirty`, only if the last feed, last diaper or nursing
  time changed, or the content (§9.4) would make a widget look different: an edited amount or
  diaper kind, an earlier entry, a deletion or an Undo. Pumps, notes, growth, republished times,
  marks that only got too old and a new day mark nothing. Content that isn't `complete` can look the
  same after such a change, so any new feed, diaper, stop, undone stop or correction marks then.
  One exception: `complete` coming or going marks too, even if only a note or a pump was logged.
- Flagged: every device with a token of every active member, any account. Skipped: the caller's
  own device named by `x-device-id`. No header (builds through 2489) → nobody skipped, so the
  writer gets a harmless extra wake. Naming another member's device does nothing.
- The row holds the log, the kind and, until the sweep takes it, a SHA-256 of account and device
  to skip. It goes with its job after 1 day.
- `put_summary` takes the log's upload lock (§6), then locks the log before its summary, the order a
  log deletion uses.
- Leave, Remove, End, sign-out and erase take away the device or its active membership.

Limits, for every change, session starts and stops included. The minute sweep sends what waits.

- `widget`: ≥30 s after that device's last one. A burst's rest arrives within about 90 s.
- `background`: two ≥30 s apart, then one per 30 minutes. Never more than three in any hour,
  from the second hour after the 2026-12-24 deploy.
  The app's catch-up then fills in the widget's details.

Budget (Apple docs, checked 2026-12-23): widgets people view often get 40–70
reloads a day; background pushes, "don't try to send more than two or three per
hour". A family finishes about 25 entries a day (coordinator's figure): about 25
widget pushes plus up to 25 app reloads per device. iOS still decides when either
arrives.

Accepted: if the writer's app is killed between the upload and the summary, the other
devices' background wake catches up and publishes it. If another open device publishes the
summary first, the writer's widget reloads once more. Two device IDs with the same token
may each get the push.

Remote Live Activities: none since 2026-12-24
([#662](https://github.com/changelog-app/changelog/issues/662#issuecomment-8019061330)).
Entries create no jobs. Per-entry planning left the function; its SQL, the `la_*`
payloads and tables stay for the cleanup PR. The channel sweep deletes channels opened before.
Deploy order: database, then function (§14). The older function already handles the dirty sweep.

### 9.3 APNs requests

Provider token: ES256 JWT, header `{alg: ES256, kid: APNS_KEY_ID}`, claims
`{iss: APPLE_TEAM_ID, iat}`. Reuse up to 50 minutes and refresh no more often
than every 20 minutes; share across isolates through `apns_token_cache` (doc).
The deployed worker and self-test use production APNs (including TestFlight).
Channel management uses port 2196 in production; sandbox tests use
`api-manage-broadcast.sandbox.push.apple.com:2195`.

| Kind | Request | Headers | Payload |
|---|---|---|---|
| `background` | `POST https://api.push.apple.com/3/device/<apns_token>` | `apns-push-type: background`, `apns-topic: com.kivarsha.changelog`, `apns-priority: 5`, `apns-expiration: now+600` | `{"aps":{"content-available":1}}` |
| `widget` | `POST .../3/device/<widget_token>` | `apns-push-type: widgets`, `apns-topic: com.kivarsha.changelog.push-type.widgets` | `{"aps":{"content-changed":true}}` |
| `channel_create` | `POST https://api-manage-broadcast.push.apple.com:2196/1/apps/com.kivarsha.changelog/channels` | auth only | `{"message-storage-policy":1,"push-type":"LiveActivity"}`; 201 + `apns-channel-id` |
| `channel_delete` | `DELETE` same path | `apns-channel-id` | none; 204 |
| `la_start` | `POST .../3/device/<pts_token>` | `apns-push-type: liveactivity`, `apns-topic: com.kivarsha.changelog.push-type.liveactivity`, `apns-priority: 10`, `apns-expiration: now+600` | see below |
| `la_update`, `la_end` (broadcast) | `POST https://api.push.apple.com/4/broadcasts/apps/com.kivarsha.changelog` | `apns-channel-id`, `apns-push-type: liveactivity`, `apns-priority: 10`, `apns-expiration: now+28800` | see below |
| `la_update`, `la_end` (starter) | `POST .../3/device/<activity token>` | as `la_start` | see below |

Live Activity payloads (`timestamp` = server now, seconds):

```json
{"aps":{"timestamp":1767583570,"event":"start",
  "attributes-type":"FeedTimerAttributes",
  "attributes":{"sessionID":"5f0c6a1e-...","byID":"c1a2b3c4-..."},
  "content-state":{"startedAtMs":1767583560000,"endedAtMs":null},
  "alert":{"title":"Changelog","body":"Timer started"},
  "input-push-channel":"<channel_id>",
  "stale-date":1767594360,"relevance-score":100}}
{"aps":{"timestamp":1767584400,"event":"end",
  "content-state":{"startedAtMs":1767583560000,"endedAtMs":1767584400000},
  "dismissal-date":1767585300}}
```

- Push-to-start must include `alert` (doc); no `sound`. Channels can't start
  activities (doc). Content state uses plain integers: the system decodes with
  default `JSONDecoder` strategies (doc), so no `Date` fields.
- Privacy (App Review 4.5.4, doc): payloads carry only times and random IDs. No
  kind, side, amount, name or note. Deleted session: `dismissal-date` = now.

### 9.4 Widget content

Decided on [#731](https://github.com/changelog-app/changelog/issues/731#issuecomment-8078889037):
the phone that writes the summary also sends what a widget shows, built by Core from the
entries the server has. The server stores it and gives it out. It never folds entries itself:
one set of merge rules (§3).

| Field | Meaning |
|---|---|
| `since_ms` | Start of the 12 hours `marks` covers |
| `marks` | Up to 48: `at_ms`, `kind` (nursing, bottle, diaper), nursing `side`; `ml` of a bottle, `diaper` (wet, dirty, mixed) of a diaper |
| `day_ms`, `feeds`, `bottle_ml`, `wet`, `dirty` | Start of the publisher's day and its totals |
| `feed` | Last feed: `at_ms`, `kind`, `side`, `ml` |
| `diaper` | Last diaper: `at_ms`, `kind` |
| `complete` | `true` if `marks` has every feed and diaper of those 12 hours with its details. Missing: unknown |
| `estimate` | Automatic next feed: `at_ms`, and `from_min`, the smallest fallback setting it holds for |

- Allowlist twice: `push_private.widget_content` rebuilds it before storing, `widget-summary`
  before replying. Never a note, name, milk type, growth, pump, entry ID or author. Unusable
  content counts as none and never costs the times. Nothing in `fields` can cost an entry.
- `ml` and `diaper` on a mark let a widget count the same 12 hours its timeline draws
  ([#743 choice A](https://github.com/changelog-app/changelog/issues/743#issuecomment-8090149134)).
  `ml` is 0 for a bottle logged without an amount. Missing means unknown, never zero: builds through
  2836 send neither. `widget-summary` leaves both out of a mark older than 12 hours when it answers,
  however old the content. A widget totals the marks only if the content is `complete`; gaining or
  losing that wakes the others. A phone that left something out doesn't claim it: more than 48 marks,
  or an entry dated after its own clock. `day_ms` to `dirty` stay for those builds, which drop
  content without them.
- Current or nothing: stored with the `created_at` of the newest entry it covers. Arrival order is
  strict (§6), so that is an exact version. A newer entry in the log: `content` stays out of the
  reply until a phone with the whole log publishes again.
- `add_events` stores entries and content in one transaction. The phone names the newest entry it
  had (`seen`). Anyone else's entry since: only the entries are stored, and the phone publishes with
  `put_summary` after catching up. A retry after a lost reply counts its own rows as seen.
- `put_summary` takes `content` with `through`, the ID of the newest entry it covers. If that isn't
  the log's newest entry, the phone is behind: ignore the call, times included. It publishes again
  after catching up. A phone with the whole log wins over a later clock. The call waits for a save
  in flight (same per-log lock), so it can't miss an entry and still replace its row. With accepted
  content, the last feed and diaper times come from it: they always match.
- The app sends content with its entries when they fit one request (up to 100 lines, §8), so a save
  from a widget or Siri publishes both in the same background time. More requests: the pass
  publishes after reading them back. Built from confirmed entries plus the ones in that request.
  Running timers stay out. No content from a phone that can't read one of the log's entries, or has
  another line under its ID: the totals would miss it. An entry the log refused doesn't count.
- Same phone's own widget: no totals, whatever the server answers. Its entries and timers stay.
- Builds through 2782 send times only and ignore `content`. Their new entry clears the stored
  content. Republishing the same log doesn't.

## 10. Live Activities and widgets (app side)

- `FeedTimerAttributes: ActivityAttributes { sessionID: String; byID: String }`,
  `ContentState { startedAtMs: Int; endedAtMs: Int?; side: Side? }`. Lives in the widget
  extension from #230 and the app. Show elapsed time. The app may cache only
  the kind against the session ID and show that kind on the Lock Screen or
  Dynamic Island. If the cache is missing, show elapsed time without guessing
  the kind or caregiver ([recorded choice B](https://github.com/changelog-app/changelog/issues/288#issuecomment-7751060774)).
- `side`: nursing only, set by the app from the open session, shown only with a cached nursing kind
  ([ADR 0002](decisions/0002-storage.md#widget-snapshot)). Local content: never cached, uploaded or pushed.
  Missing in cards from older builds; the next reconcile adds it. The Switch confirmation re-reads the
  journal before each write, so a late one never restores the old side.
- Info.plist: `NSSupportsLiveActivities = YES`.
- `liveActivityEnabled` defaults to true per phone. System authorization still
  applies. Off ends all timer activities and drops pending starts, never stops
  the sessions. On skips already-open sessions until they close, including one a
  merge continues as a new entry (§3.3). The switch is local: nothing to upload or clear.
- Stop and Switch side run in the app against the displayed private session ID, in a
  shared log too. The save carries this caregiver and uploads like a Shortcut save.
  Nursing without a side to switch opens Today instead. Stop during an unfinished erase also
  ends its card: publishing is paused then. Show no
  actions until the cache confirms kind. Never send switch feedback to APNs.
- Local start (this phone taps Start; nursing only): app starts the
  activity in the foreground with no push token (`pushType: nil`). A verified local
  undo that reopens the session starts a new activity.
  An old pump card ends when the app next runs.
- Remote start: none (§9.2). The app uploads no push-to-start or activity token since
  2026-12-24. Builds through 2489 still do; the server sends nothing to them.
- On every launch and merge: end activities whose session is closed, and
  duplicates for the same `sessionID`. `staleDate` = start + 3 h. Max 8 h active
  (doc).
- Widgets:
  - After every real-journal merge the app writes the local
    [App Group snapshot](decisions/0002-storage.md#widget-snapshot) and calls
    `reloadTimelines` (free while foreground, doc).
  - `WidgetPushHandler` stages WidgetKit’s token. The signed-in app uploads
    it for its enrolled device and retries on foreground and background catch-up.
  - Widget push only reloads (doc). On reload the provider calls the
    `widget-summary` function with header `x-widget-key` (random 32 bytes per
    device, stored in the App Group Keychain; `sha256` registered via
    `register_widget_key`). Returns `summary` times for that device's log,
    `updated_at_ms`: when the log last got an entry, not when a phone republished its times,
    and `content` (§9.4) while it covers the whole log. No shared
    refresh token (avoids the refresh race in supabase-swift #703).
  - The app leaves three files ([ADR 0002](decisions/0002-storage.md#widget-snapshot)). With each
    snapshot, first `phone.json`: what only this phone knows (revision, unit, estimate setting,
    running timers), then `snapshot.json`. After catch-up, once its own summary is published:
    `shared.json`, the server times it has seen and `shared`, a revision.
  - Revision: XOR of all entry IDs in the journal. Entries never change, so it names their set.
    `shared` is set only if confirmed entries alone would draw the same widget. An unsent entry, a
    refused one and an undone stop count; a note and a timer running here don't. It goes by
    all feeds and diapers since the line began, also those that don't fit. Not set while a session
    the server has as finished runs again here, or the journal has an entry this build can't read.
    Set after the first sync of an empty log too. Stored as `sharedInFull`, so a record from builds
    through 2836, which compared less, doesn't count.
  - Same revision in both files: the server has all this phone shows. Then `content` replaces the
    entries, and this phone adds its unit, its estimate setting and its running timers. Works with an
    old or missing `snapshot.json`. A save during the request: local snapshot.
  - Large counts the marks its line draws, plus a feed running here, at the time it draws. No day,
    no time zone. Right or hidden: `complete` is missing, the journal has an entry this build can't
    read, a mark doesn't say what it adds, or the publisher's clock is ahead. The same rules hold for
    `snapshot.json`. Its marks stay on the line.
  - Nothing newer on the server (whole milliseconds): local snapshot, unchanged, if there is one.
  - Newer, but no content or no matching revision: move only last feed
    and last diaper. Timers running here never change. The day line stays. Totals hide until the
    app catches up: never a wrong total. So do kind and amount, unless the latest entry is this phone's own and
    unsent: an edit can keep the time.
  - Estimate from content, the same as in the app: a fixed interval counts from the latest feed start.
    Automatic takes `estimate` if this phone's fallback is at least `from_min`. Else nothing learned
    applies, and the fallback counts from the latest feed start too, also after a top-up
    ([spec](design/estimate-fallbacks-addendum.md)).
  - Estimate with times only: fixed interval moves with the last feed. Automatic stays if the new
    feed is in the same 30-minute group, else moves by the difference. Small error accepted;
    exact after catch-up.
  - Request failed or enrollment changed: local snapshot.
  - With no push, the widget asks again after 60 minutes.

## 11. Sign in with Apple and account deletion

- Sign-in: `ASAuthorizationAppleIDProvider` with SHA-256 nonce, then
  `supabase.auth.signInWithIdToken(provider: .apple, idToken:, nonce:)`. No name
  or email scope used; display name is typed in the app. Supabase Apple provider
  "Client IDs" = `com.kivarsha.changelog`; no secret key (iOS-only native flow,
  no 6-month rotation) (doc).
- Disable the Email provider in Supabase (no email sign-ups).
- Delete account (App Review 5.1.1(v)): app asks for a fresh Apple authorization
  (for `authorizationCode`) and calls `delete-account` (`verify_jwt = true`).
  The function checks the caller with Supabase Auth's user endpoint and
  requires a linked Apple identity. It builds a `client_secret` JWT
  (ES256, `kid: SIWA_KEY_ID`, `iss: APPLE_TEAM_ID`,
  `aud: https://appleid.apple.com`, `sub: com.kivarsha.changelog`,
  `iat` = now, `exp` = now + 5 min). It exchanges the
  code at `https://appleid.apple.com/auth/token` and matches the returned
  `id_token.sub` to the linked Apple identity. Only then does it revoke the
  refresh token at `/auth/revoke`. With service credentials it deletes owned
  logs and memberships, then the Auth user. Devices and spent invitations
  cascade; spent invitations never reopen. Each retry starts with a fresh Apple
  code. The app also matches the fresh Apple identity to its session before
  sending the request. A `410` means the original Auth user is already gone;
  it does not identify the person holding the phone.
- Signing out or deleting the account keeps both journals by default. "Also
  erase the journal on this iPhone" removes both journals, their upgrade copies and the
  widget snapshot, and resets this phone's settings. After sign-out and once the deletion file is gone, the
  [first run](design/first-run-addendum.md) opens. Other phones keep their copies.
- A protected, backup-excluded file records an unfinished deletion. The app
  keeps the account binding and erase choice, not the Apple code or token.
  After interruption, Settings → Account offers cleanup separately. If the
  server result is unknown, local-only erase requires the original erase
  choice, another confirmation and the same Apple identity.
  Local cleanup alone never proves the server deleted the account.

## 12. Free plan behavior and limits

| Item | Free limit (doc) | Our use |
|---|---|---|
| Database | 500 MB | about 15 MB per family per year; prune `push_*` after 1 day, `cron.job_run_details` after 7 |
| Edge Function invocations | 500,000 / month | about 1,500 per family per month + widget fetches |
| Realtime | 200 concurrent, 2M messages / month | 2 connections per family |
| Function limits | 256 MB, 2 s CPU, outbound ports 25 and 587 blocked | ES256 signing is milliseconds |
| Backups | none | phones hold full journals; #234 JSON export |
| Logs | 1 day | diagnostics on device |
| Projects | 2 active | 1 |
| Pausing | after 7 days without sufficient database activity; resume within 1 year | accepted |

Limits per account, in `20261231120000_account_limits.sql`. Number and size only, never content. The
migration changed nothing stored, and entries over a limit stay. Phones and unused codes over a limit make
room with the next new one.

| What | Limit | Then |
|---|---|---|
| What an account wrote and is still stored | 200,000 rows and 150 MB | `54000`; deleting a log frees its share |
| Phones per account, all logs | 40 | oldest makes room, first the ones no push reaches |
| Unused codes per log | 20 | oldest makes room |
| Logs owned | 50 | `54000` |
| Phones a member returned or joined on, per log | 200 | `54000` |
| Timer tokens per phone | 50 | `54000` |
| Push token | 2,048 characters | `54000`, only when that value is written |
| Changes a birth-details row remembers | 2,000 | `54000`, only when that value is written |

150 MB: an import of three years in boxes of 128 KiB, then 25 saves a day of 2 KiB for more than four years.
The counter reads only the author and the payload's length. Another table joins with two triggers
(`count_stored`), its columns as arguments. `uploads` and `widget_boxes` do. A log has one widget box: it counts for
who stored the first, replacing it is free. If that first one doesn't fit anymore, the upload is stored without it.

Room in an encrypted log: 25 saves a day of 2 KiB = 9,125 rows, 19 MB a year. Three years imported = about 27,000
entries, 411 uploads of 100 lines. A line has about 210 bytes, so 32 KiB each, 13 MB. In the next size, 54 MB. Both fit.

`54000` on an upload = `SyncFailure.invalidResponse`: entries stay in the journal as waiting, Settings shows
"Couldn’t sync", next try after 1 s, doubling to 60 s; 10 s without a live connection. Others' entries still
arrive. Never `23514` for a limit: the app then sets the entry aside for good (§6). A phone that lost its row
registers again when the app opens; widget pushes come back once iOS hands out a new widget token.

Pause behavior: requests fail. App keeps logging locally, shows "Couldn't sync.
Tap to retry." and in Diagnostics "Sync server not responding (it may be
paused)". Pushes stop. After the owner resumes the project, phones upload their
pending entries and catch up; push jobs older than 10 minutes are skipped.

## 13. Secrets, variables and environments (exact names)

Owner sets every secret value directly in the provider or GitHub. Never in the
repo, agents, logs or artifacts.

| Where | Name | Kind | Value |
|---|---|---|---|
| Supabase Edge Function secrets | `APPLE_TEAM_ID` | secret | Apple Developer Team ID |
| | `APNS_KEY_ID` | secret | APNs key ID |
| | `APNS_PRIVATE_KEY` | secret | full `.p8` text of the APNs key |
| | `SIWA_KEY_ID` | secret | Sign in with Apple key ID |
| | `SIWA_PRIVATE_KEY` | secret | full `.p8` text of the Sign in with Apple key |
| | `PUSH_HOOK_SECRET` | secret | 64 hex characters, random |
| Supabase Vault | `project_url` | vault | `https://<project id>.supabase.co` |
| | `push_hook_secret` | vault | same value as `PUSH_HOOK_SECRET` |
| Supabase defaults (provided) | `SUPABASE_URL`, `SUPABASE_SECRET_KEYS`, `SUPABASE_DB_URL` | env | provided to functions |
| GitHub environment `supabase` | `SUPABASE_ACCESS_TOKEN` | secret | Supabase personal access token |
| | `SUPABASE_DB_PASSWORD` | secret | database password |
| | `SUPABASE_PROJECT_ID` | variable | project reference ID |
| GitHub environment `testflight` (exists) | `SUPABASE_URL` | variable | project URL |
| | `SUPABASE_PUBLISHABLE_KEY` | variable | publishable key (ships in the app; RLS protects data) |
| | `ASC_APP_ID` | variable | optional override; unset → CI looks up the numeric Apple ID by bundle ID |

Bundle ID and APNs hosts are constants in code. `supabase/config.toml` sets
`[functions.apns-selftest] verify_jwt = false`. The function checks the project
secret key before any side effect ([owner choice A](https://github.com/changelog-app/changelog/issues/276#issuecomment-7751074506)).
`push` uses `verify_jwt = false` and verifies the signed job or sweep.
`delete-account` uses `verify_jwt = true`. `widget-summary` uses
`verify_jwt = false` and authenticates the widget key instead of a user JWT.
It returns an empty `401` for missing, invalid or revoked keys, `405` for
methods other than GET, and `502` for failed or malformed upstream responses.

## 14. CI and deploy

PR and merge-group checks (inside required `ci-core`, Ubuntu; no new required
check):

- Deno binary pinned by SHA-256. CI and deploy use the same SHA-256-pinned
  Supabase CLI. No additional trusted action.
- `supabase start` (local stack), `supabase db reset`, `supabase test db`
  (pgTAP in `supabase/tests/database/`): RLS allow and deny cases for every table
  and RPC, invite expiry and single use, events append-only, function-only tables
  unreadable. `access.test.sql` lists every policy, grant, client-callable function and live table;
  anything in the database but not on the list fails, and the other way round.
  `supabase/tests/before_switch/*.psql`: tests of the readable logs, unchanged, not run since the switch. Deleted with
  those logs in [#966](https://github.com/changelog-app/changelog/issues/966).
- `deno check` and `deno test` for `supabase/functions`: generated signing
  keys, cache races, request shapes, caller authorization and probe results.
- `scripts/check-migrations.sh`: existing migration files must not change. A new one with `drop`, `truncate`,
  `rename`, `delete from` or `then delete` anywhere (case-insensitive, also in functions, jobs and comments), or
  an `update` or `into` on Supabase's own schemas, needs that line in
  `supabase/tests/intended_changes.txt`. Check the full PR, merge-group
  or push range. For a push with no prior SHA, check the entire tree. Locally,
  `scripts/check.sh BASE HEAD` selects the same committed range explicitly.
- `supabase/tests/instant_join.py`: upgrade from an old version with rows in it up to the switch, then two sessions at
  once (`readable_races.py`); the switch itself (`switch_upgrade.py`: every row and right in a transaction that is taken
  back, then for real, then the last readable build's requests from `old_build.py`); `encrypted_races.py`.
- `supabase/tests/kept_data.py`, started by `instant_join.py`: database at the base's migrations, made-up
  rows in every table (`synthetic_rows.psql`), then one new migration after the other. Fails if a row or value
  is lost or different, a row is added, a column, constraint, index, trigger, policy, view, type or job is lost
  or defined differently, a sequence is set, a sequence, function, schema or extension is lost, or insert,
  update, delete or truncate ran on an existing table, even without a match. Replacing such a table or
  switching its triggers counts too; a new column doesn't. Scheduled jobs run before and after. A new
  migration must sort after the base's last. Samples in the file prove each kind on every run.
- `intended_changes.txt`: one line for each meant change, for that migration, exactly as printed. One too many
  fails too. Anything lost also needs the owner's choice
  ([ADR 0017](decisions/0017-two-caregiver-sync-supabase.md): migrations only add).
- Not covered: an update or insert under a condition that no made-up row meets, and what a new function or
  trigger does later. Review stays responsible.
- Swift tests unchanged in `ci-core`/`ci-ios`; no secrets in PR jobs.

Deploy: `.github/workflows/supabase-deploy.yml`

- `on: push: branches: [main]`, `paths: ['supabase/**']`, plus `workflow_dispatch`
  without inputs; job `if: github.ref == 'refs/heads/main'` (2026-12-17: re-run the
  self-test on current main after an owner secret change). No PR trigger, no
  `workflow_run`.
- One job `deploy`, `environment: supabase` (deployment branches: `main` only,
  no reviewers), `runs-on: ubuntu-24.04`, `permissions: contents: read`,
  `concurrency: { group: supabase-deploy, cancel-in-progress: false }`.
- Steps: checkout; setup CLI (pinned); `supabase link --project-ref
  "$SUPABASE_PROJECT_ID"`; `supabase db push`; `supabase functions deploy`;
  self-test (section 16). Env vars from the `supabase` environment only.
- Missing secrets: notice and green (like `testflight`).
- Update `scripts/factory/workflow-invariants.rb` and its test to pin this shape
  (main-only push, environment `supabase`, read-only contents, no PR trigger).
- TestFlight build: `testflight` job writes `Config/Sync.xcconfig` from
  `SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY`; Info.plist keys
  `ChangelogSyncURL`, `ChangelogSyncKey`. PR builds get empty values; Account
  and Settings > About show "Sync isn't set up in this build".
- Signing: archive embeds target entitlements. After distribution export,
  `codesign -d --entitlements -` must show production push and the shared App
  Group on app and widget. Only the app gets Sign in with Apple
  ([owner choice A](https://github.com/changelog-app/changelog/issues/281#issuecomment-7751067566)).
  The app's default Keychain group must be its own.
  Upload the inspected IPA only if entitlements and bundled project settings match.

## 15. Real sharing

On since 2026-12-24 ([#525](https://github.com/changelog-app/changelog/issues/525)), in every build, without a switch.

- Fresh opt-in on each device: Create, or Join plus Add or Archive. Upload needs a completed
  receipt for this account, log and enrollment. Receipt = one stretch of sharing (§5).
- Practice enrollment, receipts and samples never carry over (§5).
- Practice sharing has no code left except what such a phone still needs: sample IDs never go up, Erase removes the old
  journal, an old device registration and timer card are removed, an old widget setting shows this phone's own entries.
- Setup on two devices: [owner setup](OWNER-SETUP.md#share-one-log-on-two-devices).
  Silent push is best-effort. Low Power Mode can throttle it; after force quit, expect
  catch-up on next open.
- To stop sharing for everyone without a new build: owner Off, or pause the Supabase project.
  Phones keep logging.

## 16. APNs self-test (spike, kept as a deploy check)

Function `apns-selftest` requires the project's secret key (§13). The
deploy job reads the project's secret key with the access token, masks it
(`::add-mask::`), and invokes the function. The function:

1. Builds the provider token.
2. `POST /3/device/<64 zero hex>` with `background`, `widgets` and
   `liveactivity` headers: expects `400 BadDeviceToken`. This checks Apple's
   response to each request, not delivery to a phone. `403` can indicate a key
   or team problem; `TopicDisallowed` can indicate a missing capability.
3. Creates a channel on 2196 (expects 201 and a channel ID), broadcasts an
   `update` on it (expects 200), deletes it even if broadcast fails (expects 204).
4. Builds a Sign in with Apple `client_secret` and posts a dummy code to
   `/auth/token`: expects `invalid_grant` (not `invalid_client`).

Seven lines: `device-background`, `device-widgets`, `device-liveactivity`,
`channel-create`, `channel-broadcast`, `channel-delete`, `siwa-client-secret`.
Each reports name, status, reason and milliseconds. No tokens, keys or IDs.
Only a deploy run with all seven passing proves the spike. A missing-secret
notice is not proof. A failed check blocks ideas 7–14 pending an owner decision.
The [production deploy on December 19](https://github.com/changelog-app/changelog/actions/runs/50433299020/job/155611794213)
passed all seven probes for `com.kivarsha.changelog`, including channel create
(201), broadcast (200) and delete (204). No device subscribes to the probe
channel. Delivery is checked on the owner's devices (§15).

## 17. Threat model deltas

- New data holder: Supabase and its cloud host. They hold boxes and the readable fields of
  [ADR 0028](decisions/0028-encrypted-shared-logs.md#what-the-server-holds), no entries. Rows from before the switch stay
  readable until [#966](https://github.com/changelog-app/changelog/issues/966). A wrong RLS policy or a takeover of the owner's Supabase account exposes the same. RLS tests in
  CI; publishable key is public by design.
- Automatic deploys without review (owner decision): a merged PR can deploy a
  function or migration that reads or exports all server data with the secret key; boxes stay closed.
  Compensating: kept-data check, access list, RLS tests (section 14), post-merge privacy
  scan, deploy only from `main` via environment `supabase`, access token scoped
  to project `changelog-sync`: Project settings, API keys, API key secrets read
  only; Edge Functions read-write; nothing else. `db push` uses
  `SUPABASE_DB_PASSWORD`, not limited by token scope. Accepted residual.
- APNs key theft: attacker can push to our app's users (no data access); revoke
  in Apple Developer and replace. Sign in with Apple key theft: can revoke
  users' Apple tokens; revoke and replace.
- Push content passes through Apple: a refresh flag only.
- Invites: anyone who sees the unused QR can sign in with Apple and read the
  log immediately. Single use, 10 minutes, no links. Owner Remove stops future access.
- Return by Apple sign-in: whoever gets into a member's Apple Account and has the log's key
  gets the log on a new phone. Accepted ([THREAT-MODEL](THREAT-MODEL.md)).
- Paused project = availability loss only; phones keep data.

## 18. Why not the alternatives

- Firebase: Cloud Functions need the paid Blaze plan with a card; without them,
  no server pushes.
- CloudKit: no live connection; Apple's subscription pushes can't be Live
  Activity or widget pushes, so a server is needed anyway.
- Azure (owner's credit): never pauses but more pieces and own auth code; ends
  if the subscription lapses. Fallback if the self-test fails.
- Cloudflare Workers: HTTP/2 to APNs and port 2196 unconfirmed.
- Appwrite, Convex, OneSignal, PocketBase hosts: pause rules, no native Apple
  sign-in, third-party data collection, or a card.

## Sources (checked 2026-12-15; background and widget budgets 2026-12-23)

- Supabase pricing and limits: https://supabase.com/pricing , https://supabase.com/docs/guides/functions/limits , https://supabase.com/docs/guides/realtime/limits
- Pausing: https://supabase.com/docs/guides/platform/free-project-pausing
- Function secrets: https://supabase.com/docs/guides/functions/secrets
- Scheduling functions with pg_cron and Vault: https://supabase.com/docs/guides/functions/schedule-functions
- pg_net: https://supabase.com/docs/guides/database/extensions/pg_net ; webhooks: https://supabase.com/docs/guides/database/webhooks
- Realtime Postgres Changes and RLS: https://supabase.com/docs/guides/realtime/postgres-changes
- CI and deploy env vars: https://supabase.com/docs/guides/deployment/managing-environments
- Apple sign-in on Supabase: https://supabase.com/docs/guides/auth/social-sign-in/auth-apple
- Runtime status: https://github.com/orgs/supabase/discussions/51507 ; refresh race: https://github.com/supabase/supabase-swift/issues/703
- APNs requests: https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns
- APNs token auth: https://developer.apple.com/documentation/usernotifications/establishing-a-token-based-connection-to-apns
- Channel management: https://developer.apple.com/documentation/usernotifications/sending-channel-management-requests-to-apns
- Broadcast sends: https://developer.apple.com/documentation/usernotifications/sending-broadcast-push-notification-requests-to-apns
- Live Activity pushes: https://developer.apple.com/documentation/activitykit/starting-and-updating-live-activities-with-activitykit-push-notifications
- Live Activity limits: https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities
- Background pushes: https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app
- Background time: https://developer.apple.com/documentation/uikit/extending-your-app-s-background-execution-time
- Widget budget and push: https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date , https://developer.apple.com/documentation/widgetkit/updating-widgets-with-widgetkit-push-notifications
- Sign in with Apple revoke: https://developer.apple.com/documentation/signinwithapplerestapi/revoke-tokens
- App Review 4.5.4 and 5.1.1(v): https://developer.apple.com/app-store/review/guidelines/
