# Shared storage and local journal

Status: Accepted. Phase 2 superseded by
[ADR 0017](0017-two-caregiver-sync-supabase.md).

## Context
Two caregivers need shared data and fast local interactions.

## Decision
Phase 2 (Firestore, Firebase Auth, Sign in with Apple, Spark plan):
superseded by [ADR 0017](0017-two-caregiver-sync-supabase.md), Supabase Free.
Keep a thin on-device journal. Use an App Group snapshot
for widgets. Say "Saved" only after a locally verified write. Keep
Android possible.

## Quick-log journal
Append one JSON event per line in Application Support. Include the journal
in iCloud and computer device backups when enabled
([backup decision](https://github.com/changelog-app/changelog/issues/210#issuecomment-7697547290)).
Protect the file with
`completeUntilFirstUserAuthentication` before writing care data. After a
restart, the journal stays unreadable until the first unlock. Locking the
phone again does not block access.
[Owner chose A](https://github.com/changelog-app/changelog/issues/205#issuecomment-7694683007).

Write [event format v2](../sync-design.md#2-event-format-v2); read v1 without
rewriting history. [Recorded choice A on #277](https://github.com/changelog-app/changelog/issues/277#issuecomment-7751073100):
Core keeps unknown lines. Timeline and sharing screens show the number of
affected entries when replay can prove it, otherwise “Some entries”.
[Recorded choice A on #656](https://github.com/changelog-app/changelog/issues/656#issuecomment-8049664845):
after an update, share newly readable entries under the existing sharing
choice. Entries removed before sharing stay local.
Sync opt-in rewrites history once to v2 by staged swap
([§2.1](../sync-design.md#21-upgrade-of-existing-history)). Keep the old file
beside the journal as a protected copy for 7 days, then delete it
([recorded choice B on #278](https://github.com/changelog-app/changelog/issues/278#issuecomment-7751071769)).

[Recorded choice A on #234](https://github.com/changelog-app/changelog/issues/234#issuecomment-7732021160):
manual restore may rewrite the journal to merge missing events by ID. Verify a
protected sibling file before replacing the journal atomically. Keep every
existing complete record. Restore keeps overlapping sessions and holds follow-ups
whose targets are absent from both histories. Refuse follow-ups that target a
record found only on the destination. Normal logging still appends.

Sync each append to disk and read it back before confirming a save. Replay
complete lines on launch; discard an incomplete final line before the next
append. Match nursing stops and side switches to the open start by event ID.
A switch adds an event without changing the start time
([recorded choice A](https://github.com/changelog-app/changelog/issues/222#issuecomment-7719489826)).
Store the volume unit and display preference in `UserDefaults`; keep event
data in the journal. Prefill milk type from the last bottle in the journal
([recorded choice B](https://github.com/changelog-app/changelog/issues/243#issuecomment-7734191079)).
Replay pumping independently of nursing. Match stops, added amounts and
stop undos by ID. Quick log saves to the app-private journal without an
App Group or backend.
Older bottles decode without a milk type. Builds predating pumping cannot
read journals containing pump events.
No pump timer since [#807](https://github.com/changelog-app/changelog/issues/807) (approved plan; owner answer A: such an entry is shared like any other).
A pump still running at the update gets one appended correction: finished at its start, no amount or duration.
Line too long, or saved clock over 24 h ahead → a stop at the start. Original lines stay.
People see and enter a pump's start since #985 ([owner](https://github.com/changelog-app/changelog/issues/985#issuecomment-8299289237), chat 2027-01-01).
Storage keeps end + duration: last version and this one show the same pump at the same moment, nothing is rewritten.
Estimated length never saved (owner's choice B, same chat): no entered length → `date` is the start, `duration` nil.

## Widget snapshot
[Recorded choice A on #359](https://github.com/changelog-app/changelog/issues/359#issuecomment-7796461196)
amends [#230 choice A](https://github.com/changelog-app/changelog/issues/230#issuecomment-7732025823)
for the local App Group file only. Keep the four dates: running nursing start,
latest feed start, latest diaper and snapshot generation time. Allow these optional fields:

- Running nursing side; last feed date and kind with nursing side or bottle amount.
- Next-feed estimate as a date, only when the interval yields an estimate.
- Preferred volume unit. No day totals since [#743](https://github.com/changelog-app/changelog/issues/743): the widget counts the marks.
- Up to five recent nursing, bottle or diaper entries, each with kind and date only.
- A Boolean identifying synthetic practice data. The in-memory demo shows “Practice”
  without care data. Never fall back to the real snapshot
  ([#289 choice A](https://github.com/changelog-app/changelog/issues/289#issuecomment-7751059348)).
  Practice sharing is gone since 2026-12-24 ([#525](https://github.com/changelog-app/changelog/issues/525)): that phone's
  widget shows its own entries.

Shared log ([#525](https://github.com/changelog-app/changelog/issues/525), [#662 scope](https://github.com/changelog-app/changelog/issues/662#issuecomment-8019061330)):
a second App Group file, `shared.json`, holds the account, log and enrollment IDs with the
last feed, last diaper and change times the server had when this phone last caught up.
Plus a revision: one ID computed from all entry IDs, present if the server had all this phone shows.
A third file, `phone.json` ([#731](https://github.com/changelog-app/changelog/issues/731)), is written before
each `snapshot.json`: that revision for the snapshot's entries, volume unit, next-feed setting,
running nursing start and side. No entry details in either, no new
`WidgetSnapshot` field, same protection and backup exclusion. Leaving and sign-out delete
`shared.json`; erase deletes all three. The extension combines them with the server's answer in memory
([rules](../sync-design.md#10-live-activities-and-widgets-app-side)). It never changes a timer
running on this phone or shows an outdated total.

For app-wide Demo mode, [choice A on #643](https://github.com/changelog-app/changelog/issues/643#issuecomment-8007997341)
uses “Demo”; the legacy practice label stays “Practice”. The extension checks
the mode projection before and after a refresh. Known Demo mode without a
session-bound snapshot shows the label alone. Unreadable mode or a changed
generation never returns times from the previous mode.

[Owner choice on #432](https://github.com/changelog-app/changelog/pull/432#issuecomment-7861397168)
(Project chat, 2026-12-19) adds, for the day line widgets
([`widgets-addendum.md`](../design/widgets-addendum.md)):

- Last diaper kind: wet, dirty or mixed.
- Running pump start time: gone since #807. Older files still open; the field is ignored.
- Up to 48 day line marks: nursing, bottle or diaper entries that started no more
  than 12 hours before generation, each with date, kind and nursing side; since
  [#743 choice A](https://github.com/changelog-app/changelog/issues/743#issuecomment-8090149134) also a
  bottle's amount or a diaper's kind. Plus the time since when the marks are complete, if they are.

Never include notes, growth entries, names, milk type, or pump data. Read older files without these optional fields.
Lock Screen and StandBy widgets show only times.
The remote `widget-summary` may return what the widget shows
([owner decision, 2026-12-25](https://github.com/changelog-app/changelog/issues/731)): marks of the last
12 hours, each with a bottle's amount or a diaper's kind
([#743 choice A](https://github.com/changelog-app/changelog/issues/743#issuecomment-8090149134)),
one day's totals, kind, side and amount of the last feed, kind of the last diaper and the
automatic next-feed time. Same exclusions as above, and no entry IDs. A phone publishes it, built by the
Core code that writes `snapshot.json`; the server checks the fields and passes it on, and never
folds entries itself ([decided on #731](https://github.com/changelog-app/changelog/issues/731#issuecomment-8078889037),
[fields and rules](../sync-design.md#94-widget-content)). After journal verification, atomically replace
`Library/Application Support/WidgetSnapshot/snapshot.json` in the App Group
and request a widget reload. Exclude the directory from backups. Protect the
file with `completeUntilFirstUserAuthentication`. A snapshot failure does not
undo a journal save. Widgets follow system appearance.

The timer Live Activity uses a separate App Group cache. [Recorded choice B
on #288](https://github.com/changelog-app/changelog/issues/288#issuecomment-7751060774)
allows only the session ID and kind (nursing only since #807). The Lock Screen
and Dynamic Island may show that kind with elapsed time. Never store side,
name, amount or notes in the timer cache. Never infer kind from a cache miss.

[Recorded choice A on #775](https://github.com/changelog-app/changelog/issues/775) (2026-12-27)
replaces "kind only" from #288 and #568 for nursing: Lock Screen and Dynamic Island also
name the current side, in text, glyph and speech. Side lives only in the activity's local content on the
phone that runs the timer: not in the timer cache, widget snapshot or a push. iOS may mirror the
activity to StandBy or a paired Apple Watch or Mac. Still no amount, milk type, name or
note. Lock Screen widgets and Quick log keep their no-side rules.

[Live Activity #568](https://github.com/changelog-app/changelog/issues/568#issuecomment-7965931680):
default on per device. Use system minute ticks ([recorded choice A](https://github.com/changelog-app/changelog/issues/568#issuecomment-7968431728)
allows `2h 30m`). Stop and Switch side may act while locked after first unlock.
Resolve the tapped session in the app. Verify the save before confirming.
A timer this journal didn't start opens Today without writing. The confirmation says
"Switched" without a side; the title already names the new one. No new App Group or push fields. To skip existing sessions
after re-enabling, keep only skipped session IDs in `TimerVisibility/skipped.json`
in the real journal's folder. Protect until first unlock, exclude from backup, remove
closed IDs, erase with the journal and never recreate an erased folder: a write
without the journal folder fails.

[Recorded choice A on #435](https://github.com/changelog-app/changelog/issues/435#issuecomment-7875951609)
allows Quick log actions in locked StandBy after first unlock. Show elapsed time
only for a running session, never its side. The app resolves the current start
ID and verifies each save. No journal access in the extension.
Practice buttons open the app without writing the real journal.

[Recorded choice A on #664](https://github.com/changelog-app/changelog/issues/664#issuecomment-8018608849)
replaces mandatory Bottle entry. In real mode, one tap repeats the newest visible
bottle with a positive amount, even in locked StandBy after first unlock.
The app copies that bottle's exact amount and milk type, including a missing type.
Without a match, open the Bottle sheet. Save only on submission.

After a verified widget save, allow `confirmation.json` beside `snapshot.json`
with the same protection and backup exclusion. Store only Bottle, Wet, Dirty and Mixed
tap counts and one expiry. Mixed: [recorded choice A on #799](https://github.com/changelog-app/changelog/issues/799#issuecomment-8147086733).
Its count is optional, so a file from an older build still decodes and is deleted at expiry.
No milk type in either file. Never show or speak confirmations under privacy redaction, on the Lock Screen or in StandBy.
Clear on any other publication, app foreground, erase or expiry.
At process start, remove only expired confirmations so consecutive taps can accumulate.

## Timeline corrections
Append corrections against the original entry ID (start ID for timed sessions).
Edits carry a replacement. Delete hides the entry; Undo of a delete or an edit appends its prior
value. Replay corrections before computing the timeline or summary.
Delete wins over concurrent or later edits; only that Undo restores it
([recorded choice A on #279](https://github.com/changelog-app/changelog/issues/279#issuecomment-7751070179)).
Earlier builds cannot read journals containing corrections.

[Recorded choice B](https://github.com/changelog-app/changelog/issues/231#issuecomment-7732024307):
retain deleted payloads in the journal and device backups for now. No delete tells caregivers this first: quick deletes on a Timeline
row (swipe, long swipe, VoiceOver Delete)
([owner choice A on #770](https://github.com/changelog-app/changelog/issues/770), amends choice B), nor Delete in the
edit drawer: at once, with Undo
([owner on #882](https://github.com/changelog-app/changelog/issues/882), 2026-12-29, replaces that part of #770 choice A).
Follow-up: design a purge for deleted
data, including what happens to existing backups.

## Growth and notes
[Owner answer on #353](https://github.com/changelog-app/changelog/issues/353#issuecomment-7804667656)
amends [choice A](https://github.com/changelog-app/changelog/issues/233#issuecomment-7732022835):
store weight in grams, length and head circumference in centimeters. Do not round on save.
Settings alone changes the `growthUnits` display preference
([owner approval on #801](https://github.com/changelog-app/changelog/issues/801#issuecomment-8148159794)).
Trends and Timeline use it for every measurement. The Growth sheet starts in those units; its switch changes input only.

[Recorded choice B on #377](https://github.com/changelog-app/changelog/issues/377#issuecomment-7805919887):
run an explicit one-time local upgrade of existing measurements, including correction history.
Keep a protected copy of the original journal for seven days. If conversion would overflow,
keep the original quantity. Choice B replaces the no-rewrite default in
[plan item 3](https://github.com/changelog-app/changelog/issues/377#issuecomment-7804976320).
It does not authorize conversion on journal reads, export, restore or sync.
Those operations keep the stored form, including mixed units. Restore compares
shared growth records in canonical units without rewriting either payload.
Huckleberry reimport compares legacy pounds with imported grams by exact conversion.

## Birth date and sex
[#884](https://github.com/changelog-app/changelog/issues/884): both optional, for growth percentiles and
the [weight band](0027-weight-band.md) made from them, nothing else. Kept in `birth-details.json`
beside the journal, with the journal's file protection. Not a journal entry: older builds would count an unknown
kind as unreadable and refuse their backups. The file holds this phone's own values and, apart from them, the
shared log's last known row plus changes waiting for the server. A removal keeps its stamp. Percentiles and band are
computed when shown, never stored. Never in the widget snapshot. Erase deletes the file.
See the [pre-grams reader check](../backup-format.md#downgrade-check) for downgrade limits.

Notes and measurements use Timeline corrections and the same deletion policy:
removal hides the entry, but does not erase its original or edited values.
Never include notes in Siri replies, widgets or Lock Screen content.
Earlier builds cannot read journals containing these new event kinds.

## Importing history
[Owner answer on #244](https://github.com/changelog-app/changelog/issues/244#issuecomment-7750073629):
use the pump, growth, note and milk type entries from #243 and #233.
Huckleberry import adds no separate event kinds. Derive event IDs from the
decoded CSV fields and record role so a second import cannot restore a hidden
entry or overwrite an edit. Interpret timestamps in the device time zone:
take the earlier occurrence of a repeated minute; reject nonexistent minutes.
Verify all new records together before installing the updated journal.
Restore keeps the local clock for matching Huckleberry records. If an added
legacy correction has no explicit observations, keep the earlier clock on
matching imported records for that entry so the correction can see the feed's stop.
The shared log matches the same way ([sync design §3.1](../sync-design.md#31-merge)): one file
imported on both phones is one set of entries. Changes stuck by the old rule go up without asking
([owner answer A on #745](https://github.com/changelog-app/changelog/issues/745#issuecomment-8090265459)).

## Siri and Shortcuts
[Recorded choice A](https://github.com/changelog-app/changelog/issues/235#issuecomment-7732019657):
run care App Intents in the app target with direct journal access. No
separate Siri extension or snapshot. With Siri allowed while locked, anyone holding the
iPhone can log care or hear last-feed details after the first unlock since
restart. Before that unlock, iOS may prevent Siri from invoking the app;
the app can give its unlock-once reply only if the intent runs.

## Control Center and Action button
Removed ([owner 2026-12-22, #571](https://github.com/changelog-app/changelog/issues/571)).
This supersedes the controls and locked-device gate from
[#229 choice A](https://github.com/changelog-app/changelog/issues/229#issuecomment-7732027303)
and [#267 choice A](https://github.com/changelog-app/changelog/issues/267#issuecomment-7750070678).
Previously installed controls stop working after the update. App Shortcuts and the Quick log widget stay.
Only the app process may write journal entries. The app removes the retired App Group
`nursingRunning` Boolean at launch and on phone erase.

## Keys of shared logs
[ADR 0028](0028-encrypted-shared-logs.md). Keychain only, no file: one item on this iPhone, one in
iCloud Keychain. Erase and a fresh start delete the first; the app never deletes the second.

## First run and reinstall
[Owner choice A on #885](https://github.com/changelog-app/changelog/issues/885) (from chat): deleted and
reinstalled app starts signed out. The Keychain outlives the app, so a provably fresh start clears the
session before use.
Progress file: `Application Support/FirstRun/state.json`, protected until first unlock. No personal data.
Exception: "start due" marker, saved before the session is cleared, has no file protection. The Keychain can
refuse before first unlock, exactly when a protected file can't be written.
Erase deletes it with the settings.
Decided by factory: `bottleVolumeUnit` and `growthUnits` defaults in code stay mL and metric. Region
preset written only on a fresh start, because a new default would switch units for people who never chose.

## Consequences
Offline reconciliation and privacy: [sync design](../sync-design.md).
Phase 1A shipped no backend.

## Prototype display preferences
Amendment 2026-12-22 ([owner answer #578](https://github.com/changelog-app/changelog/issues/578#issuecomment-7951241700)):
[ADR 0016](0016-design-language.md) resolves appearance without a stored preference.
Leave any legacy `nightPalette` value untouched. Never read, write, delete, sync or transmit it.
