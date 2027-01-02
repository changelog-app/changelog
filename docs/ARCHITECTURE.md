Changelog: native iPhone app, dependency-free domain core.
Today, Trends, imports and Siri use one app-private journal. Widgets read a separate
[local care summary](decisions/0002-storage.md#widget-snapshot); they cannot read the journal.
Quick log sends explicit starts, stops, diapers and bottle repeats to the app process. The app checks
real mode, resolves open sessions by kind and uses the same verified commit as Siri.
Under [#664 choice A](https://github.com/changelog-app/changelog/issues/664#issuecomment-8018608849),
`LogLastBottleIntent` repeats a bottle even in locked StandBy after first unlock.
One journal-actor turn selects the newest visible bottle with a positive amount and
calls `CareLog.commitVerified` with its exact amount and milk type, preserving nil.
Keep author attribution and `finishSave` for shared logs. Without a match,
return `OpenBottleSheetIntent` to open the Today sheet.

After a verified Bottle, Wet, Dirty or Mixed widget save, one publication queue block writes
the snapshot, updates `confirmation.json` and reloads once. Any other publication
clears the counts, even for identical content. An unchanged sync merge skips publication.
Clear on foreground and erase. At process start, clear only expired counts.
End “Logged” at the first minute entry at least 60 seconds after the last tap.
On reload, recheck expiry under file coordination before deleting to preserve newer taps.
In Release, caregiver sync ([ADR 0017](decisions/0017-two-caregiver-sync-supabase.md), [design](sync-design.md)) connects this phone's journal to Supabase once someone creates or joins a log on it. The debug demo uses an in-memory transport.
CodeQL default setup covers actions, python and ruby. Swift: CI job `build`
nightly on main tip (owner 2026-12-18 Mac budget; `macos-26` + Xcode 26.6: CodeQL can't trace Xcode 27 or analyze Swift 6.4,
GitHub 2026-10-19; it builds the iOS 27 target on the 26 SDK, so iOS 27-only APIs sit
behind `#if compiler(>=6.4)` and go unscanned; revisit when CodeQL supports Swift 6.4:
move `build` to `xcode-27`, drop the guards. CodeQL manual mode traces the XcodeGen + `xcodebuild`
simulator build of App and Core, read-only token; any finding fails job as annotation;
no upload: code scanning rejects advanced CodeQL while default setup is on);
default-setup autobuild saw only `Packages/Core` (#97). Package outputs come from an
`actions/cache` entry (key: `Package.resolved` hash + Xcode 26.6, ~0.75–1.5 GB) saved by the
first traced build; repo targets are purged before `codeql init` and a tripwire fails the job
if any of Changelog, ChangelogWidgets, Core compiled no Swift file (invariant
pinned). Traced build 1742 s cold → 1100–1367 s warm, same 16,850 baseline LoC; 17.9 min on 12-19 (50419238343).
~10k LoC later the runner stopped answering mid traced build twice (50740704693, 50755060764: cancel unacknowledged
5 min, log lost): since 2026-12-21 2 compiles at a time (`-jobs 2`), a watchdog logs disk/swap each minute and stops
the build under 3 GB free; step 55 min < job 75. A finding opens no idea (owner 2026-12-29, [ADR 0010](decisions/0010-control-plane.md)):
controller `autonomy.scan_notices` posts one bot-log line (#84) per finding, link to the red run, never rule, file or message. Marker = hash of
file, message and position among equals, so a moved line is no news. Every pass reads the last seven scans that gave a result: a lost
wake, a failed post, a night that didn't compile or a newer run on top only delays the line. Fixed and back → new line. Unreadable
→ one line for the scan. GitHub annotates ten findings per step, the job log gives the rest. Red scan = `build` not passed, so the nightly alarm adds its line each day until it
is green. Old Swift shadow never uploaded
([#32](https://github.com/changelog-app/changelog/issues/32)).

## App containers

```mermaid
flowchart LR
    Person[Caregiver] --> App[SwiftUI app]
    Person --> Siri[Siri and Shortcuts]
    Siri --> Intent[App Intents in app target]
    App --> Save[CareLog commit]
    Intent --> Save
    Save --> Core[Core package]
    Intent -->|Last feed| Core
    Core --> Journal[On-device JSON Lines journal]
    Save -->|Verified care summary| Snapshot[App Group snapshot]
    Snapshot --> Widget[Home and Lock Screen widgets]
    Journal <-->|After Create or Join: finished entries| Cloud[Supabase: Postgres RLS, Realtime, Auth, Edge Functions]
    Cloud -. silent push .-> APNs[APNs]
    APNs -. best-effort wake .-> Other[Other devices: catch-up and widget snapshot]
    Save -->|Verified timer start when enabled| LocalTimer[Local Live Activity]
    LocalTimer -->|Private session ID, Stop or Switch side| Save
    APNs -. widget reload .-> Widget
    Widget <-->|Widget key; widget content| Cloud
```

| App view | Responsibility |
|---|---|
| `App/SettingsView.swift` | Pebble Settings tab. Customize stores time and per-unit Bottle amount shortcuts in local defaults. Log button order and visibility use App Group defaults for the Quick log widget. None enter journal backups or `WidgetSnapshot`. About shows version, sync status when available, last backup shared and local-only diagnostics. |
| `App/Reports` | Crash and usage reports to Sentry, off until a yes ([ADR 0029](decisions/0029-crash-and-usage-reports.md)). `AppReports`: answer, what is timed. `ReportOutbox`: order and limits, off the main thread. `SentrySender`: only file that starts the SDK. `ReportFilter`, `ReportEnvelope`: only ways out. `ReportsWatch`: tells it what shows. `ReportsAsk`: asks over Settings, inside the root's colors. Core holds `Report` (called from any thread, does nothing without a listener), `StepTimes`, the list of names and `ReportFiles`, no SDK. |

App records bottles with optional milk type, a nursing timer,
side switches, past feeds, pumps with amount and duration, diapers, measurements, notes and corrections.
Core reads legacy records and writes [v2 events](sync-design.md#2-event-format-v2).
Pump has no timer ([#807](https://github.com/changelog-app/changelog/issues/807)). `Journal.finishOpenPumps` runs before a journal opens for load, publish or
upload, and restore does the same: each visible unfinished pump of this phone gets one correction, a finished pump at its shown
start without amount or duration. No room in the line, or this phone's saved clock over 24 h ahead (journal checks would wait for the correction) → a stop at that
start. Running = as the app shows it, clock quarantine ignored: else an edit made then is undone. Old lines stay and still decode.
A pump's time is its start ([#985](https://github.com/changelog-app/changelog/issues/985#issuecomment-8299289237)): people see and enter the start, `.pump` stores the end
plus the length ([ADR 0002](decisions/0002-storage.md)). `TimelineEntry` and `CareEvent.shownDate` turn it back. `Summary.pumpCountBack`, the last entered length or 15 minutes,
serves drawer, ring and Siri. No length entered → none saved, the event holds the start (choice B, chat 2027-01-01).
Unfinished pumps from a shared log wait in the sync checkpoint, unconverted. Practice journal: never converted, restore refused.
`Journal.loadWithNewerEntries` returns readable events and the update notice
state from one replay. `QuickLogStore` refreshes both even when catch-up
adds only unsupported lines. The notice stays separate from delivery status.
Today radial logs use `QuickLogStore.save` and the same verified commit as taps.
Core computes ring geometry and checks timer start and stop times on the journal actor.
Words and Undo of a new entry come from a `SavedReceipt`, picked by entry kind and fixed when the save confirms.
Its Undo appends a removal correction for that entry ID, also for an open start; a stop gets `stopUndone`, a side switch a
switch back at the same time. `SavedMessage` (no UI) picks text, buttons, time and place of the one message from store state.
Core verifies both bytes and decoded events before confirming a save. Stopping both
timers atomically replaces the file with its complete prefix and two v2 stop lines.
Logging a past feed uses the same atomic write for its start and stop.
Manual [backup and restore](backup-format.md) uses the same event codec. Core
validates the file and merges IDs in the journal actor. The app handles the
share sheet, Files picker, preview and local unit preferences.

A finished nursing timer counts once. Core folds its saved side switches into
stretches and shows time per side without changing the journal or feed estimate.
Home widgets get the shown side only, not the stretch times.

Huckleberry CSV import uses the existing pump, growth, note and milk type entries
([owner answer on #244](https://github.com/changelog-app/changelog/issues/244#issuecomment-7750073629)).
A finished nursing session has a start and a matching stop. Core counts the pair
once. IDs depend on the nine decoded fields and record role, not row order or
file name. Preview excludes IDs already in the journal, including hidden entries.
Confirm rechecks the IDs before writing; Cancel writes nothing.

CSV timestamps have no zone. Read them in the device time zone at import.
If the clock repeats a minute, use its earlier occurrence. Reject a minute
that never occurred when the clock moved forward.

Journal stamps each local event with its HLC. Core supports sync:
merge remote lines, one-time v1 → v2 upgrade (staged swap, old copy kept 7 days),
confirmed IDs. State files sit beside the journal.
Journal keeps decoded lines and last fold in memory. Each read still reads the file, compares
known bytes, then decodes only added lines; any difference → full decode. Added events refold
only their entries (`Timeline.adding`); held events or a changed past → full fold. Disk sync and
read-back stay. Erase drops both.
Timeline folds the event set in any arrival order: sessions by start ID,
earliest stop, held follow-ups, causal corrections
([§3.3](sync-design.md#33-projection)). `append` checks sessions by ID; a stop
on a closed session writes nothing and returns `alreadyStopped`.
Journal actor builds log, summary and entry-to-event ID index (`RestoredSnapshot`); main thread
only assigns them.
A save reads the whole file twice: before the write, and after it in the same journal turn (`CareLog.Commit.log`). Store shows
that log: entry, message and enabled buttons come in one update. Each redraw of Today compares all loaded days → root, page
and list never read `phase`, `banner` or `savedCount`. `OffWhileSaving`, `SwipeToDelete`, `SaveFeedback`, `LogBusyWatch` do, by themselves.
Time checks (ring, drawers) stop at the longest session before the new one (`Timeline.entries(reaching:)`).
Timeline groups projected rows into day trays. Each header plots entry times
from the same projection. From 8 PM to 6 AM the top tray is
Tonight; its line spans 8 PM to 8 AM. Marks link to existing entry IDs. The line
stores nothing and does not read the widget snapshot.
Core `RecentLine` gives the last six hours for the first screen: window, hour marks, labels, spoken sentence.
It moves each quarter hour on Today's existing clock and at once with `estimateNow`.
Summary reads that projection for last-logged times and `openSessions`; newest
open per kind fills Today. Today and the widget publisher call the
same Core estimate with the resolved summary, local preference, clock and calendar.
Automatic groups bottle and completed nursing starts, then counts groups within
72 hours of the newest group's first start. With fewer than six groups or three a day from the first to the
newest group, add the fallback to the latest ungrouped start. An overall median above 1.5× the fallback suggests
missed logs. Keep learning from the gaps only if the window has at least ten
groups, five a day, and at least three gaps starting from 06:00 to before 21:00 local
whose median stays at or below that cutoff. Overnight gaps still count
toward the estimate. Today's [details sheet](design/feed-estimate-addendum.md)
reads the counted starts, gaps, medians and fallback reason from that same result.
Neither the explanation nor the learned state persists. The widget receives only
`nextFeedAround`, computed at `generatedAt`.
Core's `EstimateStage` turns estimate, gap, latest start and clock into upcoming, now, or now with no
feed since ([around-now addendum](design/around-now-addendum.md)). App reads it on the minute tick;
widgets get the same rule from `nextFeedAround` and the entry's date. No timer, job or stored state.
Trends reads the same local projection. Core's `Trends` groups entries by local start day,
once per change of entries, calendar or date, never on the minute tick; `TrendsPeriod` holds
week, month and all-time bounds. Selecting a day reuses those values. Swift Charts supplies grid, scale
and line for Feeding, Diapers and Pumping. Growth draws its own chart: `GrowthChartLayout`, pure and unit-tested,
places scale, reading, curve names and credit so nothing overlaps; `GrowthChart` draws that plan, cached until
log, period, field, units or size change. Selected day is no layout input. `PercentileHint` picks the one hint;
its × is a yes/no in this iPhone's settings, cleared by an erase. Nothing Trends computes is stored, logged or sent.
Growth percentiles: Core's `GrowthTable` parses `App/WHOGrowth/who-by-day.csv`, `GrowthPercentiles` looks up
whole calendar days since birth, no interpolation. Bottom and top read 1st and 99th; an impossible size, a day
before birth or after day 730 gets none. Birth date and sex live in `birth-details.json` beside the journal,
never as entries: this phone's own and, apart from them, those of the shared log
([ADR 0002](decisions/0002-storage.md#birth-date-and-sex), [sync](sync-design.md#birth-date-and-sex)).
Weight only: Core's `WeightGain` compares two weighings, `WeightBand` carries the last percentile on to today and holds
all its limits ([ADR 0027](decisions/0027-weight-band.md)). `GrowthSummary` calculates the band on each draw from the minute
tick, outside the Trends cache. It reaches only scale and `WeightBandShade`, never a reading or speech.
New readings use grams and centimeters; Trends and Timeline share one display preference. The app runs the local
[growth upgrade](decisions/0002-storage.md#growth-and-notes) before edits and
keeps the original journal for seven days if rewritten. A journal-side receipt
prevents later imports or sync deliveries from being rewritten on relaunch.
Notes never enter Siri replies or widget snapshots.
Debug launch argument `-syncPractice fake` selects a separate, seeded
`PracticeJournal/events.jsonl`. `SyncSession` owns the journal and transport;
the demo never publishes widget snapshots.
In demo mode, Care times shows “Practice” without reading either journal’s snapshot.
On upgrade, open the app once to select the journal. A missing or unreadable selection
never authorizes a real snapshot read.
After a verified save or foreground refresh, the store uploads unconfirmed
lines, records acknowledged IDs, then merges catch-up lines. Today's entries
show who logged each entry and whether its upload was confirmed.
Each phone keeps its journal. In a configured build, sharing starts per device: Create,
Join plus Add or Archive ([§15](sync-design.md#15-real-sharing)), or Use this log after Apple sign-in ([§5](sync-design.md#5-deletion-semantics)). Foreground
sync catches up, then uploads finished entries; a Realtime insert only starts a catch-up. Join and
catch-up share one reader (`PostgrestClient.events`): everything new, then one atomic write.
A running timer stays on this phone, unmarked and not counted as waiting.
`CaregiverFlow` pairs membership and in-memory roster with `PracticeLiveSync`
diagnostics. Account, log and enrollment must match. Create and Join both require
a completed receipt. An account can keep its caregiver ID across logs: `joinReceipt` (sync) refuses
the answer to another log, `joinAnswer` (joining) reports none yet, so the next log asks for itself. A separate checkpoint tracks confirmed entries. Merges refresh
the store, local widget snapshot and timers. Remote widget reads return times and, while it covers
the whole log, the [content a widget shows](sync-design.md#94-widget-content) (#731).
Settings, Caregivers and About read `SharingStatus`, never Today’s session.
Copy diagnostics exports only the sync word for sharing.
After any failed check, successful catch-up triggers a membership recheck.
Each entry marks every other device in the log, whichever account it uses, for a silent
push. A wake catches up and uploads what waits, then writes the local snapshot and `shared.json`, the server
times this phone has seen. Widget pushes ask WidgetKit to reload Care times without opening
the app. The provider asks `widget-summary` with a device key, not an Auth session. If the server
has all this phone shows, the widget draws the content plus `phone.json` (`PhoneWidgetState`: unit,
estimate setting, timers running here), with no snapshot needed. Otherwise newer server times move
only the last feed and last diaper; timers running on this phone, the day line and the estimate stay
correct, and totals hide until the app catches up. No answer or a changed enrollment: local snapshot.
A push cannot switch the widget out of demo mode.
Foreground catch-up covers missed wakes.
Timers use ActivityKit on the phone that started them, after a verified write. No device
starts a timer on another. The extension reads kind from a separate session cache. It never
needs a caregiver name or the journal.
The server stamps each insert with its uploader and refuses another current member’s ID as
author. `Journal+Arrival` keeps timers running here and holds back entries that would look
like someone else’s. `Journal+Return` decides whether coming back to a log asks again
([§5](sync-design.md#5-deletion-semantics)).
A phone from practice sharing opens as not sharing, with its own entries in app and widget.
`Journal.isolatedPractice` marks the demo's journal: sharing refuses it.

`supabase/functions/apns-selftest` probes Apple with a zero device token,
a temporary broadcast channel and a dummy authorization code.
`supabase/functions/_shared/apns.ts` signs APNs requests. Isolates share one
provider JWT through `apns_token_cache` (`supabase/migrations/`).

Today, Trends and Settings are the tabs ([bottom bar](design/bottom-bar-addendum.md)). + = prominent tab: six-kind picker on Today
and Settings, Add measurement on Trends.
`MainTabs` wraps UIKit's `UITabBarController`: keeps each page's state, never selects +. `MainScreenRouting.choose` counts a tap on + as
request of the open page. `SettingsLog` hosts Settings' Log at the root: a link rebuilds Settings, not the drawer. Each page = own
`UIHostingController`; `Surroundings` hands over root environment values by name, new one → add it there.
Names of + go on the bar's button views: SwiftUI's `Tab` loses them, UIKit passes no Voice Control names.
`PinnedFooter` lies over all pages, on top of the bar: Offline (Today), Stop and Switch. `FooterSpace` measures the system's inset and the footer. Each page and each page behind Settings keeps clear with `clearOfFooter()`, which also reports where the page starts.
`SavedMessageLayer` is a second root overlay beside `PinnedFooter`, under the ring: saved message low, failed saves at the top.
No page has an inset or row for feedback, so none moves ([saved message](design/saved-message-addendum.md)).
Today is one lazy `List` (`TimelineScreen`): banner, diaper band, estimate and log strip are its
first row, then day lines and entries. `FirstScreenSpace` gives that row the list's visible height as minimum,
so the buttons end above the footer; it follows the height only at the top of the list.
`RecentLineSlot` is the free space in that row; the [six-hour line](design/first-screen-addendum.md) is drawn over it and adds no height.
`RecentLineForm` picks its size, `RecentLineSpace` whether it shows; the same state removes the newest day's line. Accessibility sizes keep separate
rows without a minimum: one shared row squeezes the buttons.
`TimelineReveal` decides when days exist: off at launch, on at the first scroll off the top or VoiceOver's "Show entries".
Before that no window, group, day line or row is built; one blank row, one screen high, gives the drag room.
List gets only loaded days (`TimelineWindow`): today and 13 days before, then 14 more ending at
the newest unloaded entry while loaded days end less than two screens below the visible part. After a second at the top only
the newest 14 stay; nothing stored. Bottom content margin stands in for unloaded days (entries × average height per loaded entry),
so the scroll bar stays steady. Not a row: List ignores the height of a row far off screen.
Totals, estimate, Trends, widgets, sync and export read the whole log.
`PinnedStop` says how the one Stop nursing looks: stacked with Switch or beside it, ring on Today only. Scrolling publishes only
whether the list is at the top and `TimelineReveal.Place`, so no scroll frame or timer tick regroups entries.
Minute tick stays in `EachMinute`, around what shows a relative time: last feed, last diaper, six-hour line, estimate,
newest day's line, Trends. `PebbleRoot` ticks on full hours (`EveryHour`); list gets `TimelineHour`, no minute: days, Tonight,
part-of-day bands, title and colors change only then. New relative time on Today → own `EachMinute`, never a `now` from the root.
Log buttons build VoiceOver's time actions when asked, not when drawn.
`MainScreenRouting` is the one route in: widget links, timer and Siri intents and Live Activity taps select
Today and scroll to the top, as reselecting the tab does. Tab taps keep Settings' depth and scroll, Trends' period, Today's place.
Links to Settings (estimate, Account, Caregivers) start its stack again at their target. While a backup, account action or erase runs,
links wait: newest wins, opens once after. A link to Today closes Settings' open sheet.

Edit drawer (#882): `EntryEditSheet` draws, `EntryEditSession` holds draft + opened entry. Sheet `onDismiss` in Today and Trends calls
`EntryEditHost`, which closes the session: Done, swipe, tap outside, VoiceOver escape run one path, one write. Not `onDisappear`: a text size
or appearance change rebuilds content while the drawer stays. Unchanged → no write. Wrong value → no write, "Change not saved." + reason.
App in background: drawer stays, nothing saved. Erase drops session and unadded note (`NoteDraft`, memory only).
Log drawers: `LogDrawerDraft` holds typed + chosen values, one per opening, memory only, filled once. Holder = opener: `QuickLogSheet.log` on Today,
`TrendsScreen`, `FirstRunPracticeModel`. Never `@State` in the drawer: return from background can rebuild sheet content while the drawer stays.
Widget or Siri asks for the open drawer → same draft. Erase → new one.
Log sheets save stepper offsets relative to the save tap and wheel picks at their chosen clock time.
Growth logs and edits with the same fields; its Earlier date saves a fixed instant
([addendum](design/growth-entry-addendum.md)). Note keeps its date picker.
Account and Caregivers are its first rows. About holds diagnostics.
[#345](https://github.com/changelog-app/changelog/issues/345) supersedes
[#283 choice A](https://github.com/changelog-app/changelog/issues/283#issuecomment-7751821040).
The app root loads one `AccountHolder` for Settings and foreground sync.
Closing Settings does not reset the caregiver flow, deletion recovery or cleanup.
`AccountService` handles Apple authorization and the Supabase session.
Signing in never shares the journal. Returning members resume their
log after enrollment checks. The `delete-account` function revokes
Apple authorization before deleting server data.
About shows account status. Copy diagnostics includes only the state
word for the account ([#383 choice A](https://github.com/changelog-app/changelog/issues/383#issuecomment-7824527330)).
Neither includes an email, Apple subject or account ID.

Only Settings > Data offers [Erase this iPhone](sync-design.md#erase-this-iphone).
The app checks for unfinished account deletion first and records erase progress
separately. Core `LocalErase` stops sync, drains writes, clears and verifies
credentials, clears and verifies stores, then rechecks credentials.
The app limits server device removal and logout to 5 seconds each, even if
work ignores cancellation. Device writes stop before erase. Supabase auth
storage rejects session writes after the removal attempt but still allows deletes.
Sign-in waits for late work to finish or for relaunch. An unfinished erase
requires fresh confirmation. On relaunch, it blocks sync, push registration
and widget publication. Local logging still works; timer reconciliation only
dismisses cards without a matching open local session.
No server account or membership changes.

## Keys and boxes for shared logs

[ADR 0028](decisions/0028-encrypted-shared-logs.md), the only way a log is shared. `MembershipClient` and `EncryptedLogTransport` connect it to `CaregiverFlow` and `PracticeLiveSync`.
`App/Sync`: `LogKey` (values made from the key, upload ID), `LogBox` (seal; open in `LogBoxOpening`), `LogKeyCode`
(QR text), `LogKeychain` (both copies). CryptoKit stays out of Core; Core sees no encryption.
On top, also `App/Sync`: `EncryptedLogRequests` + `EncryptedLogAnswers` (server functions, refusals, names),
`LogUploads` (pack, read), `LogMembership` (start, join, take the key, end). `PretendLogServer`: debug builds only.
Core: `BirthDetailsLine` + `BirthDetailsServer` (rules for birth date and sex), `WidgetSnapshot.showing` (what a widget shows).
Widget extension: `LogBoxOpening` + `WidgetLogRequest`, no key, Keychain or code file. Details:
[sync design §7.1](sync-design.md#71-encrypted-logs).
Core `ArrivingLine`: one check for every line from outside: entry, birth details or refused.
`App/CaregiverFlow+Switch.swift`: first launch after a readable log. Waits for the server's new functions, then leaves the
old log once, keeps every entry and says so.
Last local step: `PhoneSettingsReset` puts log buttons, shortcuts, ring, estimate, units, Live Activity,
last backup date and first-run progress back to their start. New stored setting → add its key there.

### First run

`FirstRunGate.decide` = one pure rule. First match wins:

1. Unfinished erase or account deletion → Today.
2. Unconfirmed removal → warning. OK → page 1.
3. Finished marker → Today.
4. Saved page → resume. Log with entries while on Begin or Bring = import cut off → units.
5. Saved state without page = erase completed (written before its record goes, survives relaunch) → page 1, also behind
   an empty log. Entries since → write marker.
   Same state with `signsOut` = fresh start waits for the Keychain. Page 1 once the old session is gone. Entries
   since → clear session, write marker.
6. No marker: journal and membership provably absent → page 1. Any log, even empty → write marker. Unreadable → Today,
   decide again at the next foreground.

Runs in `ChangelogApp.init`, before anything reads a session. `FirstRunView` replaces the tabs inside `PebbleRoot`;
account, sync and store tasks keep running. Drawer request from widget or Siri meanwhile → dropped at the end.
`FirstRunFile` (`Application Support/FirstRun/state.json`): page, how the log arrived, whether a backup set the units,
finished marker, start due (`signsOut`), removal warning. Unit choices = the normal unit settings.
Fresh start writes both units once: US measurement system → fl oz, lb/in; else mL, kg/cm. Code defaults stay mL and metric.
Practice: `RadialPractice` sends ring and drawer results to a closure; its store has no journal on disk and no publisher.
Settings replay = `FirstRunProgress.replay()`: no file, lookup or writes.
UI tests start with a saved finished marker, the rule still runs. `-qaFirstRun YES` starts without it.

### Caregivers

Caregivers uses the signed-in Apple account for log membership. Redeeming an
invite grants immediate access. A member's other phone needs none:
`CaregiverFlow+Return` finds the account's logs, registers this phone's recovery nonce under
the same membership and merges. It asks Add or Archive only about entries the log lacks. A device joining
by code always chooses before upload. A phone in the log without its key sends and reads no entries until the key
comes through iCloud Keychain or a code from any iPhone in the log: the key code (`CaregiverKeyCode`, no invite) or the owner's invite,
which stays unused. `CaregiverFlow+Key` looks and scans, `WaitingForKey` is its section on Account, Caregivers and first run,
`CaregiverFlow+GiveUp` ends or leaves a log no iPhone can open. Leave and Remove use
the `leave_or_remove` policy. Foreign keys delete all the member's recovery
nonces, device registrations and activity tokens for that log in one transaction.
The sync switch follows `liveMembership`. Partner Off confirms Leave. Owner Off
loads what is new, then deletes the log on the server. If loading fails, nothing is deleted. Recheck the device enrollment
after an exit attempt. Remove also checks the target join ID against the refreshed roster.
The phone keeps no list of ended logs on disk.
Add merges shared lines by
event ID. Archive keeps a local copy for export outside the active journal.
The journal checks the confirmed count and dates before writing the receipt.
On Archive retries it checks again until the archive exists. A changed summary
requires a new choice. The archive marks the cutoff even when empty; its lines tell a
retry what is left to move. A running timer stays in the journal.
Signing out clears the membership cache and ends the receipt. Coming back with nothing new
resumes; anything new asks again. Recovery requires the same membership from the server.

## Invariants

- Core imports no UI, storage or backend frameworks; zero dependencies.
- Only the app links the pinned `supabase-swift` client. TestFlight supplies its
  project URL and publishable key. Without them, the client stays unconfigured.
- Only the app links Sentry, only after a yes does it start, only `ReportFilter` and `ReportEnvelope` let something out. TestFlight supplies the
  address (`SENTRY_DSN`). Without it: no question, no switch, no start.
- UI reports a save only after a locally verified write. Unconfirmed entries stay in memory by event ID.
  Other entries can still save. Retry checks the journal before appending.
  [Discard](https://github.com/changelog-app/changelog/issues/262#issuecomment-7750072097) drops the retry immediately; it never appends or undoes a journal entry.
- `App/Pebble` owns shared [Pebble tokens and styles](design/pebble-spec.md).
  The root resolves light or dark from system appearance and local time
  ([ADR 0016](decisions/0016-design-language.md)). It uses dark from 10 PM to 6 AM
  and whenever iOS is dark. No stored preference.
- Quick log, Siri and the Quick log widget use the app's `CareLog.commit` read-back path.
- Quick log shows actions and their running timers only. Care times owns Home Screen feed history.
- Data stays private; examples and tests use synthetic data.
- Accepted ADRs bind changes unless superseded by a decision.

### Widget acceptance check

On a clean iPhone simulator with the App Group available, add **Care times**.
Check for “No entries yet.” Start synthetic nursing and log a diaper through Siri.
Check both times without reopening Changelog. Elapsed times advance in whole minutes,
even past 24 hours. The timeline supplies one entry per minute for 60 minutes and requests
refresh then. If iOS is late, entries go on every 10 minutes up to 3 hours, plus one
in the estimate's own minute, so “around now” starts on time. More entries fail
on a Clear or Tinted Home Screen: iOS stores each one four times and drops the whole update
past 10 MB. Large totals the 12 hours its line draws, so midnight changes nothing.

Each entry projects the newest 48 feed and diaper marks onto a rolling 12-hour
line. Marks age off without a save. If one was left out, totals hide. Older files use up to five recent entries.
Check the bottle and nursing glyphs, dense clusters and the running bar.
Check medium and large with the estimate on, off and during nursing. Only the idle,
enabled state with a feed shows an estimated clock time. Beyond two hours ahead,
the estimate stays in the footer without a marker. Check bottle units and the
totals of the last 12 hours on large. Tap each size to open Today. Verify VoiceOver reads one line summary.
The Lock Screen starts without a Changelog widget. Add the rectangular **Care times**
and **Next feed estimate** widgets below the clock.
Check the glyphs, times, and Care times day line on light and dark wallpapers,
while locked, before Face ID, and with Always On enabled. Update from a build
with circular and inline widgets placed: both disappear, and Care times stays.
Care times shares `CareTimesRow` across Home and rectangular Lock Screen.
Check both glyphs stay fixed and VoiceOver reads full minutes when visible times show hours only.
Start nursing. The feed rows show elapsed minutes. The diaper time in Care times keeps aging.
Stop nursing and check that the estimate returns. Turn the estimate off and check “No estimate”.
No “Updated” line. Tap each widget to open Today.
Turn off Lock Screen Widgets under Allow Access When Locked and check for placeholders.
StandBy shows only times and redacts them when locked data is hidden.
A new entry replaces the old one at once (#990). iOS blurs changed text by default; an Always-On display runs no
animations, so the blur stays. Every timeline widget ends in `widgetSurface(_:entry:)`: container background, identity
transitions, no animation, keyed to the whole entry. The Live Activity's five views end in `unanimated(on:)`. iOS draws
the timer's own minute: only the identity content transition reaches it. `WidgetMotionTests` checks the change,
`tests/test_target_sources.py` that no widget lacks the call. Simulators have no dimmed display. On an iPhone with
Always On and a synthetic log: both Lock Screen widgets dimmed 5 minutes, also from 59m to 1h; the nursing card dimmed
over several minutes and right after Switch. Every time, title and button stays sharp. Clear or Tinted Home Screen
widgets still update.

On two devices in one log, log a synthetic bottle on one. Without opening the app on
the other, check its feed time, day line and estimate. A timer running there must not
change. Large's totals include the bottle. While an entry waits to upload there, they hide
instead, until the app catches up. Disconnect the recipient and reload:
its own snapshot stays. A pump must not appear as a feed or, with this build on both, trigger a
widget push.

PRs that touch widgets, Lock Screen faces or the Live Activity run the Widgets area (`scripts/screenshot-sets/widgets.json`),
in-app boards only. `testWidgetBoards` takes pictures and checks one thing, that the card has its Stop and Switch buttons: Home faces at a fixed 2:41 PM, idle and nursing,
the Lock Screen gallery, the Live Activity card. Unit tests check what faces say, fit and hide.
SwiftUI still exposes leaf texts and images to XCUITest under a face's ignored children:
hide each leaf, not just the container.
No CI round installs Care times (ADR 0025), only the QA tour: `CareWidgetFileTests` covers the files an installed widget
reads, the Practice switch included. Check install, refresh and tap on a phone.
Home faces use Clay (`PebblePalette.widget`, [design](design/widget-background-addendum.md)); Lock Screen, Tinted, Clear and
StandBy keep the app's palette.
Synthetic Home and Care times Lock Screen captures use the 402 pt phone's measured
frame and content sizes from `widget.sizes` in [Pebble tokens](design/pebble-tokens.json).
`CoreAppTests` uses the narrowest, widest and derived (Display Zoom) content sizes. Its layout check
reads SwiftUI's text layouts, measures drawn ink in separate cells, and tests truncation,
clearance, containment against marked glyphs and surfaces, and the 9 pt floor. Nothing outside may touch
the day line, and other text may not touch what it draws. Canvas hours and “now”
use the shared Core placement check. Next feed also keeps its color-tagged raster check
and the shipping midpoint collision fixture. Island regions use Apple's published
dimensions where available; the table marks derived sizes.
On device, check vibrant contrast on both wallpapers and one VoiceOver stop per Lock Screen face. At xxLarge, ticks can drop;
both glyphs stay below the chart. No ellipsis; `12h` keeps full speech. `just now` and `Not logged` wrap in Small's half at xxLarge.
`CareWidgetRedactionTests` renders each Home and StandBy face redacted, idle and running: pixels must match (#626).
It also checks the redacted Quick log keeps the chosen idle keys in order whatever runs, a chosen timer key keeps its own
timer's intent (an omitted timer stops in the app; owner decision on #626) and timer keys speak only their kind.
Quick log uses one `AppIntentConfiguration`, with four optional positions on small and five numbered slots on medium.
Default on both sizes: Bottle, Mixed, Nursing, Pump. Core maps Today's Diaper to Mixed; Wet and Dirty are explicit picks.
Unset positions fall back to the saved `first` through `fourth` choices, including Off.
Keep the existing widget kind. WidgetKit stores slots per widget. Core resolves them against
the current Today settings and keeps a running nursing timer reachable, except while iOS hides details (above).
The snapshot format is unchanged.
`testQuickLogEditor` (WidgetEditor area: configuration changes only) installs the medium size, orders its buttons in
iOS's editor and logs one bottle with one tap, once and last: `widget-quick-log-edit-{light,dark}.png`,
`widget-quick-log-installed-{light,dark}.png`. Small only on a phone.
On device, check VoiceOver and that an installed widget survives upgrade.
On device, start and stop nursing. Check both widgets refresh. Tap Pump: its sheet opens, nothing saved yet.
With no usable bottle, try Bottle from a cold launch and from deep in Today's entries.
Cancel and check no entry or confirmation appeared. Save a bottle, then tap Bottle twice.
Check “Logged”, then “Logged 2” and both repeats among Today's entries.
Check locked StandBy logging after first unlock and redaction of elapsed time.
Check no visible or spoken confirmation under redaction, on the Lock Screen or in StandBy.
In practice, verify buttons open Changelog without adding real entries.
Check Tinted and Clear on device: the simulator test switches light and dark only.
Leave Changelog scrolled down or on Trends, go Home, then tap the installed widget.
Verify the warm app opens the top of Today. Lock Screen capture is #358 (coordinator 2026-12-17): the iOS 26
posterboard editor failed at a different SpringBoard step in each of 3 CI runs;
the Lock Screen widget stays a manual check until then.

### Capture the feed timer

Nightly `qa-tour` verifies the App Group for its Home Screen widget check.
Its nursing steps cover start, relaunch with elapsed time,
and stop after a verified save.
Neither test proves SpringBoard presentation or delivery to another phone.

`FeedTimers` serializes setting changes and journal reconciliation. Turning Live
Activity off dismisses the nursing card without changing the journal. Live Activity
intents run in the app, restore the shared-log membership, check the open session,
then use the same save and retry path as Today and upload like other background saves.
The extension reads only the kind cache and activity state, which carries the nursing side. The DEBUG simulator
gallery renders the Lock Screen card for `testWidgetBoards`.

Job `ci-ios-timer` in `feed-timer.yml` runs `bash scripts/capture-feed-timer.sh`, by hand only (ADR 0025):
`gh workflow run feed-timer.yml --ref <branch>`. It is not a required check. A real red (it ran, test failed; #598) still gets a repair request
and holds critic PRs from the queue, but is no red round and gets no diagnosis (`red_history` reads `ci.yml` only); unacquired never does (#588). Its test call goes through
`xcfail.py` (1 try) for the assertion annotation. It builds its own ad-hoc-signed app and verifies the App Group
entitlements. In CI it uses the image’s existing iPhone 17 simulator (iOS 27 or newer) to skip
a fresh simulator’s migration; locally it creates a signed-out one and deletes it on exit.
`idb` installs in the background while the app builds.
`FeedTimerTour` starts a synthetic session and waits for ActivityKit before going Home.
Check “Nursing” and minute rollover with the app suspended.
The reader also measures the time: bold, at the right edge. iOS drops a weight set
inside `Font.system(style, weight:)` there; in-app boards still show it (#568). The script launches the app with
`simctl` when the tour asks (file handshake in the shots folder); the tour attaches. An app testmanagerd launches
keeps its “Developer testing” assertion until the test ends and never suspends (#598).
The host uses `idb`'s lock button to lock and wake the same phone without unlocking it.
SpringBoard exposes no accessibility tree for the Lock Screen card, so the host reads it like the Island:
Vision OCR (`scripts/ocr-lines.swift`, built for and run inside the simulator: host Vision fails on CI).
On the first activity the Lock Screen asks to allow Live Activities; the script taps Allow.
After Stop, only a frame with the Lock Screen's date and no text of the card proves it gone; any other → next frame.

Before merging [#568](https://github.com/changelog-app/changelog/issues/568), inspect both
kinds in light and dark in the reviewed build's `feed-timer-surfaces` artifact.
Verify the expanded Island and the lit Lock Screen show the timer and the current nursing side
(left before the tour's switch, right after it), without caregiver names, notes or amounts. Reject previews, Notification Center, blank or redacted images.
Keep the run link, commit, simulator model and runtime. Missing images stay pending on #288;
partial artifacts and passing in-app tests do not meet the screenshot requirement.
PR #428’s [reviewed run](https://github.com/changelog-app/changelog/actions/runs/50434718066)
produced no screenshots. Verification of all four surfaces remains pending on #288.

## Factory

```mermaid
flowchart LR
    Idea --> Plan
    Idea -. UI change .-> Design[Design rounds]
    Design --> Plan
    Plan --> Assign
    Plan --> Inbox[Decision]
    Inbox --> Assign
    Assign --> Mac[Mac builder]
    Mac --> CI
    CI --> Merge[Auto-merge]
    Merge --> Build[Unsigned build]
    Build -. planned .-> Release[TestFlight]
```

| Workflow | Responsibility |
| --- | --- |
| `ci.yml` | Required `ci-core` + `ci-ios` (gate over macOS shards `ci-ios-test`, `ci-ios-screens`); Dependabot metadata hint; unsigned simulator and device artifacts from `main`. |
| `copilot-setup-steps.yml` | Copilot cloud agent's environment: designs, merges of `main`, major updates. Chrome + SF fonts for HTML mockups (outside the checkout). |
| `factory-planner.md` | Plan an idea. gh-aw lock generated; `aw.json` = configuration. |
| `factory-controller.yml` | Privacy scan, assignment, queue admission, decisions, design rounds, Dependabot triage, plan retry, repair, stall notes, digest, red-main ideas, Swift scan notices, drill, Project sync dispatch. |
| `factory-ready.yml` | PR marked ready, or its title or text edited → wake the controller. Signal only, no permissions. |
| `factory-project.yml` | Org Project sync: event updates from the controller and Mac builds, daily full run; stage, dates, CI rounds, Mac minutes ([flow metrics](#flow-metrics)). |

Owner decides consequential options, not routine PRs
([ADR 0004](decisions/0004-factory.md)). Actions has planned $50 monthly
cap; AI and other usage need separate limits; an alert is no spending stop.
Escalate to owner: unresolved decisions, failed security gates, suspected
exposure, billing uncertainty.

## How the factory works

Decisions behind these mechanics: [ADR 0010](decisions/0010-control-plane.md),
[ADR 0013](decisions/0013-factory-watchdog.md),
[ADR 0014](decisions/0014-decision-inbox.md). Owner decision 2026-12-13
removed PR-time trusted checks, smoke, Swift CodeQL shadow, isolation
canary and Pages dashboard.

### Wakes and authority

Controller wakes on GitHub events, manual dispatch and a backup wake: Actions cron. Asked for twice an
hour, it comes late: 73 runs by 2027-01-02, the last twelve 4.5 to 8.3 h apart. Owner 2027-01-02, from chat: daily heartbeat
(Copilot Automation, 2026-12-13 option A) removed. `wake` job defines sweep once
(`autonomy.main`): cron or dispatch. Nothing needs a fixed hour: daily work is due once per UTC day. Sweep adds Dependabot triage, repair health and
repair, decisions and stall notes. `autonomy` (upkeep) runs on sweeps and after completed push CI on `main` only; full
suite and nightly wake nothing (Actions token), next sweep reads them. Closed PR: no `assignment-plan`, nothing starts
then. Checkouts leave out `docs/design/mockups/` (79 of 82 MiB; on a slow connection up to 11 min, and passes run one at
a time). Only `privacy` takes everything, history included. Same in Factory project and `testflight-external.yml`. Rule: `LEAN` in
`workflow-invariants.rb`. Pushes to `main` run
only the privacy scan. No self-dispatch. Actions-token runs emit no
`workflow_run`, so Factory review (every run) and planner retries end with
one controller dispatch (#213 stall); autonomy logs it as `bot_dispatch`,
never a human dispatch.
[Owner chose GitHub-only recovery](https://github.com/changelog-app/changelog/issues/84#issuecomment-7651497829):
no outside monitor. If events and cron both stop, no in-repository job can
detect the wedge or send a card.

Event = wake, never authority. Privileged jobs run trusted `main` code,
never PR code or upstream artifacts, and recheck live state before writing.
`assign` and `repair` use the owner PAT; `enable`, `autonomy` and
`privacy-revert` mint a Changelog Factory App token, so does `open` in `mac-builder.yml`
([credentials](THREAT-MODEL.md#credentials-and-admission)). Status and
digest grant no assign, repair or merge authority.

### Plan and decide

Planner runs for allowlisted authors or a controller retry (a verified red-main idea
starts as one). Every idea right away (owner 2026-12-28, from chat): open native `blocked_by` holds the build only, except the idea's own
design task, open until the picked design merges. Plan = for the app as it will be: `deduplicate` (Linux, read-only) runs `scripts/factory/upcoming.py`: open
blockers and theirs, ideas with an open Mac builder PR, older ideas with an unbuilt plan (no `STOP` label); never what waits for this idea. A
file each in artifact `ahead`, at most 12, direct blockers first: plan without its JSON, owner comments after it, merged design; open PR: text, branch, its
changed text files (300, 4 MB). What doesn't fit is named. No plan yet → idea's text, if owner's or factory's. Prompt gets the list only, agent opens the files. In the
prompt too (`upcoming.own`): owner's comments on the idea = decisions, whoever filed it, never anyone else's; for a red `main` the builder's error lines
(`assignment.failing`) = data. Owner comments from up to 50 min before the plan also go to the builder (`mac_builder.PLANNING`): written while
it was made. Read error → red, recovery retries.
Agent has 35 min (15 until 2026-12-31), calls the critic about halfway. Run at work, by its `run-name` (`planner_recovery.working`) → no retry
next to it; plan posted, then agent failed → `route` checks and publishes it as usual (#938). What the plan counts on
goes under `### Assumes`, max five lines, bare file names (a full path = file the idea changes, `assignment.PATHS`); Mac builder checks them first
([ADR 0026](decisions/0026-mac-builder-pilot.md)). Existing plans stay, also when a blocker is planned later. Plan reviews architecture/simplicity,
design/accessibility, security/privacy and tests. Inference token stays
outside the gh-aw agent container. Verifier logs fixed reason codes, a retry gets the code, for some with advice (`planner.ADVICE`), never
rejected text, and deletes its own unverified plan. Security scan flags a plan → never posted (gh-aw
`continue-on-error: false`; warn mode posted it and skipped `route`, #690 wedged 2 h 46 min); recovery drops any
unusable plan comment. Both spend a retry. Max 2 retries per issue
revision; budget gone → `factory:plan-failed` + one note in words. Editing the idea's title or body clears the bot's label on the
next wake (new revision, new budget; coordinator 2026-12-23); owner-applied label or halt stays.
Allowlisted author adds a label to retry planning. Prior plan or brief
blocks replanning, so an old reply cannot authorize a new plan; use a new
issue, or shelve and reopen. Refusal (plan, brief, inbox link, `factory:plan-failed`, open design, closed or
`shelved`) → notice + `admit=false`; activation skips, run stays green (2026-12-17: duplicate
open/label events showed red, #358, #360). API error → red.
Shelved (owner 2026-12-22, [ADR 0013](decisions/0013-factory-watchdog.md)): closed not planned + `shelved` by owner
or coordinator; factory never shelves. Allowlisted reopen → `repair plan` (`parking.revive`) retires earlier bot
comments (collapsed copy, markers neutralized), drops stale labels (`shelved` last), recovery plans fresh in the same
pass. Archive: `is:issue is:closed label:shelved`; weekly digest counts it.

Adversarial review ([ADR 0015](decisions/0015-adversarial-review.md)): Opus
planner calls inline Astra `plan-critic` once, folds must-fix, publishes one
plan with a `Critic (plan-critic):` line (missing → `factory:critic-skipped`,
plan still publishes). Small idea → plan ≤400 words, no critic, line `not run, small idea: <why>`, no label
(`planner_followup.critic_ran`). Build: admission dispatches `factory-review` (Sonnet) for every PR people or Copilot open (owner
2026-12-24; not Dependabot or model pins, own proof): Copilot PR when finished, local PR when ready, beside CI, not after
green (retro 2026-12-17). No linked plan → judged against its description and `AGENTS.md`, `Delivery: - none`. Workflow,
prompt, scripts, path lists and `AGENTS.md` come from main, never the PR. Changed-file list must match the PR's count
first (3,000 = GitHub's cap). Only docs (not ADRs, sync-design, THREAT-MODEL)
and no linked idea → no verdict. Repair holds a must-fix ≤45 min
for this head's ci-core (owner 2026-12-18: not the iOS shards) and folds a red ci-core into that round; a red
nudge waits ≤30 min for a pending verdict. Green head → admission links its screenshots;
must-fix → design: one `@copilot` round via repair; Mac builder's PR: fix round; else the author's next head. No usable verdict (declined, malformed, none
in 30 min) → same request once more, then admit + `factory:critic-skipped`. Every review,
the last one too, shows up to 480 KB of diff, handed over as a file (a job output GitHub takes for a secret never arrives: #771, #929): sensitive
files, what ships, tests, other files, docs. Beside it whole: criteria up to 20,000 characters per idea, PR description 20,000, each decision 8,000
(#955: 4,000 cut #942's), all with plan, replies and file list ≤120 KB (one env var holds 128 KiB). Anything cut says `TRUNCATED` where it ends.
Any of it cut, diff too, but not one author reply (2,000 each) → verdict still counts, PR flagged `factory:critic-partial`.
No request while the version conflicts with `main` (`admission.conflicting`; #741 got its last review on one): repair asks
Copilot for the merge first, a local PR gets one note. One request open per PR; request id in the dispatch → a run ending >30 min after it deletes its own answer. Only the
route job's receipt (`factory-review-result:v1:<request>:<answer>`) closes a request, so a raw, malformed or late answer
never counts (requests before the PR's sensitive note or `factory-review-bound:v1`: paired by head and time).
Sensitive PR (`review.SENSITIVE`: sync, server, restore, consent, workflows, factory code; both paths of a rename; one PR
note): only a clean verdict on its final version admits. A merge of main equal to Git's own result (`merge-tree` in a
temporary store; main's commits never count) or a docs-only push keeps it. Max three verdicts, counted from the note; reviews after the first verdict and the last review wait for green CI. One exception (owner
request 2026-12-25, `admission.before_tests`): second review, first verdict must-fix, finished or ready version changed
beyond merging main, ci-core green (Mac builder's PR: may still run, #823, `admission.core_passed`), nothing red, no `design_shots` → asked before the iPhone tests, its one retry too;
doubt → after green. Second one: Mac builder's fix run calls the must-fix wrong (`builder stuck --wrong`, its comment links the verdict), nothing red →
next review of the same version at once, once per verdict, sensitive or not (#892); two failed ones don't admit it. Third verdict must-fix → its
fix round too (`admission.third_round`, #699 and #718): last review judges the next version (pushed after the verdict, more
than main merged; a push from while it ran doesn't count), or the
same one once the author replied (comment linking that verdict; one PR note says so) or after 4 h
(`health_cards.STALL`; parked time not counted, #742). Three
without a clean one, or two failed reviews in a row → one last review on
that head: `factory-review` mode `last`, role `final_critic` (Astra), same room for the diff, every earlier must-fix (numbered `M1`…) and
author replies included. It rules `real` / `not real` once per number, else the answer counts as failed (coordinator
2026-12-24). Clean → admit. Else, or a later push beyond main or plain docs (same result seen during or after the review), or a
sensitive file no review can show → `review_hold`: PR note + `factory:parked`. No push or person lifts
it; way out = new, smaller PR. No critic review after the last one: what it didn't confirm as delivered stays unconfirmed.
After verdict verification, the route job posts a separate comment with the
bound PR head's `quick-log-screenshots`, `quick-log-screenshots-screens` and
`quick-log-screenshots-earlier` artifact URLs when available; Mac builder's PR: `mac-builder` artifacts.
Models per role: `.github/factory/models.yml` (role → family → pinned version, ADR 0015).
`factory-models.yml` (autonomy dispatch once per UTC day on a sweep wake; also after a failed
planner, review or diagnose run): `resolve` (env `factory`) lists and probes models,
`build` (no secrets) runs `models.rb --set/--write` + `gh-aw compile`, `propose` (env
`factory-write`) opens App PR `factory/models-*`. Admission authorizes it only with a
github-actions receipt for its head and pin-only `.md`/`models.yml` lines; ci-core recompiles
every lock. A closed bump PR is not reopened for the same change set.

Owner asks live on the source issue (owner 2026-12-22: no Decisions hub; #79 closed, its comments stay as
receipts). No ask @mentions the owner (owner 2026-12-23); `decisions.remind` posts one `@owner` reminder on an item
whose `needs:decision` label event is ≥24 h old with no owner comment since (marker names the event, never repeated). For ideas assignment admits (allowlisted author, verified red-main idea;
2026-12-17: #303 had none), `decisions` posts one card on the idea: the ask (no @mention), 1-4 lines of context (what is
being built, why it needs him, what each option changes for people), options with a one-line tradeoff each, and a
recommendation. Owner replies on the idea after the card (letter, `ok`/👍 recommendation, `no`/👎 hold, `?` pause, or
own words ≤1000 chars); reply wakes controller. Card emoji still count on next wake. Controller records one final
`Recorded your choice: X` (or quoted `Recorded your answer`) receipt beside the card, collapses the card and flips
`needs:decision` → `decision:made`. Hold, question, bad letter or too-long reply → one note on the idea. Too long but starts with a clear
letter (`**B.** …`) and has no other capital A to E on its own → that letter; else own words count again only after that note. `Decided by factory…` and `Summary for the build…` from
his account = factory notes, never an answer (#884).
`assignment-plan` runs after `decisions`: receipt and assignment share a run. Owner cards elsewhere sit on their
item too: a privacy hit pings on its revert PR or issue, a Firebase major on its Dependabot PR; a design round only for a new visual
direction or a reversal (ADR 0020). Stall notes go on the stalled item, other factory health to the #84
bot log, no @mention (owner 2026-12-22). Labels show status, never authorization
([receipt checks](THREAT-MODEL.md#credentials-and-admission)); kickoff names choice + receipt link. One rule for the boxes, `planner.owes_question`: Money or billing always asks. Data or privacy asks too, unless his
decisions on every privacy point are written down (owner 2026-12-31). High risk alone does not ask (owner 2026-12-22). Authentication box alone: factory decides (owner 2026-12-22 23:50Z); plan critic, build critic and trusted checks unchanged.
Decided already = plan's JSON `decided`: per privacy point the URL of his comment on this idea. Not next to a question: a plan asks or relies on what he decided. `decided.check` proves each before the plan is published, by the route
or by recovery: his numeric ID, unedited, older than the plan, names the point itself (two longer words in both; a bare `yes for both` doesn't). Only the paragraphs above
`Decided by factory` count. Never: the idea's text, an ADR, answers on other ideas, coordinator notes, a comment with a quote, HTML, a code block, deep indentation or struck-out words, one that ends in a question. Plan shows them
in one line, `Owner decisions this plan relies on:`, with links. `plan-critic` must have run; it reads the comments in full, a point without his decision → `Must-fix: Ask the owner:`.
Fails → `decided_source` or `decided_line` retry. Comment edited or deleted when a start is chosen → `assignment.Withdrawn`: no start, one note on the idea. Owner classes
(`decision_class`, owner 2026-12-22, narrowing 2026-12-15): `product` = brand-new product direction (never layout,
visuals or UX), `privacy` (or where real data lives), `money` (or recurring cost), `health-wording`,
`irreversible-data`, `rigor` (lowering checks, tests or review), `reversal` (undoing an owner answer or owner ADR).
Planner decides the rest, architecture, vendors, design and UX included, from PRODUCT, ADRs, design docs and
recorded owner answers (supplied by `deduplicate`), writes `Decided by factory: X (why, cites)`; plan-critic checks
each; disagreement shows both cases, pick stands unless owner class (one-way doors outside the classes too). Other
question → `planner_decides` retry; an ask without context → `decision_context`. retry. Parking rules: `AGENTS.md`.

### Design rounds

Owner 2026-12-21 ([ADR 0020](decisions/0020-factory-designer.md)): designer
role (Astra) shapes UI before plan and build; Linux only, no Mac minutes.
Guide: [`docs/design/designer.md`](design/designer.md).

- Trigger: planner sets `needs_design` (UI change, no merged `docs/design/`
  section) → `planner_followup` strips the plan marker, publishes no
  readiness, labels `design:needed`; owner or coordinator may label too.
  Planner dedupe, recovery and assignment skip `design:needed` and
  `design:iterating`; `design:approved` ignores `needs_design`. Recovery
  `resume` defers the same way (route died mid-publish).
- `design` job (no secret, `scripts/factory/design.py`): `design:needed` →
  bot task issue `factory:design` (names what lands before the idea, `upcoming.before`) + native `blocked_by` on the idea →
  `design:iterating`; at most 2 open; holds no build back (`assignment.copilots`
  skips the bot task and the Copilot PR closing it). Copilot session over and
  a new `r<N>/round.json` at head → round comment on the idea (thumbnails at
  head SHA, numbered variants, changes; no mention). Round 1 = exactly 3
  variants, later 1–3 (`bad_variants`). Bad manifest → fix code, once per
  head. Owner comments after a round → feedback relay; exact approval
  (`approved 2`; one variant: `approved`; his chat answers posted for him end in ` (from chat)`, the one suffix every
  owner-answer reader drops, owner 2026-12-24) or owner-labeled `design:approved`
  → labels, receipt, finalize relay. Ambiguous approval → one note asking
  which. Non-owner comments ignored.
- Factory judge (owner 2026-12-22): owner silent on the newest round → job
  posts `factory-design-judge:v1:<head>` on the PR, dispatches
  `factory-review` with `mode: design` (`actions: write`). Collect verifies
  bound PR + posted round at head, renders one `round.png` sheet of every
  variant (≤1.25 MP: six full PNGs got dropped as oversized, run
  51500100190), sends idea, owner comments, `flat-addendum.md`, addenda headers.
  Agent posts `Factory design pick (v1)` (Pick, Owner, Why); route keeps a
  well-formed pick or deletes it + `factory-design-judge-failed`. Pick,
  `Owner: no` → receipt `j<pick id>` on the idea (FYI) + finalize relay.
  `new direction` or `reversal` → one ask (`factory-design-ask:v1`, no
  mention) + `needs:decision`; owner answer drops it. Pick outside the
  round, failed or 30 min silent → designer's `recommend` from
  `round.json`, receipt `d<round comment id>` with its reason (coordinator
  2026-12-24); missing or broken → one ask. `d` undoes like `j`. Owner feedback after a factory pick, PR open →
  drops `design:approved`, relays, next round judged again.
- `design:owner` on the idea (owner 2026-12-29): no judge, no `recommend`
  fallback. Round comment itself = the ask (`question`: columns, light above
  dark; `factory-design-ask:v1` + `needs:decision`, put back while he hasn't
  answered). Labeled late: `j`/`d` receipt is void (`void`) → `design:approved`
  dropped, ask posted, admission `design_open` until his own receipt.
- `design-relay` (checkout-free, `factory-assign`, owner PAT): re-reads
  every input, then assigns Copilot (designer model, brief) or posts
  `@copilot` feedback/finalize/fix with a dedupe marker.
- Admission `design.gate`: `design` job binds the Copilot PR to its task
  with one bot comment (`factory-design-pr:v1`), found via the task
  timeline's cross-reference (immutable) or `Fixes #<task>`; body edits
  can't unbind. Design PR = bound, closing a task or open-design idea, or an
  unbound Copilot PR an open task's timeline references or carrying a
  `round.json`. Unbound → `design_open`. Bound: holds `design_open` until the
  owner-PAT finalize request for the newest receipt on an approved idea; files outside `docs/design/` or
  other closing lines → `design_scope`. Then normal session, critic and CI path (docs only: no iOS
  shards). Merge closes the task → idea unblocked → planner recovery plans it
  against the merged addendum.
- Fidelity (coordinator 2026-12-21; #541 drifted from #528's sparse and
  long-gap mockups): `deduplicate` supplies `design.approved_mockups`
  (receipt → round → approved variant → final main paths); a
  `design:approved` plan must map each in `design_shots` (mockup → PR
  screenshot stem; `planner.check_design`, reason `design_shots`).
  Admission: PR closing such a plan → critic requested once this head's PR
  CI run completes, any conclusion; no run or lookup error → now
  (`review.ci_running`); Mac builder's PR → now. Collect downloads that head's
  screenshot artifacts (Mac builder's: from its runs), composes mockup | screenshot pairs with Chrome,
  uploads `design-fidelity`; the critic's agent job downloads it to
  `/tmp/gh-aw/fidelity` and views each. Missing or diverged state →
  must-fix → one repair round. iOS shards wait ≤10 min grace for a
  request that now comes after them (Linux wait, no Mac).
- Real chrome: setup runs `scripts/design/baseline.py` (newest green `main`
  CI screenshot artifacts → gitignored `docs/design/mockups/baseline/`,
  `actions: read`); `chrome.css` places them (backdrop, top and tab-bar
  crops, title patch, sheet). `round.json` `baseline` must name a green
  `main` CI run (`bad_baseline` otherwise); round comment names it and flags
  newer screens.
- Rendering: `scripts/design/render.py` (headless Chrome, 402×874 pt @3x),
  `fonts.sh` (Apple SF in setup steps, never in git; fallback Inter +
  "fallback font" stamp), `pebble.css` from tokens. `tests/test_design.py`
  fails on any tracked font binary.

### Assign and merge

Read-only preflight picks one candidate per run; checkout-free `assign` job
re-reads every hashed input, then hands an idea to `builder-restart` or asks Copilot for one major review.
Queue: FIFO; `factory:unblocker` jumps the line. A major review only while Copilot has nothing but designs.
Mac builder makes all app changes (owner 2026-12-29, [ADR 0026](decisions/0026-mac-builder-pilot.md)): ideas the owner filed and the App's repairs of a red `main`, only with variable `MAC_BUILDER_STARTS` = `on`, no open `factory:halt` and no earlier build (`assignment.had_build`). `assign` hands the number and
`updated_at` to `builder-restart`, which starts it, or opens the PR of a build whose PR underneath has merged. `assignment.start_on` picks its base: newest `main`,
or the one open builder PR in its way (`ready`: `ci-core` green, nothing stops it, one level). `standing` finds builds without a PR by their commit
message, tells `builder-restart` which are dropped. The verifier refuses all other ideas. A repair starts only once
`assignment.failing` proves it: App's own unedited text, plan, job still red on an error in an app or test file. `brief` asks it again. Else
`builder-restart` says why on the idea, once per reason, and it waits for a person. Same for a planned idea no builder takes
(`assignment.left`): an idea of another allowlisted author. Same for an idea `assign` refuses for good (plan, receipt or author: selector and
verifier disagree, a factory bug); starts by itself once that is repaired, until then it keeps its place in line.
Finished work gets the next Mac (`assignment.finishing`, ADR 0026): while a PR's tests, its fix round, the TestFlight upload or a repair of `main` waits for
one, up to 3 h, no first build starts, neither from `select` nor again from `builder-restart`. `brief` names it on the page of a start by hand, the board on the idea.
No overlap (owner 2026-12-27, [ADR 0013](decisions/0013-factory-watchdog.md); `assignment.held`): plan names every file it
changes, full path in backticks. First ready idea that shares at most two app source files (`assignment.SOURCE`) with each piece of current work starts;
none clear → nothing starts, log names each blocker (code can't see a file the plan forgot). Current work = open PR (its files plus its ideas' plans; local
sessions' PRs too), what someone gave Copilot by hand, a major update it reviews, idea in a Mac build, waiting for its Mac or running, or built and waiting for its PR (its changed files). Plan without an app source
file (`ci_paths.APP`; tests alone don't count), or unreadable work → overlap while other app work runs. Not counted: `STOP` label, PR untouched for 24 h, forks, work known
to change no app file. These let other ideas pass; an idea with an own open PR (not a fork's) never starts twice. Unblocker, major keep their place. Mac builder asks the same code first. These reads stay out of the hashed grant evidence.
One idea per build (owner decision 2026-12-23; bundling from 2026-12-16 ran
twice and needed a person both times, #346, #602/#569): the verifier
refuses any other field. Admission still holds `batch_incomplete` until every open partner
of a linked host has its own `Fixes`/`Part of` line, until old bundles finish. Delivery check (ADR 0023): the critic sees each linked or batched
idea's plan, owner decision and source acceptance criteria (issue text still hashing
to its `factory-input:v2` marker; else UNVERIFIED). Its verdict ends with `Delivery:` (text after a state is fine, #699; only a bare `complete` counts, else `inconclusive`)
(`complete` = every source and plan criterion has evidence in this head's diff;
`partial`, `inconclusive`; what only a real iPhone, real push or a deploy can show
never holds it back); no section → invalid. Cut plan, criteria, decision or description, unverified criteria, or files not shown → head-bound `factory-review-partial` marker. A merge
may close an idea only on `complete` in a full review of the live head; else hold
`partial_delivery`. New head → one re-review; a
pre-`Delivery:` verdict → one re-check; both wait ≤30 min (`review_waiting`), then
the closer is unconfirmed. A verdict that holds an idea waits for green required
checks, and if it came before they went green (captures not yet there, #631) →
one re-review of that head (`factory-delivery-final`), same wait; then it acts. Copilot PR: the App rewrites only the generated
`- Fixes #N` suffix line to `- Part of #N` for partial or unconfirmed
(re-reads body, head, commits; another closer in body or commits, or any move → no
edit), then removes Copilot's Development link to N (`removeCloseIssueReferences`,
Actions token; that link closes on merge whatever the body says, #613/#612/#605).
Receipt only once GitHub's closing refs drop N; a refused unlink → one note per
head, hold stays. A hand-written `Part of #N` line on a Copilot PR drops the link the same way (`admission.part_of`, #714). `closing_mismatch` lets a demoted suffix line's leftover link
through to this gate. `inconclusive`, unlisted or vague (#605: literal `Part of #N`) → hold only;
a local PR's closer is held until its author edits it (code fail-open stays theirs). A Mac builder PR the App opened is the owner's
local PR in every such rule (`owner_identity.author`). Ready local PR held for `closing_mismatch`,
`batch_incomplete` or `partial_delivery`, or one a person gave Copilot → one note per head and reason with the way out (`admission.held_note`; #749 waited
150 min in silence); the edit wakes the controller. After a merge with `Part of #N`
the idea stays open and nothing is filed ([ADR 0023](decisions/0023-delivery-check.md)): `parts.tell` says once per part on #N what the review of the merged version and
the PR itself name as missing. `assignment.begun` → no automatic start of the rest. A person starts the Mac builder on #N again; `mac_builder.the_rest`
puts the merged parts and what they left out in its brief, `push` writes `Part of` on every later part, a person closes #N at the end.
Issue with prior Copilot assignment never starts by itself; investigate stalls manually.
Assignment live since [#29](https://github.com/changelog-app/changelog/pull/29).

`enable` admits a PR when required `ci-core` + `ci-ios` pass (`ci-ios`
skipped counts), no Copilot session running or `@copilot` request pending
(an owner push after the last session is fine, #253; `copilot_work_finished_failure` = inactive, never done: admission
waits for a later success, repair re-posts the owner's last `@copilot` request once per head, ci-ios debounce stops
waiting once ci-core is red; other end events stay held; coordinator 2026-12-18, #409), no hold label, author allowlisted,
Copilot-managed or ready Dependabot. Native merge queue
([#143](https://github.com/changelog-app/changelog/issues/143)) tests the
merge-group SHA against `main`, Linux checks only; PR branches need no update. Merge groups start no Mac job (owner 2026-12-26:
115 iPhone compiles there since 12-20, 68 passed, 47 lost their Mac, none found a failure; app PRs queued 43 min on average, 10
without it); `ci-ios` reports skipped there. The PR's own iOS round is the only one before `main`: every PR needs it passed on
its head (`ci-ios-test` + gate of a `pull_request` run) or no `TRIGGERS` path changed (`admission.round_done`); a skipped `ci-ios`
or a run by hand is no proof. Holds cancel
auto-merge or dequeue: `factory:halt`, `factory:parked`, `needs:decision`,
`factory:major-pending`, `factory:rejected`, `factory:blocked`, `blocked`,
`factory:stalled`. GitHub's closing references must equal the PR body's
`Fixes #N` lines (keyword first; text after the number is fine, #749), else hold `closing_mismatch` (coordinator 2026-12-16: #323's
prose "blockers close: #292" closed #292); factory-only PR closes nothing.
Failed queue check → PR note; head stays out. Merge group removed for
`checks_timed_out` (owner 2026-12-18, #385: a Mac wait outran the queue's 60-min check timeout; group went green
after, PR sat 4 h, went DIRTY) → re-enqueue once per head (PR marker); again → hold
`queue_timed_out`. Removed for `failed_checks` whose merge-group CI run failed only outside its tests
(`guardrail_report.infra`: setup or upload step, lost runner; #472) → re-enqueue once per head (PR
marker `factory-requeue-infra`); no runner at all → every time, not counted as that once; a test failure or infra again → `queue_failed`. Repair's queue check waits 10 min after
a removal (and on that marker) so admission judges it first. Dequeue without a
merge group (e.g. merge conflict) → readmit only after a newer push. `Blocked:` handling:
`AGENTS.md`.

Handoff contracts (factory review 2026-12-18): `tests/test_handoff_contracts.py` replays real planner and review
outputs (`tests/handoff/`) and each prompt's output template through every verifier, controller code
included (#384 titled plan, decision receipts); a model or prompt change that drifts a
format fails ci-core.

Held red (coordinator retro 2026-12-19): failed shards stopped outside their tests (setup or upload step, lost
runner, simulator host annotation) = infra; failed only in iOS tests at #414's costliest sites = flake. Coordinator
2026-12-22: job cap hit after tests passed (no test's last attempt failed, ≥1 passed; #549, #553) = infra; shard
fast-failed on its sibling follows the sibling (#552). Held →
`stop` re-runs failed jobs once per head, repair starts no round, not a red round. Run without any job (builder's
push, #909) = no round here, on board or dashboard; head whose last started run passed never stalls. Infra still red →
open or append the `factory:ci-infra` issue; flake still red → normal round. Shared (coordinator 2026-12-23; #552, #553 stalled on
`main`'s failure): every titled failing test of the PR run also failed in the red `main` run an open verified fix
idea (`factory:unblocker`) tracks → held, no re-run (same merge commit), one PR note; once that idea closes as
completed, admission updates the branch once (`update-branch`, expected head) so CI tests the fixed `main`.

`stop` judges finished CI runs, repair sees single jobs: while the head's run is open, repair asks only for a red
ci-core and never parks (#684, #679 2026-12-25: parked before `stop` could diagnose or class the failure).

Repair (job `repair`): a design (`drawn`: branch `copilot/*` + label `factory:design`) gets every round from Copilot, as below.
Everything else, `app_round`: Mac builder's PR → fix round on a Mac, two per PR; conflict its only problem → `@copilot` merges `main`,
in app source a fix round instead (`repair.for_mac`, git merges both in job `stop`); either counts as a round. No round left, switched off (`MAC_BUILDER_FIXES`), ended without a new version (its Mac said why → at once, linked; else after an hour; only the review disputed → next review instead), idea closed or
rejected, failed in the merge queue, or last Copilot session died → bot note `Held: …` once per version, with reason and way on
(`factory-held:v1:<head>:<code>`; board: "Stopped, needs a look by hand" or "a fix by hand"). PR someone gave Copilot by hand: merge of `main` only, else held.
A person's own PR: admission's notes.

Repair request and diagnosis round quote every failed test of both shards (annotations; no exit codes or sibling stops),
and say whether CI stopped early. A shard with both a machine message and a real failure = red round.
Stall on a list fast fail cut short (#679) → one restart per PR: `factory-full-list:v1` note, label off, admission updates
the branch (as for shared failures), rounds, diagnoses and repair requests count from the note. No new head within 1 h
(update refused) → goes on with the list it has.

Repair: second red CI round → `stop` dispatches gh-aw `factory-diagnose`
(build critic model, read-only file tools, threat detection). Evidence = one artifact: whole failed-job logs, UI trees,
annotations, diff, repo at the head (no links, hidden files or pictures), all data, nothing from it runs (packed excerpts
lost the decisive line: #296, #313, #409, #602, #679). Fix only in test code → says whether the shipped app has the fault (#733).
Verified `Factory diagnosis (v1)` comment (Root cause, Fix, Check; any label ending and Markdown inside, `@` only in code: #684's exact
fix sat in a code block and was deleted; `unknown` counts, it names what the agent lacks,
#679) → on a design repair links it in one owner `@copilot` round with the failed jobs and artifact, and that
head gets no generic nudge; on an app PR it is there for whoever fixes it. Failed or malformed diagnosis, or none within 30 min → asked again, also when it already
stalled the PR (label drops first, so conflict repair can run) or repair parked it before `stop` saw the red head (#684).
Fix worked, another test red on the new head → its own diagnosis (both heads' failure annotations must name tests, one of each earlier list now fixed; max 3 per PR;
#679). Every named test still red or the third diagnosis failed →
`factory:stalled` + PR notice, no @mention. Head whose failed checks are all Xcode compile failures (`** TEST BUILD
FAILED **`) = no red round, no stall; the builder's PR gets its fix round. Not when every red run on that head (by run and attempt) started before its unedited repair park
and the diagnosis was asked after the park: same failure, one stop (#602 2026-12-24). Conflicting head (`dirty`, <3 conflict nudges): no diagnosis or stall; conflict
repair first, merge = new head (coordinator 2026-12-18; #409 stalled on stale red). Bot stall or repair park clears itself (+ one PR note) once the head is green on CI
finished after the hold: newer green head or green re-run (coordinator 2026-12-18; #313, #366
waited 8.7 h, 3.0 h for a hand). A bot stall also clears at once on a head the factory never judged red (no
round marker, not the diagnosed head: pushed after the stall), so its red CI gets repair (#602 2026-12-23).
Owner-applied holds and `factory:halt` stay. Parks and stalls from before #311 get the same one
diagnosis (parked stays parked until it is ready) (coordinator decision
2026-12-16, measured: about 8 hand nudges on 12-15; owner 2026-12-22: owner is pinged only by an owner-class
ask on its source item). ci-core test `test_target_sources`: a `Stem+Part.swift` beside a
`Stem.swift` listed explicitly in a `project.yml` target must be listed too
(#291). Run red only
from failed or timed-out jobs; jobs cancelled before any runner = automatic
re-runs every 5 min until they get one, the head changes or the PR closes or is halted (Actions token; PR note on
retries 1, 4, 7, …; main runs: bot-log note); never a round or stall (coordinator 2026-12-25, #719: was 6 h per run).
GitHub allows 50 re-runs per run; then none is asked for and notes stop (open, unparked PR: 4 h stall note follows). None on a
conflicting PR (needs a new head) or a hand-parked one (green can't unpark it) (coordinator 2026-12-24, #651, #598). Same for the newest `main` push CI run, also when
only a release job (`testflight`, `qa-tour`, `build`) starved beside a real
failure (coordinator 2026-12-16: TestFlight sat behind a red qa-tour), and for the newest older push whose release
job starved behind green pushes with `testflight` skipped (coordinator 2026-12-24: #642's push hid run 51469384639;
an upload, failure or running push stops the look-back; `latest` skips a built commit), and for the newest
`CI full suite` dispatch
(coordinator 2026-12-23: run 51289394163's `ci-ios-test` never got a runner; only its failed jobs re-run, never a
fresh suite). Owner-PAT
nudge: one per head, two per PR (red CI incl. a job timeout, failed merge group);
names failed jobs + first 5 failure annotations (≤700 chars each) + the run holding
`ci-ios-failure`; round 2 adds "The previous attempt did not fix this failure.";
never during an active session; then PR parked;
green + CLEAN new head (or DIRTY, conflict budget left) unparks itself next wake (a parked head pushed after the park
still gets runner-starved jobs re-run, same gap, never a round; #605 2026-12-23); green = REST `clean`,
or not dirty + `mergeable` + required CI passed (#296: green draft read not `clean` 11:35-11:44Z). Conflict: own budget, one nudge
per new `main` SHA, 3 per head (#328: 3 resolved, then silent), never parks. No other
reruns, stuck-session restarts or date-based resumes; investigate manually.

### Privacy scan

Controller `privacy` job (env `factory`) scans every push to `main`: added
lines, touched paths and commit messages of `before..after` against
`FACTORY_PRIVACY_DENYLIST`; each pushed author and committer email must be
`*@users.noreply.github.com` or `noreply@github.com`. Output = boolean;
matches and addresses never logged. Second step reads each commit of the push the same way: a merge only for what it adds
itself, text `main` already had left out. Term only there → one halted issue, no revert, nothing named
([threat model](THREAT-MODEL.md#privacy-hit-response)). Hit in the first step → `privacy-revert` (env
`factory-write`, App token) opens `fix/privacy-revert-<sha>` restoring the
pre-push tree, labels it `factory:halt` + `factory:privacy`, posts one
card "privacy check failed" (no mention, `needs:decision`) on that PR. Owner reviews and merges the revert. Residual:
content public until revert merges; no PR-time privacy or scope gate.

### Dependabot

Config: `.github/dependabot.yml`. gh-aw lock files excluded: change their
pins only via pinned gh-aw recompile. PR CI `dependabot/fetch-metadata` (SHA-pinned,
read-only) = hint, not authorization. Controller verifies the signed
Dependabot commit, then labels from `main` (credential isolation forbids
`pull_request` write tokens). Patch/minor → normal admission. Major →
`factory:major-pending` until Copilot reviews that head; release notes
untrusted; old review cannot clear a newer head. Owner decision 2026-12-13:
Firebase SDK major → one card on the Dependabot PR per head (owner 2026-12-22: was #79); 🚀 → Copilot review → ready; 🎉
or no answer → stays `needs:decision`. Live assignment isolation coverage
dropped with isolation canary ([#168](https://github.com/changelog-app/changelog/pull/168);
[#28](https://github.com/changelog-app/changelog/issues/28) closed, not planned).

### Bot log and stalls

Owner 2026-12-22: #147 Factory status retired (closed; he didn't use it). No status body. Closed
[#84](https://github.com/changelog-app/changelog/issues/84) is the bot log (`watchdog.LOG`): drill
stages, daily nightly/QA/flakes lines, main-run re-run notices and the weekly digest
(PRs stopped after two red CI rounds, merged guardrail changes, ruleset drift, token expiry date). Mac-min per PR:
the board (`flow.mac_minutes`): within a run, a re-run's copied passed job counts once and shows no wait; other runs and
no-runner attempts all count.
Nothing there needs the owner; lines code reads back (drill, flakes,
dedupe markers) live there too. Token renewal is its own owner ask: one bot issue labeled `needs:decision`, 14 days
before `FACTORY_ASSIGNMENT_TOKEN_EXPIRES_ON`. Retro files no proposals. Compare agent docs and README status with
merged work; batch README updates in one PR with `humanizer`, manually: retro has no approved PR publishing credential.
[Stall decision](https://github.com/changelog-app/changelog/issues/102): one note on the stalled item itself, no
@mention (owner 2026-12-22; was a #147 line, before that a #79 card), for the oldest eligible item after four hours
without progress; while that note is the item's last activity it is not noted again and the next oldest gets its
turn; ideas with an open native `blocked_by` are skipped, planned ideas
behind other builds (a Mac build runs, a moving builder PR is open or
closed under four hours ago, so the next wake can start one) are skipped, and
an idea with an open PR that closes it is measured by that PR.

### Flow metrics

[ADR 0021](decisions/0021-factory-flow.md). `flow_fetch.py` reads (flags, times, titles, cause codes; no comment or
annotation text), `flow.py` derives; both consumers share them.

- Facts. PR → idea links = GitHub closing references + `Part of #N` lines, same repo. Stage, first match: Shelved (closed not planned),
  Shipped (closed completed + merged linked PR; open idea never Shipped, reopen wins), Done, no PR (closed completed,
  no merge), Merge queue, In CI (run in progress), Fixing (last round red, `factory:stalled`, or Copilot back on a red
  PR), Building, Built, waiting (Mac build pushed, no PR, not dropped), Planned, Design, Idea. Merged + lead time only with a merged link. Round = PR CI attempt whose run
  conclusion (per attempt; earlier attempts from the attempts API) is success or failure. Mac minutes = occupied:
  `xcode-*`/`macos-*` jobs with a runner, Mac builds + PR + merge-group runs, same total in both views; unacquired jobs counted apart. TestFlight = merge's
  main push run (same SHA, else first push ≤10 min after); skipped = no app change; cancelled = next upload; build =
  run number. Canaries (`flow.CANARY`) out everywhere. Where time goes (filing → merge): first active of
  `flow.SEGMENTS`; upload to TestFlight reported apart. Before the build starts, Blocked (`blocked by` link to an issue
  open at that moment, same repo) and On hold (`flow.IDEA_HOLDS`) rank above Seat wait and Planning: no free turn would
  start the idea. Planner and review time = run named in their comment (`flow_fetch.AGENT`) to that comment; design
  request names none: filing to that label, if a planner run started with the idea and still ran. Design = a design label
  on, idea not held. Mac wait counts jobs no Mac took.
- Mac builds (`Flow.builds`, runs of `mac-builder.yml` by title): building. Once an idea had one, `factory:parked` holds
  only up to the plan; no stall while a build runs or its PR is open (`Flow.in_hand`). Branch `mac-builder/<idea>-<run>`
  (not a fork's) links its PR, Project too. After the idea closed = replay: not that idea's, whatever its PR says; still
  in Mac usage.
- "Right now" (`Flow.step`, in the record as `now`; open ideas, and open PRs with a card of their own: `flow.OWN`, off-factory and
  Dependabot): what it waits for + who moves it on, same words on Project and dashboard (ideas only there). First match: owner's answer, Mac build going on (its Mac job says if one is free; `Fix round k of 2` from the
  factory's comment), hold (`factory:parked` on a built idea with an open PR: none; on that PR: always), stuck, open PR (merge queue, Copilot, tests waiting for a Mac or on one, review asked and not answered, red, other tests), build
  waiting for the PR underneath (`Stands on` line of its commit), design, merged part (`flow_fetch.FACTS` `part`: what its review said), build over without a PR, open `blocked by`, same app
  files as current work (`flow_fetch.same_files`: `assignment.start_on`'s own reason, as in the controller log), build that got no Mac and doesn't start
  again by itself (`builder-restart` gave up; next start refused = planned, as if never built), line. The factory repairs no `OWN` PR: red, `must-fix` or a conflict there → "needs a … by hand". Inputs
  beyond the stage: `flow_fetch.FACTS`, markers of factory comments. Unsettled → "being checked" / "the factory checks". Display only. Known
  gap: no event says when a CI job gets a Mac, so "Tests wait for a free Mac" and "Waits: the next Mac goes to …" can stay until the next update.
  TestFlight upload and test runs on `main` have no row; that last line names the upload while it waits.
- Private org Project, pinned (`project_sync.NUMBER`; title or visibility wrong → stop): `factory-project.yml`, one
  concurrency group, never on push. Every run reads changes since the last successful run started, never its trigger:
  a replaced pending run loses nothing.
  - Update (`project_update.py`): controller's last job `project` (`project_wake.py`; dispatch only, no secret; after
    the wake's jobs) starts it when a stage input moved at or after the newest sync start (no slack: a handled change
    never replays) and no sync waits; failed run → 10 min backoff; enabled, no halt. Stage inputs
    (`project_wake.changes`): stage issue events (labels in `project_wake.LABELS`, Copilot assignment, close, reopen,
    merge, queue, draft, Copilot work, `blocked by`), new issues and PRs, factory comments with one of `FACTS` or a review, PR and merge-group CI runs and Mac builds of open planned
    ideas started, re-run or finished. Mac build queued, started or over → `factory-project.yml` starts the update itself
    (`workflow_run`), no controller wake. Rows: changed items + same-repo closing and `Part of` links both ways,
    two rounds (batch partners) + every open idea and PR; current state; each path read once; CI runs of open PRs, jobs of those not over and of open ideas' unfinished or failed
    Mac builds; writes Stage, Kind, dates, Right now; ≤`LIMIT` rows, rest to the full run. No Project scan, CI history or costs.
  - Full: `daily` = cron 13:07 UTC, else `project` once no full run succeeded since 13:00 UTC (retry ≤ hourly); a
    `daily` run stops if a full run already succeeded since 13:00 UTC, so cron + fallback never both scan a day.
    `full` = manual dispatch, always runs. Items: ideas, every PR, open `needs:decision` items. Order: asks → open or incomplete rows → terminal rows changed ≤26 h, pending uploads → history newest first
    (`HISTORY_SHARE` of cap). Per 10-item chunk: read, add, write; Stage written last; unreadable runs keep last-known metrics. Zero progress
  with backlog = red. Step summary: counts only. Errors log codes only. Views reconciled by name
  (`updateProjectV2View`); Board and In flight = open ideas + `OWN` PRs; one without "Right now" gets it after the title, his other columns stay; roadmap dates + charts have no API.
- Recovery incidents. Each human-identity action (`flow.interventions`) gets a class (`flow.CLASSES`) from evidence:
  recovery (steering or commits on a held/red PR, unlabel of a bot hold, re-run of a failed attempt, manual dispatch
  (a server deploy only when the attempt before it had failed, a Mac build only when that idea's one before had, else
  delivery),
  off-factory PR fixing a held item), owner input (decision answers incl. emoji receipts, owner holds), relay
  (flagged agent post), off-factory delivery, automation side effects (merge closures, PR-creation and controller assignments), unknown. `flow.Incidents` groups recovery by item lineage (off-factory fix joins the held
  item; re-run joins its PR) and closes on a green round, merge or close; a later failure opens a new one. Owner-token
  factory comments end with a recognized `AUTOMATION` marker. Counted from 12-14 (old workflows dispatched as owner).
- Local dashboard (`flow_dashboard.py` + `flow_front.py` + `flow_page.py`, Plotly pinned): renders locally, never
  committed. First screen (`flow_front.py`): pace vs week before, ideas shipped, hours per shipped idea in six groups,
  every open idea with its "Right now" line (what only the owner can move, then what a person must restart, then closest to shipped); Days (local) or Hours (rolling 24 h). Rescues never green with missing reads, stuck work or no
  shipments; missing reads said outright, then no green hours and no claim where time went. Nothing shipped → no hours.
  Step start without an event → "–". Newest open PR stands for its idea. Rest under "All charts". There: last 7
  complete UTC days for tiles and charts, today shaded partial, data-read time, no green zero with missing reads,
  aging stalls or no shipments. Cache private (0700); `flow-local.sh` refreshes with installed code, moves code only on
  `update`; `install` keeps `serve` running: same page on 127.0.0.1 with Refresh button, refreshes on opening when data
  is over an hour old.
- One idea on the served page (`flow_idea.py`), owner 2026-12-27. `GET /ideas` = numbers and titles, `GET /idea?n=&with=`
  = one fragment; both need the page's token. Spans = `Flow.segments(parts=True)`, chapters sum to filing → merge. Mac
  build split by job steps (`jobs/` cache) and `flow_fetch.build_steps`: zip file times = ends; starts = log name, before
  #794 the agent's command list. Cached in `builds/`; files gone after 14 days → tests count as writing, page says so.
  Jobs of running PR tests and builds are kept too, read again each refresh.
  "Before" = middle half by lead time of ideas merged in the 7 days before `flow_idea.CHANGE` merged, builder ideas out;
  Mac builds before = own average.
- Credits section (`flow_credits.py`), owner 2026-12-26. Local logs `~/.copilot/session-state/*/events.jsonl`: only
  `session.usage_record` lines, never prompts or answers → exact credits per request, shares, days, trend. Account
  (`copilot_internal/user`) → used, left, reset; counts lower than logs (reason unknown), never added to them. Its share of
  the month's logs scales the pace of the last 3 days to the forecast; first 5 days of a UTC month use the last known
  share. Account unreadable or still showing the past month → no forecast. >1% log entries unreadable → no forecast, no
  trend, said on the page.
  Factory agents: comment footers `~N AIC · ⌖ ~N AIC` (agent + detection, rounded up). Copilot's own builds: no figure,
  page says so. Coordinating conversation = gave tasks to a session of this repo (app's `data.db`, read-only). "Loading
  again" = stored tokens the last request already had. Other projects: "Everything else", never named; task without a
  checkout whose coordinator also leads another project: same.
- By model (`flow_credits.models`), owner 2026-12-26. Prices from the logs (`costPerBatch / batchSize` per token type, last
  90 days), no fixed list. Two prices at separate request lengths → normal row + row for long requests, limit = middle of
  the gap seen; overlapping lengths → price changed, later one counts. Last column: tokens of the last 7 days at each price
  ÷ same at the most used Opus; hourly storage counted at the 5-minute price for all (few models log an hourly one). No
  loading price logged → input price. Factory agents left out: credits, no price.
- Change markers (`flow.markers`): merge of a PR titled `feat|fix|perf|refactor(factory|ci):` or `ci:` / `ci(…):`
  (`flow.FACTORY_PR`), from #717 on. `.github/factory/changes.json` (`at`, `pr`: null, `label`): events without a PR, plus
  PRs listed by hand up to #717. No PR edits the file for itself: two open ones would always conflict.

### Missed-wake drill

Owner 2026-12-23: daily docs canary, weekly iOS canary and #84 autonomy gate
([#153](https://github.com/changelog-app/changelog/issues/153)) retired. Gate
never passed: needed 0 owner interventions in 72 h; coordinator writes as
owner (342 counted). Proof = real ideas; stall notes and red-main fix ideas
catch regressions. Kept: weekly missed-wake drill (no AI, no Mac). Arms on
the week's first backup wake; next event-triggered run skips its sweep;
first resuming run logs `recovered` + event + gap on the #84 bot log.
Recovery bar 25 h (ADR 0013).

### Builds

`CI` runs `ci-core` on PRs, merge groups and `main` pushes, `ci-ios` on PRs;
completion wakes controller. Required `ci-ios` (ubuntu) passes only when each macOS job with selected areas did.
UI test budget: [ADR 0025](decisions/0025-ui-test-budget.md). `scripts/screenshot-sets/*.json` is the registry: `area`,
`minutes`, `tests`, `paths`, `light` and `dark` picture names. Every UI test has one entry; a set with pictures names
the one test that takes them; an area can have several sets (all pinned by test).
`ci_paths.areas`: a PR selects the areas that claim its paths and those whose pictures its closing issues' plans
(factory bot comments) name. A screen's file belongs to its own area, not to all that picture it (ADR 0025; some of Today's shared files: two). UI test files
have no claims: an edit selects the area whose tests use the edited function, property or type (`ci_paths.users`: a
function where it is called), the shortest of several, plus Today when none has a picture. A line in none of them says
nothing; a patch that is missing, cut short or doesn't fit the checkout edits everything in its file. Unclaimed: no
picture for unit tests, Core, project files and app files that import no UI framework; Today for the rest. No file list
from GitHub → every area.
`ci_paths.since`: after a passed round of the PR, only areas whose files changed since the last passed one ([ADR 0025](decisions/0025-ui-test-budget.md)).
GitHub's difference of the two versions, only files the PR touches, plus those of them `main` changed too, merged in or not. App code among them →
the plan's areas too. `paths` hands the other pictures of that round to the review as artifact `quick-log-screenshots-earlier`; an owed picture it
lacks → its area runs. Doubt → all touched areas.
`ci_paths.built`: a PR the Mac builder made runs unit tests only; review gets the pictures of all its builder's runs, newest of each (`review.builder_pictures`, ADR 0025).
`ci_paths.shares`: setup 16.2 min (+5 with the layout suites) + `minutes` ≤ 75 → all on `ci-ios-test`, main's full suite too, else the longest
areas go in turn to the job with less; the widget editor runs after the widget faces, in the same job.
`ci-ios-test` adds unit tests and, but for a Mac builder's PR, `EveryRound`. Two of the suites draw every widget and Live Activity state (5 min):
they run when a PR changes what they draw (`ci_paths.LAYOUT`; after a passed round, since then) or GitHub gives no file list, else only in main's full
suite. Update `minutes` when a test grows.
Both run `scripts/ci-ios.sh`: build, boot, unit tests (`ci-ios-test`), UI tests, widget editor. Same signing
in both, for the App Group. `MainOnly` runs in the full suite, and on a PR that edits its tests or a helper only they use.
`ci-ios.sh extract` stops on a picture that is missing, repeated or from another test than its set's, on a missing later
page the plan names (`paths` output `planned`), and on a gap in pages; `shoot` fails a test whose screen never shows the
mode it is named for.
With the widget faces run the QA tour's two `widget-redacted-*` steps, light, red on failure (2026-12-25: nothing else
checks what hidden widgets speak, #631 nearly shipped a leak); dark ones stay in the tour.
Setup is mostly the first-boot data migration, ~7–11 min (runs 49780087643, 49794305943). UI tests 6–10 min after the
build can freeze 90–400 s after a save (run 50679067605); the retry absorbs it, and the failure artifact keeps the app
log to name the cause. Factory failure handling (nudges, diagnosis, timeouts,
starvation, re-queue) reads the shards; the gate only mirrors them.
Invariant: a shard the gate needs has no `continue-on-error` or `strategy`.
Red PR shard uploads XCTest failure screenshots, UI hierarchy text and the app's log as `ci-ios-failure` /
`ci-ios-screens-failure` (7 days). PR capture uses the image phone (never ran
this app), builds, then boots and tests while migration finishes. Migration beside the build slows the build: a
`bootstatus` wait took it 1.2 → 5.9 min (run 49777291030); booting during it (step 2) 2.6 → 11.6 min, first test
9.3 → 16.7 min (run 50590962621), so step 2 was reverted. Owner 2026-12-15:
factory/docs-only PRs skip ci-ios: job `paths` skips it
when no changed path is in `TRIGGERS` (`scripts/ci_paths.py`: app, widget,
shared, tests, Core, `project.yml`, `Package.resolved`, `ci.yml`,
scripts ci-ios runs; pinned by test); any doubt runs it. Waits, holds and the TestFlight pick live in
`scripts/ci_flow.py`, outside `TRIGGERS`: editing them costs no Mac (coordinator 2026-12-23). PR shards wait
on ubuntu `paths` (retro 2026-12-17: 878 Mac-min/2 days on superseded pushes): 4 min,
then while Copilot's session still works (≤60 min); a newer push cancels the run
before any Mac. Session check fails → start. Owner 2026-12-18 Mac budget: then `paths` waits for
this run's ci-core (≤20 min); red → `core=failed`, both shards skip and gate `ci-ios` fails naming
ci-core (12/191 PR runs took a Mac with ci-core red: 171 Mac-min/day). Owner 2026-12-18 (Mac contention: last 10 app
PRs, 46% of 3,392 PR Mac-min on rounds not green; a must-fix push cost a full round on most): then this head's
pending build critic (≤30 min, `review.WAIT`); must-fix → hold for the fix push, which cancels the run (≤75 min in
all, then start); no request yet → wait ≤10 min after Copilot's session end for one (coordinator 2026-12-18: request
trails the end, median 3.9 min, p75 8.2). After the owner's one fix round (`factory-review-fix` on an earlier head)
no wait at all, not even for a later request or must-fix: no fix push can follow (throughput review 2026-12-21 item 2;
#631 bc3d5a87 waited 75 min, coordinator 2026-12-23); a round posted for this head waits as above. Sensitive PR: a round
per must-fix, so the wait follows this head's own review: first, or second before the tests (see `before_tests` above; same
limits, but its 10 min start with the wait, right after ci-core). Never for a later review, approved mockups, once the last
review was asked (`ci_flow.critic`, `waited`). Critic failed, timed out or never asked → start. Same checks on the final head.
`supabase/`-only PRs skip ci-ios (not in TRIGGERS); `Packages/` runs it.
Merge groups run no iPhone job (see the queue above). Main pushes run `ci-core` + `testflight` only. Full suite (every area; one Mac, two once `ci_paths.shares` says so) = ci.yml dispatch
`suite: full` (title "CI full suite") from the controller's autonomy wake (`autonomy.dispatch_full`, sweep or main CI
wake; Actions cron is unreliable): ≥2 h after the last full run (≥12 h while `.github/factory/drain.json` exists: owner
B, [#79 comment 7925401172](https://github.com/changelog-app/changelog/issues/79#issuecomment-7925401172), was 6 h), only when main changed TRIGGERS since it, never while
one runs; per-shard concurrency keeps one. A due run waits while a PR shard waits for a Mac, at most
6 h past its gap (`FULL_YIELD`; so ≤18 h in drain; it held 0.6–0.7 of 5 Macs while PR shards queued). Red full run → fix idea naming
the commits since the last green run;
`testflight` never waits for it.
Each walk seeds its own synthetic journal and names the serious failure only it finds, in the comment above it. `shoot` takes each picture
in light and in dark on the way (`QuickLogUITests/Shots.swift`). `QuickLogUITests/Screens.swift`: one place per screen to open, reach and read it,
controls by accessibility identifier. `Waits.swift` replaces XCTest's waits, which sleep a second before looking.
Every shard test call runs through `scripts/xcfail.py`. Fast fail (coordinator 2026-12-19, owner test-time plan step 1)
only until a PR's first red iOS round: stops (SIGINT; partial xcresult kept) at a test's last failed attempt (2 with PR
retry, else 1) or once the sibling shard failed (`actions: read`), annotates `Fast fail: <test>`. Earlier red round = a
failure artifact from another run (or attempt) of the branch (7 days). After it, and on main: every test and later test
call runs, shard ends red, `xcfail.py report` annotates once per shard: `Tests failed: <all names>` + the first 7
assertions (GitHub keeps 10 per step). Stops only at 5 failed tests per call (app crashing at launch; on main 20, or one and 95 min since the first call:
one repair gets all, [ADR 0025](decisions/0025-ui-test-budget.md)) or a crashed xcodebuild, and says so.
Lookup doubt → every test. Why (coordinator 2026-12-25, #679: four failures, one per 2–3 h round; Copilot can't run the
app). 55 red rounds 12-20 to 12-25: fast fail saved ~2,640 Mac-min; ≤8 later rounds (680 Mac-min) failed on a test the
round before never reached; first rounds saved 1,147 of it.
Evidence (coordinator 2026-12-23: Copilot cannot run iOS; 6 of 21 named red rounds repeated the same test): each
failing test also gets one annotation, file:line + last assertion (XCTest or Swift Testing, parameterized `with N
arguments` too; #602). A multi-line thrown error keeps its first line plus `Subtree:` labels from its element dump, no
SpringBoard icons (#585: "Could not place small" named no cause; the widget's labels did). UI test classes extend
`EvidenceTestCase`: on a failure it attaches the screenshot and UI tree (`ci-ios-failure`) and appends
"Visible: <first 25 labels>" to the assertion; stalled accessibility (UI query timeout) → screenshot only.
`ci-core` runs `swift test` and the Python tests through it too, no fast fail: one annotation per failed test, first 7 (#835: a fix
run's brief said only "Process completed with exit code 1"). A compile, lint or Ruby error still shows only in the log.
`ci-ios-test` runs CoreAppTests alone first, same build,
boot and retry: a red unit pass, Swift Testing included, ends a fast-fail shard in minutes (throughput review 2026-12-21 item 3;
run 50705471833 printed one at 01:31, UI tests ran to 02:03). Drop the split if green overhead beats the catches.
Owner 2026-12-18 (10 of 14 merge-main conflict
pushes hit `tests/test_ci_ios.py` or `ci-ios.sh`, 2 `qa-tour-steps.json`; each a Mac round): a PR capture set is one
file `scripts/screenshot-sets/<set>.json` (above); QA tour expected steps live in `QATour/steps/<first word of the
step id>.json`. Adding a set or steps edits no shared list.
TestFlight proof
(coordinator 2026-12-15; owner 2026-12-26): job `proof` walks the push's queue merges (first parents back to
`github.event.before`): each PR head passed its own iOS round (`ci_flow.round_passed`) or changed no `TRIGGERS` path. An
untested PR under a tested one, a commit that is no queue merge, or doubt → no proof. `testflight` uploads only with it (one
at a time, newest pending wins), beside the main full suite (coordinator 2026-12-19: a dark or AX5 glitch may reach
one build). No proof (1 of 60 main pushes) → no upload; next proven push uploads. Gate `ci-ios` skips main.
`proof` also prints `app` (owner, [#79 comment 7904776029](https://github.com/changelog-app/changelog/issues/79#issuecomment-7904776029)):
`false` only when GitHub's compare of the push (`github.event.before`...SHA) lists no `ci_paths.APP` path (target
sources, Info.plist, entitlements, privacy manifests, assets, xcconfig, Core, `project.yml`, `Package.resolved`,
XcodeGen pin, `testflight-upload.sh`) → `testflight` skips: same binary as the last build (34 of the last 60 pushes).
Missing or zero `before`, a non-ahead compare, ≥300 files, an API error or no output → upload. A `ci.yml`-only toolchain
change uploads with the next app merge.
Latest wins (owner 2026-12-22: "by the time we get [a Mac], we should just upload the latest change"): the job that gets
a Mac runs `ci_flow.py latest` first. Newest main push run ahead of its SHA with `proof` tested + an APP change over
its whole push (from the next older main push run's head, as its own job's `BEFORE_SHA`; none → no proof; one
push can bundle an app merge under a docs merge) → checkout and build that commit (invariant: only the pinned `target` step may name the ref). A
successful upload ends with step `TestFlight uploaded <sha>`; a later job whose pick already has one exits green in
`testflight-upload.sh` after the settings check ("Superseded by TestFlight build N"). Non-app pushes never become
the pick. API error or empty pick → this run's SHA, upload. Build number = this run's number; uploads stay serialized
in run order.
Red `main` CI (owner test-time plan A, coordinator 2026-12-19): newest verdict per `ci-core` (push), `testflight` (push; red
only when the app didn't build, by its log (`autonomy.unbuilt`): the first build of two merged PRs together, owner 2026-12-26; signing, an Apple account, export,
upload or a lost Mac don't count),
`ci-ios-test`/`ci-ios-screens` (full-suite dispatch) and nightly CodeQL `build` (coordinator 2026-12-21: red 2 nights
unseen; red only on a compile step, a finding opens no idea; idea titled "CodeQL build (Xcode 26.6)", Xcode
26.6 compat only); superseded never-started jobs and CI infra (`guardrail_report.infra`) don't count. Controller `autonomy` (main CI wake or sweep) opens one App `factory:unblocker` fix idea naming the commits
since the newest run where those jobs passed (owner 2026-12-20; exact shape verified; one open at a
time, never twice per SHA) + one bot-log line; assignment takes it first, for the Mac builder ([ADR 0026](decisions/0026-mac-builder-pilot.md)).
All its jobs green again, no open PR or build for it → `close_green` closes it and names the run, before `autonomy` looks for the next red one.
Owner 2026-12-18 Mac budget:
`build` (Swift CodeQL + unsigned artifacts) and `qa-tour` run nightly on main tip: the controller's
autonomy wake dispatches ci.yml once per UTC day (Actions cron is unreliable) and posts one bot-log line
per day when `build` and `qa-tour` have not both passed in 26 h (a 60-min cancel or failure counts as missed); a sweep wake also posts
one bot-log line a day: last passing QA tour (factory review 2026-12-18); controller job `flakes` (sweep wake) posts one bot-log line per day of first-attempt
XCTest failures in ci-ios shards, retried or not, costliest sites first (factory review 2026-12-18); ubuntu `release-gate` skips one that already passed on a re-run.
They were 881 + 542 Mac-min/day per push.
Owner drain 2026-12-19: while `.github/factory/drain.json` exists, `release-gate` skips every qa-tour job
and the full suite runs every 12 h, not 2 h; CodeQL `build` and testflight still run. The nightly alarm
needs only `build`; the bot-log QA line starts "QA paused (owner drain since …)". Delete the file when no open idea is
left but parked ones, or on the coordinator's word.
Artifact proves compile only. Owner decision 2026-12-14: `testflight` job (CI, after
tested-tree proof, `main` push only, env `testflight`) archives unsigned, ad-hoc signs
each bundle with its target entitlements, signs at
export with cloud-managed Apple Distribution via App Store Connect API key
(no registered devices needed), then inspects the exported IPA. App and widget
need production push and the shared App Group; only the app needs Sign in with
Apple. The app's default Keychain group must be its own, and its Info.plist may name no other
([ADR 0028](decisions/0028-encrypted-shared-logs.md)). The app's bundled sync settings must match the release environment.
CI uploads that IPA, build number = run number. Internal testers get it as before; `testFlightInternalTestingOnly` false
since 2026-12-31, else no external group takes it. altool app ID: optional
`vars.ASC_APP_ID`, else App Store Connect API `GET /v1/apps?filter[bundleId]=` with the same key
(JWT via `openssl`, token on curl stdin); ≠1 exact match → red. Runner literal `xcode-27`
+ Xcode 27.2 (iOS 27 SDK; vars expression 4× unacquired 2026-12-14). Missing setting → `::error::` naming it, red; no
readiness gate (2026-12-17: unset `ASC_APP_ID` skipped builds 1298–1341 green). `vars.SENTRY_DSN` is optional: empty or no
Sentry address → build without reports. After the upload `scripts/upload-symbols.sh` sends debug symbols to Sentry; can't fail the job. Install: [owner setup](OWNER-SETUP.md#install-changelog-with-testflight).

External group (owner 2026-12-31, from chat: friends get every build without a click): `testflight-external.yml`, Linux, env
`testflight`, after each finished `main` push CI, hourly cron (arrives every 5–8 h) and by hand. Off while
`vars.TESTFLIGHT_EXTERNAL_GROUP` is unset: one line, green. Each run looks once (`scripts/testflight_external.py`), never waits:

| Newest processed build that isn't internal-only | Run does |
|---|---|
| Not submitted | Notification on, What to Test if empty, submit to beta review, then add to group |
| It or an older one in review | Adds that one to the group if missing. Newest follows after the review, builds in between skipped |
| Apple's limit: one per version in review, six per 24 h | Nothing, next run |
| Older than the group's newest | Nothing, never submitted |
| Approved and in the group, or rejected | Nothing |

| Only the owner can solve it | His issue closes when |
|---|---|
| Newest finished review is a rejection, also while a newer build is ready or in review | Newest finished review is an approval |
| Test Information missing, no or two groups with the name, unknown refusal | A run gets past it |

A build just uploaded is still processing when its own CI ends, so a later run takes it. Owner issue: `needs:decision`,
marker `testflight-external:v1:<problem>:<build>`, none while that problem has an open one or the owner closed one for the
same build; the job drops the marker when it closes one, so a problem that returns is told again. Network errors and Apple
outages: one line, next run. Never red; `main` and uploads don't depend on it. Apple documents no refusal codes: they come from public projects'
recorded answers, an unknown one is told once, code in the log. Owner steps: [send builds to friends](OWNER-SETUP.md#send-builds-to-friends).

Xcode (owner decision 2026-12-17: iOS 27 only, iOS 27 SDK; uploads got ITMS-90725 on 26.5):
every app-running macOS job (shards, `qa-tour`, `testflight`) runs on literal
`xcode-27` with `DEVELOPER_DIR` = Xcode 27.2; `scripts/require-xcode.sh` fails red when the
pinned Xcode or its SDK major is missing, never the image default. Only `build` (Swift
CodeQL) uses `macos-26` + Xcode 26.6. Simulator picks require an iOS 27 runtime.
`workflow-invariants.rb` rejects an unpinned macOS job or a dynamic runner.
Linux (`ci-core`, Copilot setup, `.swift-version`) has that Xcode's Swift, 6.4.2: `workflow_invariants_test.rb` fails when only one
of them is raised (2026-12-29; 6.2.3 before refused code the Macs had compiled, #892). So no PR check compiles Core with Xcode 26.6's
older Swift: only nightly `build` does, red opens a fix idea (below). `swift-tools-version` stays 6.2 for it.

Mac builder ([ADR 0026](decisions/0026-mac-builder-pilot.md)): `mac-builder.yml`, owner's account only, by hand or by the controller with his token. One agent
builds a planned idea on a free Mac: first build while it writes, quick looks at the spot in question, then lint, the
unit test classes it names and the idea's own screen test once at the end, Mac free. Old screen tests: adapted, compiled, run first on `main` ([ADR 0025](decisions/0025-ui-test-budget.md)). Can't be built as planned: stops with a report. Work saved every
10 min, load and memory every minute. Linux jobs: `push` scans change and PR text, pushes `mac-builder/<issue>-<run>`, also
in conflict with `main` (then with `main`'s workflow files, or GitHub refuses it); `open` opens the PR as the factory App. Started again with an open PR of its own: `start` (Linux) collects must-fix, failed checks, owner's
comments; the Mac fixes only those, a conflict with `main` in app files too; same branch, `open` closes and reopens for the checks. Ends without a result → job `say` puts its reason on the PR, a first build's on the idea, with what `resume` needs. With variable `MAC_BUILDER_FIXES` = `on`, controller job `repair` starts such a run itself, twice
per PR at most. Job `builder-restart` starts a build again that GitHub never gave a Mac; giving up, it comments on the idea. With
`MAC_BUILDER_STARTS` = `on` it also starts his planned ideas, once each. At most one start per controller pass. The PR round proves unit tests,
the builder's own run its screens.
Any number at once, one per idea (`assignment.ahead`: of two in each other's way the later one stops). Overlap check before it starts: at most
two app source files shared with each piece of current work; until it ends, its idea counts as current work for assignment. One open builder PR in
the way → builds on top of it merged with `main` (in conflict: waits for its merge; only `Part of` the idea that blocks it: waits for that idea), pushes only its branch; a later run without a Mac puts it on `main` and opens the PR (ADR 0026, table). Review: narrower
must-fix on those branches.

QA tour: CI job `qa-tour` runs on the nightly main dispatch (backstop for PRs that skip
`ci-ios-screens`), never
as a required check. Coordinator 2026-12-18 (option B; run 50419238343 stopped at 60 min before the modes): Mac jobs
`qa-tour-shipped` (shipped flows + tab titles + Release hook check, 80 min: measured 68) and one job per enabled
mode (`QA_TOUR_PART=modes`, `QA_TOUR_MODES`); ubuntu `qa-tour` merges the artifacts and validates, so its success means
all passed. Shipped flows run a separate dark pass. Enabled modes: light and AX5 (`.github/factory/qa-tour.json`); dark remains
paused until the caregiver dialog failures are fixed (light and dark had stopped at the bottle step since 2026-12-16;
only AX5 ran in full). Validation skips paused-mode steps that did not run; the bot log's daily QA line names the pause. `scripts/qa-tour.sh` runs target `QATour` on a fresh
simulator with synthetic entries. `ci-ios` builds the target without running it.
The tour uses the same signing and entitlement check. It checks the day line
and bottle, left and right glyphs in synthetic faces, then installs the
small Care times widget before saving a synthetic bottle.
Open `manifest.json` beside its PNGs in artifact `qa-tour` (14 days).
`failed` includes missing selectors; `notShipped` means a planned feature;
CI checks the step list and evidence.
Shortcut replies come from the shipped handlers; no Siri voice activation.
`baseline/` keeps the wider palette captures, accessibility audits and timing.
