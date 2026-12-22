Changelog: native iPhone app, dependency-free domain core.
Quick log, Timeline, Growth, imports and Siri use one app-private journal. Widgets read a separate
[local care summary](decisions/0002-storage.md#widget-snapshot); they cannot read the journal.
Quick log sends explicit starts, stops and diapers to the app process. The app checks
real mode, resolves open sessions by kind and uses the same verified commit as Siri.
Publication reloads both widgets and the nursing control. Bottle requests the Today sheet.
Caregiver sync ([ADR 0017](decisions/0017-two-caregiver-sync-supabase.md), [design](sync-design.md)) connects only the membership practice journal to Supabase. The debug demo uses an in-memory transport.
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
if any of Changelog, ChangelogWidgets, ChangelogControls, Core compiled no Swift file (invariant
pinned). Traced build 1742 s cold → 1100–1367 s warm, same 16,850 baseline LoC; 17.9 min on 12-19 (50419238343).
~10k LoC later the runner stopped answering mid traced build twice (50740704693, 50755060764: cancel unacknowledged
5 min, log lost): since 2026-12-21 2 compiles at a time (`-jobs 2`), a watchdog logs disk/swap each minute and stops
the build under 3 GB free; step 55 min < job 75. Findings → controller
(`autonomy` job, App token) opens one `factory:codeql` idea per rule + file
(rule, file:line, short message; exact text verified like the canary) →
planner → Copilot. Old Swift shadow never uploaded
([#32](https://github.com/changelog-app/changelog/issues/32)).

## App containers

```mermaid
flowchart LR
    Person[Caregiver] --> App[SwiftUI app]
    Person --> Siri[Siri and Shortcuts]
    Siri --> Intent[App Intents in app target]
    Controls[Bottle, nursing and diaper controls] -. background intents .-> Intent
    App --> Save[CareLog commit]
    Intent --> Save
    Save --> Core[Core package]
    Intent -->|Last feed| Core
    Core --> Journal[On-device JSON Lines journal]
    Save -->|Verified care summary| Snapshot[App Group snapshot]
    Save -->|Verified running state| Flag[App Group nursingRunning Boolean]
    Flag --> Controls
    Snapshot --> Widget[Home and Lock Screen widgets]
    Core --> PracticeJournal[Separate practice journal]
    PracticeJournal <--> Cloud[Supabase: Postgres RLS, Realtime, Auth, Edge Functions]
    Cloud -. silent push .-> APNs[APNs]
    APNs -. best-effort wake .-> Other[Other phone: practice catch-up and widget snapshot]
    Save -->|Verified timer start| LocalTimer[Local Live Activity]
    Cloud -. nursing push-to-start and channel updates .-> APNs
    APNs -. timers .-> OtherTimer[Partner Lock Screen and Dynamic Island]
    APNs -. widget reload .-> Widget
    Widget <-->|Widget key; practice times only| Cloud
```

| App view | Responsibility |
|---|---|
| `App/SettingsView.swift` | Pebble Settings sheet on Today. Customize stores time shortcuts in local defaults and log button order and visibility in App Group defaults for the Quick log widget. Neither is in the journal backup or `WidgetSnapshot`. About shows version, sync status when available, last backup shared and local-only diagnostics. |

App records bottles with optional milk type, nursing and pumping timers,
side switches, past feeds and pumps, pump amounts, diapers, measurements, notes and corrections.
Core reads legacy records and writes [v2 events](sync-design.md#2-event-format-v2).
Today radial logs use `QuickLogStore.save` and the same verified commit as taps.
Core computes ring geometry and checks timer start and stop times on the journal actor.
Undo on an open radial start appends a removal correction.
Core verifies both bytes and decoded events before confirming a save. Stopping both
timers atomically replaces the file with its complete prefix and two v2 stop lines.
Logging a past feed uses the same atomic write for its start and stop.
Manual [backup and restore](backup-format.md) uses the same event codec. Core
validates the file and merges IDs in the journal actor. The app handles the
share sheet, Files picker, preview and local unit preferences.

Huckleberry CSV import uses the existing pump, growth, note and milk type entries
([owner answer on #244](https://github.com/changelog-app/changelog/issues/244#issuecomment-7750073629)).
A finished nursing session has a start and a matching stop. Core counts the pair
once. IDs depend on the nine decoded fields and record role, not row order or
file name. Preview excludes IDs already in the journal, including hidden entries.
Confirm rechecks the IDs before writing; Cancel writes nothing.

CSV timestamps have no zone. Read them in the device time zone at import.
If the clock repeats a minute, use its earlier occurrence. Reject a minute
that never occurred when the clock moved forward.

Journal stamps each local event with its HLC. Core supports practice sync:
merge remote lines, one-time v1 → v2 upgrade (staged swap, old copy kept 7 days),
confirmed IDs. State files sit beside the journal.
Timeline folds the event set in any arrival order: sessions by start ID,
earliest stop, held follow-ups, causal corrections
([§3.3](sync-design.md#33-projection)). `append` checks sessions by ID; a stop
on a closed session writes nothing and returns `alreadyStopped`.
Timeline groups projected rows into day trays. Each header plots entry times
from the same projection. From 8 PM to 6 AM the top tray is
Tonight; its line spans 8 PM to 8 AM. Marks link to existing entry IDs. The line
stores nothing and does not read the widget snapshot.
Summary reads that projection for last-logged times and `openSessions`; newest
open per kind fills Today. Today, Timeline and the widget publisher call the
same Core estimate with the resolved summary, local preference, clock and calendar.
Automatic groups bottle and completed nursing starts, then counts groups within
48 hours of the newest group's first start. With fewer than five gaps, add the fallback to the
latest ungrouped start. An overall median above 1.5× the fallback suggests
missed logs. Keep learning from the gaps only if the window has at least ten
groups and at least three gaps starting from 06:00 to before 21:00 local
whose median stays at or below that cutoff. Overnight gaps still count
toward the estimate. Today's [details sheet](design/feed-estimate-addendum.md)
reads the counted starts, gaps, medians and fallback reason from that same result.
Neither the explanation nor the learned state persists. The widget receives only
`nextFeedAround`, computed at `generatedAt`.
Growth filters the projection for measurements. New readings use grams and centimeters;
Growth and Timeline share one display preference. The app runs the local
[growth upgrade](decisions/0002-storage.md#growth-and-notes) before edits and
keeps the original journal for seven days if rewritten. A journal-side receipt
prevents later imports or sync deliveries from being rewritten on relaunch.
Notes never enter Siri replies or widget snapshots.
Debug launch argument `-syncPractice fake` selects a separate, seeded
`PracticeJournal/events.jsonl`. `SyncSession` owns the journal and transport;
the real journal has no transport. The in-memory demo never publishes widget snapshots.
In demo mode, Care times shows “Practice” without reading either journal’s snapshot.
On upgrade, open the app once to select the journal. A missing or unreadable selection
never authorizes a real snapshot read.
After a verified save or foreground refresh, the store uploads unconfirmed
lines, records acknowledged IDs, then merges catch-up lines. Today and Timeline
show who logged each entry and whether its upload was confirmed.
Each phone keeps its journal. In a configured build the owner or active
caregiver who finishes joining can log a synthetic practice entry. Foreground
sync subscribes to inserts, catches up missed pages and uploads pending lines.
`CaregiverFlow` pairs membership and in-memory roster with `PracticeLiveSync`
diagnostics. Account, log and enrollment must match.
Settings, Caregivers and About read `SharingStatus`, never Today’s session.
`PracticeJournalPage` opens from Caregivers and logs only to the enrolled
practice journal. Sync status holds retry and diagnostics, not logging controls.
Copy diagnostics exports only the sync word for sharing.
After offline checks, successful catch-up triggers a membership recheck.
Practice event inserts enqueue
silent pushes for the other caregiver's devices. A wake runs catch-up before
writing a separate, times-only practice snapshot in the App Group and reloading the widget.
Widget pushes also ask WidgetKit to reload Care times without opening the app.
The provider fetches four times from `widget-summary` with a device key, not an Auth session.
A failed fetch or pending local uploads select the practice snapshot. Care times labels
these times “Practice” and shows when the chosen source was updated. Ending sharing clears that snapshot and
reveals the untouched local snapshot. A push cannot switch the widget out of demo mode.
Foreground catch-up covers missed wakes.
The timer uses ActivityKit. Nursing and pumping start locally after a verified write.
Only practice nursing starts a timer on the other phone. APNs starts it by device
token and updates it by channel; a local starter receives updates by activity token.
The extension reads kind from a separate session cache. It never needs a caregiver
name or the journal. Real-journal sync remains off until the two-phone trial passes.
The server checks each insert against the member’s assigned caregiver ID.
Practice samples from before enrollment stay local unless the server already
has the matching line. A phone never uploads a line on another member’s behalf.

`supabase/functions/apns-selftest` probes Apple with a zero device token,
a temporary broadcast channel and a dummy authorization code.
`supabase/functions/_shared/apns.ts` signs APNs requests. Isolates share one
provider JWT through `apns_token_cache` (`supabase/migrations/`).

Today, Timeline and Growth are the only tabs. Today's gear opens Settings.
Today's Log button and Timeline's Add entry open the same six-kind picker.
Log sheets save stepper offsets relative to the save tap and wheel picks at their chosen clock time.
Growth and Note keep their date picker.
Account and Caregivers are its first rows. About holds diagnostics.
[#345](https://github.com/changelog-app/changelog/issues/345) supersedes
[#283 choice A](https://github.com/changelog-app/changelog/issues/283#issuecomment-7751821040).
The app root loads one `AccountHolder` for Settings and foreground practice sync.
Closing Settings does not reset the caregiver flow, deletion recovery or cleanup.
`AccountService` handles Apple authorization and the Supabase session.
Signing in never shares the real journal. Returning members resume their
practice log after enrollment checks. The `delete-account` function revokes
Apple authorization before deleting server data. For device-only erase,
Core orders the steps; the app supplies the sync drain, Keychain, journal and
widget operations. Settings and Caregivers both offer erase. It never deletes
a server account or membership. About shows account status. Copy diagnostics includes only the state
word for the account ([#383 choice A](https://github.com/changelog-app/changelog/issues/383#issuecomment-7824527330)).
Neither includes an email, Apple subject or account ID.

Caregivers uses the signed-in Apple account for log membership. Redeeming an
invite grants immediate access. Each extra device needs a fresh invite and
registers its own recovery nonce under the same membership. Even a second
owner device must choose Add or Archive before upload. Leave and Remove use
the `leave_or_remove` policy. Foreign keys delete all the member's recovery
nonces, device registrations and activity tokens for that log in one transaction.
With real-data sync off,
the join flow uses a separate practice journal. Add merges shared lines by
event ID. Archive keeps a local copy for export outside the active journal.
Signing out clears the membership cache. Local write receipts stay with the
journal so signing back in cannot repeat an archive. Recovery requires the
same membership from the server.

## Invariants

- Core imports no UI, storage or backend frameworks; zero dependencies.
- Only the app links the pinned `supabase-swift` client. TestFlight supplies its
  project URL and publishable key. Without them, the client stays unconfigured.
- UI reports a save only after a locally verified write. Unconfirmed entries stay in memory by event ID.
  Other entries can still save. Retry checks the journal before appending.
  [Discard](https://github.com/changelog-app/changelog/issues/262#issuecomment-7750072097) drops the retry immediately; it never appends or undoes a journal entry.
- `App/Pebble` owns shared [Pebble tokens and styles](design/pebble-spec.md).
  The root resolves the palette ([ADR 0016](decisions/0016-design-language.md)).
- Quick log, Siri and controls use the app's `CareLog.commit` read-back path.
  The controls extension refuses writes and never opens a journal.
  After each verified save or readable launch, the app writes `nursingRunning`
  from the journal and calls `ControlCenter.shared.reloadControls(ofKind:)`.
  An unreadable journal leaves the last Boolean untouched.
  [ADR 0002](decisions/0002-storage.md#control-center-and-action-button) defines the shared data.
- Data stays private; examples and tests use synthetic data.
- Accepted ADRs bind changes unless superseded by a decision.

### Widget acceptance check

On a clean iPhone simulator with the App Group available, add **Care times**.
Check for “No entries yet.” Start synthetic nursing and log a diaper through Siri.
Check both times without reopening Changelog. Elapsed times advance in whole minutes,
even past 24 hours. The timeline supplies 180 minute-aligned entries and requests
refresh after 60 minutes. At local midnight, yesterday's totals become zero.

Each entry projects the newest 48 feed and diaper marks onto a rolling 12-hour
line. Marks age off without a save. Older files use up to five recent entries.
Check the bottle and nursing glyphs, dense clusters and the running bar.
Check medium and large with the estimate on, off and during nursing. Only the idle,
enabled state with a feed shows an estimated clock time. Beyond two hours ahead,
the estimate stays in the footer without a marker. Check bottle units and today's
totals on large. Tap each size to open Today. Verify VoiceOver reads one line summary.
The Lock Screen starts without a Changelog widget. Add **Last feed**, **Last diaper**,
and **Next feed estimate** above the clock (inline) and below it (circular).
Add **Care times** below the clock.
Check the glyphs, times, and Care times day line on light and dark wallpapers,
while locked and before Face ID.
Care times shares `CareTimesRow` across Home and rectangular Lock Screen.
Check both glyphs stay fixed and VoiceOver reads full minutes when visible times show hours only.
Start nursing. Last feed and Next feed estimate show elapsed minutes. Last diaper keeps aging.
Stop nursing and check that the estimate returns. Turn the estimate off and check “No estimate”.
No “Updated” line. Tap each widget to open Today.
Turn off Lock Screen Widgets under Allow Access When Locked and check for placeholders.
StandBy shows only times and redacts them when locked data is hidden.

On two enrolled phones, log a synthetic bottle on one. Without opening the app on
the other, check its “Practice” label and feed time. Practice snapshots carry times
only, never day line marks. Disconnect the recipient and reload: only its practice
snapshot may appear. A pump must not trigger a widget push or appear as a feed.

PR CI shard `ci-ios-screens` first runs `WidgetScreenshotTests/testLockWidgetFaces`:
in-app Lock Screen faces on synthetic wallpapers, one VoiceOver label each, every mismatch
in one failure. It exports 16 `widget-face-lock-{feed,diaper}-{circular,inline}-{idle,running}-{light,dark}.png`
and eight `widget-face-lock-estimate-{circular,inline}-{around,no-estimate}-{light,dark}.png`
(throughput review 2026-12-21 item 1: #509 hit it 53–61 min in, after placement).
Own QATour journal, no SpringBoard; retried like area tests (fresh-simulator first launch, #214).
SwiftUI still exposes leaf texts and images to XCUITest under a face's ignored children:
hide each leaf, not just the container. It then runs `WidgetScreenshotTests/testSyntheticWidgets`
once and without retry, after night-AX (whose retry absorbs the #214 first
launch timeout). Widgets are never placed before it. The shard signs
the app and widget ad hoc and checks both App Group entitlements before any
test. Capture all three Home sizes through SpringBoard with
fresh synthetic data, idle and nursing, in system light and dark. The
`quick-log-screenshots-screens` artifact must contain all 12
`widget-home-{small,medium,large}-{idle,running}-{light,dark}.png` captures.
The same test captures the 12 faces at a fixed 2:41 PM, plus dense medium
light and large dark. These `widget-face-*` images supplement SpringBoard evidence.
Under privacy redaction, check `widget-face-lock-{idle,running,practice}-{light,dark}.png`
for readable times on synthetic wallpapers. Check feeds above the axis, diapers below,
and Practice instead of marks. On device, check vibrant contrast on both wallpapers
and one VoiceOver stop. At xxLarge, ticks can drop; both glyphs stay.
The same artifact includes `widget-care-times-{short,long}-{light,dark}.png`.
Each synthetic board shows all four Care times families.
Check `widget-face-small-redacted-light.png`
for hidden Home Screen care data.
Quick log adds 12 fixed-clock captures:
`widget-quick-log-{small,medium}-{idle,running,both}-{light,dark}.png`.
On device, start both timers. Stop each separately. Check both widgets refresh.
Try Bottle from a cold launch and from Timeline. Cancel and check no entry appeared.
Verify locked StandBy logging after first unlock and redaction of elapsed time.
In practice, verify buttons open Changelog without adding real entries.
Check Tinted and Clear on device: the simulator test switches light and dark only.
Leave Changelog on Timeline, go Home, then tap the installed widget.
Verify the warm app opens Today. See
`ci-ios-screens-failure` and the job log if placement fails. Preview renders do
not count. Lock Screen capture is #358 (coordinator 2026-12-17): the iOS 26
posterboard editor failed at a different SpringBoard step in each of 3 CI runs;
the Lock Screen widget stays a manual check until then.

### Capture the feed timer

Nightly `qa-tour` verifies the App Group for its Home Screen widget check.
Its nursing steps cover start, relaunch with elapsed time,
and stop after a verified save. The caregiver steps cover practice start, stop and undo.
Neither test proves SpringBoard presentation or delivery to another phone.

On timer PRs, the path-gated `ci-ios-timer` job runs `bash scripts/capture-feed-timer.sh`.
It is not a required check. It builds its own ad-hoc-signed app and verifies the App Group
entitlements. In CI it uses the image’s existing iPhone 17 simulator (iOS 27 or newer) to skip
a fresh simulator’s migration; locally it creates a signed-out one and deletes it on exit.
`idb` installs in the background while the app builds.
`FeedTimerTour` starts synthetic nursing with **No side** and waits for ActivityKit to report
the session active before going Home. It reads “Feeding” and the advancing elapsed time
from the expanded Island’s pixels; SpringBoard need not expose the widget’s identifier.
The host uses Agent QA’s `idb` lock button to lock and wake the same phone without unlocking it.
SpringBoard exposes no accessibility tree for the Lock Screen card, so the host reads it like the Island:
Vision OCR (`scripts/ocr-lines.swift`, built for and run inside the simulator: host Vision fails on CI) must find “Feeding” and an elapsed time that advances between two
screenshots. On the first activity the Lock Screen asks to allow Live Activities; the script taps Allow.

Before closing [#288](https://github.com/changelog-app/changelog/issues/288), inspect all four
PNGs in the `feed-timer-surfaces` artifact for the reviewed build:
`{light,dark}-live-island.png` and `{light,dark}-live-lock-screen.png`.
Verify the expanded Island and the lit Lock Screen show the timer, without caregiver names,
notes, amounts or nursing side. Reject previews, Notification Center, blank or redacted images.
Keep the run link, commit, simulator model and runtime. Missing images stay pending on #288;
partial artifacts and passing in-app tests do not meet the screenshot requirement.
PR #428’s [reviewed run](https://github.com/changelog-app/changelog/actions/runs/50434718066)
produced no screenshots. Verification of all four surfaces remains pending on #288.

### Locked-device check for controls

Use an Action-button iPhone and synthetic entries only. Test with no real feed running.

1. In TestFlight, install the internal Changelog build that includes the controls.
   Note the TestFlight build number and iOS build.
2. Find Log bottle, Nursing and Log diaper in both the Control Center gallery and
   **Settings > Action Button > Controls**. Allow Control Center access while locked.
3. Run each row below on **both surfaces** on iOS 27 (iOS 27 only: owner decision 2026-12-17).
   Set up the starting state and configure the control, including diaper kind.
   Note the relevant Timeline rows and times privately. Restart, unlock once, and
   lock again without opening Changelog. Press once, away from Face ID.
4. Before unlocking, note any error, prompt, unlock, app launch or toggle refresh.
   The phone must stay locked, and Changelog must not open or ask for input.
5. Unlock and open **Timeline**. For a new entry, confirm exactly one new row
   with the expected kind and a start time matching the press. For a stop,
   open the existing nursing entry in the editor. Check that kind and start
   time are unchanged, **Feed has ended** is on, and **End** matches the press.
   Cancel without saving. Check that no new row appeared. For a no-op, confirm
   the rows and the relevant entry's end state are unchanged.

| Control and starting state | Expected result |
| --- | --- |
| Log bottle | One bottle without an amount |
| Nursing off, no open feed; request on | One nursing start without a side; toggle refreshes to on |
| Request on again with that feed still running | No event; same feed stays open |
| Nursing on, feed running; request off | Existing nursing entry gets an end time; toggle refreshes to off |
| Request off again with no open feed | No event; no open feed |
| Wet diaper | One wet diaper |
| Dirty diaper | One dirty diaper |
| Mixed diaper | One mixed diaper |

A second press on a refreshed toggle requests the **opposite** value. Run a
repeat-value row only if the locked surface still shows the stale state needed
for it: off with a feed running, or on with no feed running. If you cannot
observe that state, record “repeat not exercised” for that row and surface.
Do not count a normal toggle as a pass.

Report TestFlight build, OS build, surface, control and result, including any
error, prompt, unlock or app launch. Do not share timestamps or screenshots.
Keep [Product](PRODUCT.md) unchecked until the owner reports both
surface runs passed or overrides the gate. CI does not count as a device pass.
Intents set the iOS 27 main-process execution target. Run in the
[extension](https://developer.apple.com/documentation/appintents/configuring-the-runtime-behavior-of-your-app-intents)
instead, all three refuse writes and report an error. A refusal with no
Timeline change is a safe failure, not a pass. If any surface confirms this failure,
stop and file a `needs:decision` issue and a #79 card for #229 plan B.
A pass elsewhere does not clear the failure
([#267 choice A](https://github.com/changelog-app/changelog/issues/267#issuecomment-7750070678)).

## Factory

```mermaid
flowchart LR
    Idea --> Plan
    Idea -. UI change .-> Design[Design rounds]
    Design --> Plan
    Plan --> Assign
    Plan --> Inbox[Decision]
    Inbox --> Assign
    Assign --> Copilot
    Copilot --> CI
    CI --> Merge[Auto-merge]
    Merge --> Build[Unsigned build]
    Build -. planned .-> Release[TestFlight]
```

| Workflow | Responsibility |
| --- | --- |
| `ci.yml` | Required `ci-core` + `ci-ios` (gate over macOS shards `ci-ios-test`, `ci-ios-screens`); Dependabot metadata hint; unsigned simulator and device artifacts from `main`. |
| `copilot-setup-steps.yml` | Coding agent build environment; Chrome + SF fonts for HTML mockups (outside the checkout). |
| `factory-planner.md` | Plan an idea. gh-aw lock generated; `aw.json` = configuration. |
| `factory-controller.yml` | Privacy scan, assignment, queue admission, decisions, design rounds, Dependabot triage, plan retry, repair, status, digest, canary. |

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

Controller wakes on GitHub events, manual dispatch and backup wakes. Owner
decision 2026-12-13 (option A): backup = owner's daily Copilot Automation
heartbeat (14:00 UTC) editing one owner comment on #147
(`<!-- factory-heartbeat:v1 -->`). Actions cron lines stay as free fallback;
scheduled runs currently unreliable. `wake` job defines sweep once
(`autonomy.backup`): cron, heartbeat (owner author, #147, marker, created or
edited) or dispatch. Sweep adds Dependabot triage, repair health and
repair, decisions, status report and daily gate report. Pushes to `main` run
only the privacy scan. No self-dispatch. Actions-token runs emit no
`workflow_run`, so Factory Review (every run) and planner retries end with
one controller dispatch (#213 stall); autonomy logs it as `bot_dispatch`,
never a human dispatch.
[Owner chose GitHub-only recovery](https://github.com/changelog-app/changelog/issues/84#issuecomment-7651497829):
heartbeat is a GitHub-hosted Copilot Automation. If events, heartbeat and
cron all stop, no in-repository job can detect the wedge or send a card.

Event = wake, never authority. Privileged jobs run trusted `main` code,
never PR code or upstream artifacts, and recheck live state before writing.
`assign` and `repair` use the owner PAT; `enable`, `autonomy` and
`privacy-revert` mint a Changelog Factory App token
([credentials](THREAT-MODEL.md#credentials-and-admission)). Status and
digest grant no assign, repair or merge authority.

### Plan and decide

Planner runs for allowlisted authors, the exact controller canary or a
controller retry. Just in time (coordinator 2026-12-15): no plan while a
native `blocked_by` is open; recovery plans it on the first wake after the
last blocker closes. Existing plans stay. Plan reviews architecture/simplicity,
design/accessibility, security/privacy and tests. Inference token stays
outside the gh-aw agent container. Verifier logs fixed reason codes, never
rejected text, and deletes its own unverified plan. Max 2 retries per issue
revision; budget gone → `factory:plan-failed`: clear it before replanning.
Allowlisted author adds a label to retry planning. Prior plan or brief
blocks replanning, so an old reply cannot authorize a new plan; use a new
issue. Refusal (plan, brief, inbox link, `factory:plan-failed`, open blocker) →
notice + `admit=false`; activation skips, run stays green (2026-12-17: duplicate
open/label events showed red, #358, #360). API error → red.

Adversarial review ([ADR 0015](decisions/0015-adversarial-review.md)): Opus
planner calls inline Astra `plan-critic` once, folds must-fix, publishes one
plan with a `Critic (plan-critic):` line (missing → `factory:critic-skipped`,
plan still publishes). Build: admission dispatches `factory-review` (Sonnet)
once per managed PR when finished, and per local idea PR
(allowlisted human, no Copilot, `Fixes #N` of one open `plan:posted` idea)
when ready (coordinator 2026-12-16: local idea PRs get the build critic),
beside CI, not after green (retro 2026-12-17). Repair holds a must-fix ≤45 min
for this head's ci-core (owner 2026-12-18: not the iOS shards) and folds a red ci-core into that round; a red
nudge waits ≤30 min for a pending verdict. Green head → admission links its screenshots;
must-fix → one `@copilot` round via repair, or the local author's next head; run ends without usable verdict → admit at once, no
verdict in 30 min → admit; both + `factory:critic-skipped`. Diff over 150 KB
→ verdict still counts, PR flagged `factory:critic-partial`.
After verdict verification, the route job posts a separate comment with the
bound PR head's `quick-log-screenshots` and `quick-log-screenshots-screens`
artifact URLs when available.
Models per role: `.github/factory/models.yml` (role → family → pinned version, ADR 0015).
`factory-models.yml` (autonomy dispatch once per UTC day on a sweep wake; also after a failed
planner, review, diagnose or QA judge run): `resolve` (env `factory`) lists and probes models,
`build` (no secrets) runs `models.rb --set/--write` + `gh-aw compile`, `propose` (env
`factory-write`) opens App PR `factory/models-*`. Admission authorizes it only with a
github-actions receipt for its head and pin-only `.md`/`models.yml` lines; ci-core recompiles all
four locks. A closed bump PR is not reopened for the same change set.

Decisions go to pinned [#79](https://github.com/changelog-app/changelog/issues/79)
as cards, for ideas assignment admits (allowlisted author, verified canary/CodeQL/red-main or
Agent QA judge idea; 2026-12-17: #303 had none). Owner replies on #79 (letter, `ok`/👍 recommendation, or own words
≤300 chars; `#<source> …` when several wait, one per line for several; other lines beside
two `#N` lines or one `#N <letter>` line are ignored);
reply wakes controller. Card
emoji still count on next wake. Controller records one final `Recorded your
choice: X` (or quoted `Recorded your answer`) receipt on the source issue and
flips `needs:decision` → `decision:made`. A reply answers any still-waiting card older
than it; a `#N` reply that answers nothing gets a note unless #N is decided.
`assignment-plan` runs after `decisions`: receipt and assignment share a run.
#79 also gets privacy-revert and Agent QA redesign cards (owner classes) and design round pings (ADR 0020; answered on the idea). Owner 2026-12-18: stall and
autonomy-gate notes go to #147 as one line, no @mention (coordinator watches #147). Labels show status, never
authorization ([receipt checks](THREAT-MODEL.md#credentials-and-admission));
kickoff names choice + receipt link. High risk and checked sensitive areas
still require a decision pending #38. Owner 2026-12-15: cards only for owner
classes (`decision_class`: product/design/UX, privacy or where data lives,
money, health wording, irreversible data, lowering rigor, architecture = new
or reversed ADR, new vendor/service/SDK, one-way door in server data model or
sync protocol). Planner decides the rest from PRODUCT, ADRs, design docs and
recorded owner answers (supplied by `deduplicate`), writes `Decided by
factory: X (why, cites)`; plan-critic checks each; disagreement shows both
cases, pick stands unless owner class. Other question → `planner_decides`
retry. Parking rules: `AGENTS.md`.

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
  bot task issue `factory:design` + native `blocked_by` on the idea →
  `design:iterating`; at most 2 open; no build seat (assignment `occupied`
  skips the bot task and the Copilot PR closing it). Copilot session over and
  a new `r<N>/round.json` at head → round comment on the idea (thumbnails at
  head SHA, numbered variants, changes) + one #79 ping. Bad manifest → fix
  code, once per head. Owner comments after a round → feedback relay; exact
  approval (`approved 2`; one variant: `approved`) or owner-labeled
  `design:approved` → labels, receipt, finalize relay. Ambiguous approval →
  one note asking which. Non-owner comments ignored.
- `design-relay` (checkout-free, `factory-assign`, owner PAT): re-reads
  every input, then assigns Copilot (designer model, brief) or posts
  `@copilot` feedback/finalize/fix with a dedupe marker.
- Admission `design.gate`: `design` job binds the Copilot PR to its task
  with one bot comment (`factory-design-pr:v1`), found via the task
  timeline's cross-reference (immutable) or `Fixes #<task>`; body edits
  can't unbind. Design PR = bound, closing a task or open-design idea, or an
  unbound Copilot PR an open task's timeline references or carrying a
  `round.json`. Unbound → `design_open`. Bound: holds `design_open` until the
  owner finalize request on an approved idea; files outside `docs/design/` or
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
  (`review.ci_running`). Collect downloads that head's
  screenshot artifacts, composes mockup | screenshot pairs with Chrome,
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
re-reads every hashed input before one assignment or major review. Plan
freshness (retro 2026-12-17; #343 step 5 named `ci.yml` after #333 moved the
extract to `ci-ios.sh`): selector compares main at plan time with main now;
plan paths changed or removed → one advisory line in the Copilot task (paths
only, verifier-checked shape, not evidence; read errors → no line). Queue:
FIFO; `factory:unblocker` jumps the line, no extra slot. Verified canary
(`canary.canary_day`) goes first and may take one slot above the cap.
Overlap-aware (retro 2026-12-17: 0.7 conflict merges per idea PR): with work in
flight, the first of up to 5 ready plain ideas whose plan app paths (ci_paths
`TRIGGERS`) miss every in-flight app path wins (open PR files, else reserved
plan); all overlap or unreadable → FIFO head. Canary, unblocker, major keep
their place. Ordering reads stay out of the hashed grant evidence.
Batch (coordinator decision 2026-12-16, owner asked; measured: an app PR
costs 1–2 Mac-hours, #296/#300/#301 conflicted with each other and main):
the selected idea takes up to 2 more ready ideas, FIFO, into one Copilot
task when each plan is `risk: low`, role `implementer` (no sensitive box,
no owner decision) and shares a backticked code path with the batch. Never
batched: canaries, titles naming sync, plans touching `supabase/`,
`Packages/Core/Sources/` (data, journal format), entitlements, plists,
`scripts/testflight-upload.sh` or `.github/`, ideas already in flight. The
verifier binds each partner's issue, plan, timeline and history. The
assign step posts an owner marker on each partner (holds it out of FIFO
while the host is Copilot-assigned), then assigns once with every plan link
and `Fixes #A`, `Fixes #B` per line (`Part of #N` for undelivered; that
issue stays open and re-enters FIFO). Admission holds `batch_incomplete`
until every open partner of a linked host has its own `Fixes`/`Part of`
line (#352 closed host #299 with `Fixes #299` only; partner #346 would have
re-entered FIFO).
`FACTORY_MAX_IN_FLIGHT` (default 3) caps live Copilot PRs plus pending
assignments; closed, parked, halted, rejected or blocked work and issues
with an open native `blocked by` dependency hold no slot. Issue with prior
Copilot assignment never reassigned; investigate stalls manually.
Assignment live since [#29](https://github.com/changelog-app/changelog/pull/29).

`enable` admits a PR when required `ci-core` + `ci-ios` pass (`ci-ios`
skipped counts), no Copilot session running or `@copilot` request pending
(an owner push after the last session is fine, #253; `copilot_work_finished_failure` = inactive, never done: admission
waits for a later success, repair re-posts the owner's last `@copilot` request once per head, ci-ios debounce stops
waiting once ci-core is red; other end events stay held; coordinator 2026-12-18, #409), no hold label, author allowlisted,
Copilot-managed or ready Dependabot. Native merge queue
([#143](https://github.com/changelog-app/changelog/issues/143)) tests the
merge-group SHA against `main`; PR branches need no update. Holds cancel
auto-merge or dequeue: `factory:halt`, `factory:parked`, `needs:decision`,
`factory:major-pending`, `factory:rejected`, `factory:blocked`, `blocked`,
`factory:stalled`. GitHub's closing references must equal the PR body's
`Fixes #N` lines, else hold `closing_mismatch` (coordinator 2026-12-16: #323's
prose "blockers close: #292" closed #292); factory-only PR closes nothing.
Failed queue check → Factory status; head stays out. Merge group removed
only because required jobs never got a runner (cancelled, no runner, no
steps; #209, #249) → re-enqueue every 5 min for 6 h per head (PR marker, #147
line every third), then one notice (PR + #147) and hold; repair never nudges Copilot for it. Removed for
`checks_timed_out` (owner 2026-12-18, #385: a Mac wait outran the queue's 60-min check timeout; group went green
after, PR sat 4 h, went DIRTY) → re-enqueue once per head (PR marker + one #147 line); again → hold
`queue_timed_out`. Dequeue without a
merge group (e.g. merge conflict) → readmit only after a newer push. `Blocked:` handling:
`AGENTS.md`.

Handoff contracts (factory review 2026-12-18): `tests/test_handoff_contracts.py` replays real planner, review,
QA judge outputs (`tests/handoff/`) and each prompt's output template through every verifier, controller code
included (#384 titled plan, #378/#389 judge grant, decision receipts); a model or prompt change that drifts a
format fails ci-core.

Held red (coordinator retro 2026-12-19): failed shards stopped outside their tests (setup or upload step, lost
runner, simulator host annotation) = infra; failed only in iOS tests at #414's costliest sites = flake. Coordinator
2026-12-22: job cap hit after tests passed (no test's last attempt failed, ≥1 passed; #549, #553) = infra; shard
fast-failed on its sibling follows the sibling (#552). Held →
`stop` re-runs failed jobs once per head, repair skips `@copilot`, not a red round. Infra still red → open or append
the `factory:ci-infra` issue + one #147 line; flake still red → normal round.

Repair: second red CI round → `stop` dispatches gh-aw `factory-diagnose`
once per PR (build critic model, no tools, threat detection; collect sends
failed-job log errors, annotations, files they name first (runner path stripped,
deduped; #313's failing test never reached the prompt) + `project.yml`, diff).
Verified `Factory diagnosis (v1)` comment (sections take bullets with indented sub-bullets: #427's named fix sat in
sub-bullets and was deleted; a top-level `- unknown` fix stays rejected, #455) → repair links it in one owner
`@copilot` round; that head gets no generic nudge. Red round on a later
head, failed or malformed diagnosis, or none within 30 min → `factory:stalled` + #147
row, no @mention. Conflicting head (`dirty`, <3 conflict nudges): no diagnosis or stall; conflict
repair first, merge = new head (coordinator 2026-12-18; #409 stalled on stale red). Bot stall or repair park clears itself (+ one #147 line) once the head is green on CI
finished after the hold: newer green head or green re-run (coordinator 2026-12-18; #313, #366
waited 8.7 h, 3.0 h for a hand). Owner-applied holds and `factory:halt` stay. Parks and stalls from before #311 get the same one
diagnosis (parked stays parked until it is ready) (coordinator decision
2026-12-16, measured: about 8 hand nudges on 12-15; coordinator 2026-12-15: owner is pinged only through #79
cards). ci-core test `test_target_sources`: a `Stem+Part.swift` beside a
`Stem.swift` listed explicitly in a `project.yml` target must be listed too
(#291). Run red only
from failed or timed-out jobs; jobs cancelled before any runner = automatic
re-runs every 5 min for 6 h per run (Actions token; #147 log + PR note on retries 1, 4, 7, …),
then one notice (PR + #147); never a round or stall (coordinator 2026-12-16: was 3×). Same for the newest `main` push CI run, also when
only a release job (`testflight`, `qa-tour`, `build`) starved beside a real
failure (coordinator 2026-12-16: TestFlight sat behind a red qa-tour). Owner-PAT
nudge: one per head, two per PR (red CI incl. a job timeout, failed merge group);
names failed jobs + first 5 failure annotations; round 2 adds "The previous
attempt did not fix this failure.";
never during an active session; then PR parked, slot freed, #147 row only;
green + CLEAN new head (or DIRTY, conflict budget left) unparks itself next wake; green = REST `clean`,
or not dirty + `mergeable` + required CI passed (#296: green draft read not `clean` 11:35-11:44Z). Conflict: own budget, one nudge
per new `main` SHA, 3 per head (#328: 3 resolved, then silent), never parks. No other
reruns, stuck-session restarts or date-based resumes; investigate manually.

### Privacy scan

Controller `privacy` job (env `factory`) scans every push to `main`: added
lines, touched paths and commit messages of `before..after` against
`FACTORY_PRIVACY_DENYLIST`; each pushed author and committer email must be
`*@users.noreply.github.com` or `noreply@github.com`. Output = boolean;
matches and addresses never logged. Hit → `privacy-revert` (env
`factory-write`, App token) opens `fix/privacy-revert-<sha>` restoring the
pre-push tree, labels it `factory:halt` + `factory:privacy`, posts one #79
card "privacy check failed". Owner reviews and merges the revert. Residual:
content public until revert merges; no PR-time privacy or scope gate.

### Dependabot

Config: `.github/dependabot.yml`. gh-aw lock files excluded: change their
pins only via pinned gh-aw recompile. PR CI `dependabot/fetch-metadata` (SHA-pinned,
read-only) = hint, not authorization. Controller verifies the signed
Dependabot commit, then labels from `main` (credential isolation forbids
`pull_request` write tokens). Patch/minor → normal admission. Major →
`factory:major-pending` until Copilot reviews that head; release notes
untrusted; old review cannot clear a newer head. Owner decision 2026-12-13:
Firebase SDK major → one #79 card per head; 🚀 → Copilot review → ready; 🎉
or no answer → stays `needs:decision`. Live assignment isolation coverage
dropped with isolation canary ([#168](https://github.com/changelog-app/changelog/pull/168);
[#28](https://github.com/changelog-app/changelog/issues/28) closed, not planned).

### Factory status

Pinned [#147](https://github.com/changelog-app/changelog/issues/147) body =
exceptions only + count moving normally. Fixed phrases; no titles or
comment text. Rewritten only after
admission ran. Owner decision 2026-12-13: no open-work table, provenance
replay or log metrics. Credential health: read latest controller run.
Comments: daily canary and drill evidence; weekly digest (PRs stopped after
two red CI rounds, merged guardrail changes, token expiry; PR flow, retro
2026-12-19: last 10 merged Copilot PRs with a Mac round vs previous 10, per PR
Mac rounds, Mac-min, share on red rounds, median ready→merge, Copilot sessions). Retro files no
proposals. Compare agent docs and README status with merged work; batch
README updates in one PR with `humanizer`, manually: retro has no approved
PR publishing credential. [Stall decision](https://github.com/changelog-app/changelog/issues/102):
one #147 line (owner 2026-12-18; was a #79 card) for the oldest eligible item after four hours without
progress; ideas with an open native `blocked_by` are skipped, planned ideas
waiting for a Copilot seat (cap `FACTORY_MAX_IN_FLIGHT` full, or a Copilot PR
closed under four hours ago, so the next wake can assign) are skipped, and
an idea with an open PR that closes it is measured by that PR. A missed canary
uses the same path.

### Autonomy gate

Status: unverified. Evidence window:
[#84](https://github.com/changelog-app/changelog/issues/84). Keep human and
laptop recovery until all three hold:

1. Three consecutive UTC days, each with a daily canary merged within two
   hours of issue creation. Link controller run, issue, planner output,
   assignment, Copilot PR, successful `ci-core` and `ci-ios` on merged
   head, native merge. Skipped day, tap, bypass or relaxed check breaks the
   streak.
2. One weekly drill recovers within 25 hours via GitHub event or backup
   wake (heartbeat or cron; owner decision 2026-12-13, daily heartbeat).
   Drill arms on the week's first backup wake. Record interrupted run and
   first resuming run; GitHub timestamps measure elapsed time. Manual
   restart fails the drill.
3. Preceding 72 hours: zero human or laptop dispatches. Missing history =
   unknown, not zero.

Coordinator 2026-12-16: canary jumps queue; gate measures liveness, not
queue depth. A verified canary skips assignment FIFO and may take one seat
above `FACTORY_MAX_IN_FLIGHT` (#293 sat unassigned behind 5 ideas). Gate
criteria unchanged; logged manual interventions still count.

Only then report **verified autonomous**. Ordinary merged PR ≠ daily canary.
Owner decision 2026-12-14: canary daily until #84 gets a PASS verdict, then
Mondays (UTC) only, never reverting. Weekly mode: streak = three latest
canaries ≤7 days apart (22-day window); skipped days never FAIL. Drill stays
weekly.
[#153](https://github.com/changelog-app/changelog/issues/153) automates
canary, drill and verdict (evidence on #147, verdict changes on #84, FAIL →
#147 line, owner 2026-12-18); interventions = owner labels, assignments, comments outside #79
(heartbeat comment on #147 excluded), human dispatches; read gap → unknown. Controller writes with the owner token
are excluded only with proof (retro 2026-12-19): GitHub names an App, an unedited comment is exactly a controller
template (nudge, conflict, review fix, diagnosis fix, batch; retry = earlier owner ask + marker), or Copilot's agent
assigned its own PR within 60 s of creation and its app logged the session within 10 min, or a successful controller
`assign` job running at that second logged `Assigned #N` (receipt: log line only, coordinator 2026-12-19). #84 row
shows the excluded count.

[Owner's decision](https://github.com/changelog-app/changelog/issues/84#issuecomment-7651784643)
preauthorizes only a trusted controller `factory:canary` idea with canary
marker and exact plan replacing one synthetic line in
`docs/factory-canary.md`. Any deviation takes normal planning and approval.
[Coordinator receipt](https://github.com/changelog-app/changelog/issues/84#issuecomment-7876112900) (owner's
2026-12-15 delegation) adds a weekly iOS canary: Wednesdays (UTC), App-authored `factory:canary` idea with marker
`factory-canary-ios:v1`, exact plan replacing the one synthetic date in `AppTests/FactoryCanaryTests.swift`, so
`ci-ios-test` runs (~60 Mac-min/week). Outside the #84 streak and gate (`canary_day` counts docs canaries only); one
#147 row per iOS canary once merged or 6 h old (`ios_canary_day` verifies the shape).
Label or copied marker alone grants nothing. Planner and assignment admit
it only if `canary.canary_day()` verifies App author, label, exact
title/body and marker day. gh-aw drops App-authored issue text (bot role
`none`), so planner `deduplicate` re-verifies and supplies the template.
Owner ideas still use gh-aw sanitized text.

### Builds

`CI` runs `ci-core` and `ci-ios` on PRs, merge groups and `main` pushes;
completion wakes controller. Required `ci-ios` (ubuntu) passes only when macOS
shards did (coordinator 2026-12-16: PR wall time ≤ 30 min, full coverage; one
job took 32–38 min, #313 hit 50): `ci-ios-test` (build, unit, light/AX/night
capture: PR rounds their share of touched areas, the main full suite every area; merge groups compile only) and
`ci-ios-screens` (PR: Lock Screen face labels for widget paths, its share of touched areas, then widgets; `main` full
suite: faces, night-AX, dark, then widgets last, since its appearance switch left later launches light; never merge
groups).
PR share (`ci_paths.shares`, `SCREENS_AREAS`): Timeline, Settings, DayLine, Practice, Backup on screens (~28 min),
the rest on test with unlisted tests (~37 min); one shard held all of them in 54 min (#491 run 50627281217), and 19
of the last 21 iOS PRs touched every area. With LogSheets on screens: test 48 min, screens 60 (run 50656588382). Balance: with both night tests in
screens, run 49835436960 took test 15.5 min, screens 27.9; widgets add ~1.5. iOS 27.2 is slower:
test 48.8 min, screens 40.8 (run 50153075478); timeouts leave room for one retry of the longest capture
(PR `ci-ios-test` 75 min, `ci-ios-screens` 80: #398 test hit 60:00 and #397 screens 50:03, each in a passing retry.
Full suite 110 and 100: every area on the test shard, 67–75 min clean; run 50679067605 hit 90 with three retries.)
Both run `scripts/ci-ios.sh`. Each pays the ~7–11 min first-boot data
migration floor (runs 49780087643, 49794305943), so splitting the ~20 min of
UI capture is the lever; fewer relaunches would save < 2 min (7 launches =
32 s of 492 s). UI tests 6–10 min after the build can freeze 90–400 s after a save (4 of 4 snapshot timeouts,
e.g. run 50679067605; none later); retries absorb them, and the failure artifact keeps the app log to name the cause. Factory failure handling (nudges, diagnosis, timeouts,
starvation, re-queue) reads the shards; the gate only mirrors them.
Invariant: a shard the gate needs has no `continue-on-error` or `strategy`.
Red PR shard uploads XCTest failure screenshots, UI hierarchy text and the app's log as `ci-ios-failure` /
`ci-ios-screens-failure` (7 days). PR capture uses the image phone (never ran
this app), builds, then boots and tests while migration finishes. Migration beside the build slows the build: a
`bootstatus` wait took it 1.2 → 5.9 min (run 49777291030); booting during it (step 2) 2.6 → 11.6 min, first test
9.3 → 16.7 min (run 50590962621), so step 2 was reverted. Owner 2026-12-15:
factory/docs-only PRs skip ci-ios: job `paths` (PRs, merge groups) skips it
when no changed path is in `TRIGGERS` (`scripts/ci_paths.py`: app, widget,
controls, shared, tests, Core, `project.yml`, `Package.resolved`, `ci.yml`,
scripts ci-ios runs; pinned by test, grows only); any doubt runs it. PR shards wait
on ubuntu `paths` (retro 2026-12-17: 878 Mac-min/2 days on superseded pushes): 4 min,
then while Copilot's session still works (≤60 min); a newer push cancels the run
before any Mac. Session check fails → start. Owner 2026-12-18 Mac budget: then `paths` waits for
this run's ci-core (≤20 min); red → `core=failed`, both shards skip and gate `ci-ios` fails naming
ci-core (12/191 PR runs took a Mac with ci-core red: 171 Mac-min/day). Owner 2026-12-18 (Mac contention: last 10 app
PRs, 46% of 3,392 PR Mac-min on rounds not green; a must-fix push cost a full round on most): then this head's
pending build critic (≤30 min, `review.WAIT`); must-fix → hold for the fix push, which cancels the run (≤75 min in
all, then start); no request yet → wait ≤10 min after Copilot's session end for one (coordinator 2026-12-18: request
trails the end, median 3.9 min, p75 8.2), except after the owner's one fix round (`factory-review-fix` on an earlier
head: admission admits unreviewed, throughput review 2026-12-21 item 2); critic failed, timed out or never asked → start. Same checks on the final head and merge group.
Then merge first (coordinator 2026-12-21, Mac queue; 24 h to 17Z: merge-group shard wait p90 16 min, PR shards held
4.4 of 5 Macs meanwhile): while a merge group's iOS shard is queued, PR shards wait ≤15 min more (`MERGE_FIRST_CAP`).
`supabase/`-only PRs skip ci-ios (not in TRIGGERS); `Packages/` runs it.
Owner test-time plan A (coordinator 2026-12-19, owner-authorized rigor change; UI tests 73 of ~94 Mac-min per round,
run 50553359416; 24 h: PR screens 1,497 Mac-min, half not green): PR rounds always run unit and app tests; light +
night capture only for areas whose `paths` changed (`scripts/screenshot-sets/*.json` `area`, `paths`, `tests`;
`ci_paths.areas`). Changed iOS path no area claims (shared app code, `ci.yml`, `ci-ios.sh`, the registry) → every
area; `NO_AREA` (unit and Core tests, Controls, QATour, widget code) → none. Widget capture only for
`ci_paths.WIDGETS` (widget target sources, Core widget snapshot and day-line models, widget test code, build and
capture plumbing). Dark, night
AX5 and untouched areas: main full suite. Increase Contrast: PR widget warm-up only (owner,
[#79 comment 7904776029](https://github.com/changelog-app/changelog/issues/79#issuecomment-7904776029): ~7 Mac-min a
full run, no catch in 3 runs). Widgets need a warm simulator (first on a fresh one: 3/3 red on #491, stale
medium timeline or missed banner; after ~30 min of other UI tests ~1/96): on PRs they follow screens' area share, or
night-AX, dark and contrast when that share is empty. Owner 2026-12-20 (rigor change; 100 merge groups since 12-16: 7 red,
2 real `ci-ios-test` failures, 0 in 48 h): merge groups compile only (`ci-ios-test` = unsigned `build-for-testing` of
app, widgets and every test target for a generic simulator, no boot, no tests; #470's tested-head skip skips it too).
Main pushes run `ci-core` + `testflight` only. Full suite (every area and mode, widgets) = ci.yml dispatch
`suite: full` (title "CI full suite") from the controller's autonomy wake (`autonomy.dispatch_full`, sweep or main CI
wake; Actions cron is unreliable): ≥2 h after the last full run (≥12 h while `.github/factory/drain.json` exists: owner
B, [#79 comment 7925401172](https://github.com/changelog-app/changelog/issues/79#issuecomment-7925401172), was 6 h), only when main changed TRIGGERS since it, never while
one runs; per-shard concurrency keeps one. A due run waits while a PR or merge-group shard waits for a Mac, at most
6 h past its gap (`FULL_YIELD`; so ≤18 h in drain; it held 0.6–0.7 of 5 Macs while PR shards queued). Red full run → fix idea naming
the commits since the last green run;
`testflight` never waits for it.
Light and night captures run one test per area (coordinator 2026-12-19, step 3; `AreaScreenshotTests.swift`):
Today (with its AX5 pass), Timeline (corrections, entries, AX entries), Timers, Practice, FailedSave, Settings
(with Account), DayLine. Seeded areas start from the shared synthetic journal. `ci-ios.sh extract` gathers each
mode's shots from all its area tests; dark, night-AX and contrast stay one test each.
Fast fail (coordinator 2026-12-19, owner test-time plan step 1): `scripts/xcfail.py` runs every shard test call,
stops (SIGINT; partial xcresult kept) at a test's last failed attempt (2 with PR retry, else 1) or once the sibling
shard failed (`actions: read`), and annotates `Fast fail: <test>`; the run ends red at once for repair.
`ci-ios-test` runs unit targets (CoreAppTests, ControlIntentTests, ControlIntentAppTests) alone first, same build,
boot and retry: a red unit pass, Swift Testing included, ends the shard in minutes (throughput review 2026-12-21 item 3;
run 50705471833 printed one at 01:31, UI tests ran to 02:03). Drop the split if green overhead beats the catches.
Owner drain 2026-12-19: a merge group also skips ci-ios when its PR head (second parent) passed its iOS round
(`ci-ios-test` + gate) and nothing in `TRIGGERS` changed from that head to the group commit (`ci_paths.tested_head`;
that head's test shard compiled the same tree). Main-push `proof` accepts the same. 12-18/19: ~12 Mac-min per group,
about half qualified.
Owner 2026-12-18 (10 of 14 merge-main conflict
pushes hit `tests/test_ci_ios.py` or `ci-ios.sh`, 2 `qa-tour-steps.json`; each a Mac round): a PR capture set is one
file `scripts/screenshot-sets/<set>.json` (`area`, mode → exact names; extract merges, rejects unknown modes, bad names,
names in two sets and a new area without light and night names; fixtures read the same files); QA tour expected steps live in `QATour/steps/<first word of the
step id>.json`. Adding a set or steps edits no shared list.
TestFlight proof
(coordinator 2026-12-15): job `proof` finds a merge-group CI run on the same SHA whose `ci-ios` passed (or skipped,
with no `TRIGGERS` change since the newest main ancestor whose `ci-ios` passed). `testflight` uploads only with it (one
at a time, newest pending wins), beside the main full suite (coordinator 2026-12-19: a dark or AX5 glitch may reach
one build). No proof (1 of 60 main pushes) → no upload; next proven push uploads. Gate `ci-ios` skips main.
`proof` also prints `app` (owner, [#79 comment 7904776029](https://github.com/changelog-app/changelog/issues/79#issuecomment-7904776029)):
`false` only when GitHub's compare of the push (`github.event.before`...SHA) lists no `ci_paths.APP` path (target
sources, Info.plist, entitlements, privacy manifests, assets, xcconfig, Core, `project.yml`, `Package.resolved`,
XcodeGen pin, `testflight-upload.sh`) → `testflight` skips: same binary as the last build (34 of the last 60 pushes).
Missing or zero `before`, a non-ahead compare, ≥300 files, an API error or no output → upload. A `ci.yml`-only toolchain
change uploads with the next app merge.
Red `main` CI (owner test-time plan A, coordinator 2026-12-19): newest verdict per `ci-core` (push),
`ci-ios-test`/`ci-ios-screens` (full-suite dispatch) and nightly CodeQL `build` (coordinator 2026-12-21: red 2 nights
unseen; red only on a compile step, since findings open their own ideas; idea titled "CodeQL build (Xcode 26.6)", Xcode
26.6 compat only); superseded never-started jobs and CI infra (`guardrail_report.infra`) don't count. Controller `autonomy` (main CI wake or sweep) opens one App `factory:unblocker` fix idea naming the commits
since the newest run where those jobs passed (owner 2026-12-20; exact shape verified like the canary; one open at a
time, never twice per SHA) + one #147 line; assignment takes it first.
Owner 2026-12-18 Mac budget:
`build` (Swift CodeQL + unsigned artifacts) and `qa-tour` run nightly on main tip: the controller's
Owner drain 2026-12-19: while `.github/factory/drain.json` exists, `release-gate` skips every qa-tour job,
autonomy dispatches no Agent QA and opens no iOS canary; CodeQL `build` and testflight still run. The nightly alarm
needs only `build`; the #147 QA line starts "QA paused (owner drain since …)". Delete the file when no open idea is
left but parked ones, or on the coordinator's word.
autonomy wake dispatches ci.yml once per UTC day (Actions cron is unreliable) and posts one #147 line
per day when `build` and `qa-tour` have not both passed in 26 h (a 60-min cancel or failure counts as missed); a sweep wake also posts
one #147 line a day: last passing QA tour, last run where shipped-tour steps `light:privacy-today` and `light:privacy-bottle` both passed (app-switcher privacy, artifact `qa-tour-shipped-manifest`; coordinator 2026-12-19), and Agent QA coverage age, oldest areas first (factory review 2026-12-18); controller job `flakes` (sweep wake) posts one #147 line per day of first-attempt
XCTest failures in ci-ios shards, retried or not, costliest sites first (factory review 2026-12-18); ubuntu `release-gate` skips one that already passed on a re-run.
They were 881 + 542 Mac-min/day per push. Artifact
proves compile only. Owner decision 2026-12-14: `testflight` job (CI, after
tested-tree proof, `main` push only, env `testflight`) archives unsigned, ad-hoc signs
each bundle with its target entitlements, signs at
export with cloud-managed Apple Distribution via App Store Connect API key
(no registered devices needed), then inspects the exported IPA. App and widget
need production push and the shared App Group; only the app needs Sign in with
Apple. The app's bundled sync settings must match the release environment.
CI uploads that IPA for internal testing, build number = run number. altool app ID: optional
`vars.ASC_APP_ID`, else App Store Connect API `GET /v1/apps?filter[bundleId]=` with the same key
(JWT via `openssl`, token on curl stdin); ≠1 exact match → red. Runner literal `xcode-27`
+ Xcode 27.2 (iOS 27 SDK; vars expression 4× unacquired 2026-12-14). Missing setting → `::error::` naming it, red; no
readiness gate (2026-12-17: unset `ASC_APP_ID` skipped builds 1298–1341 green). Install: [owner setup](OWNER-SETUP.md#install-changelog-with-testflight).
Xcode (owner decision 2026-12-17: iOS 27 only, iOS 27 SDK; uploads got ITMS-90725 on 26.5):
every app-running macOS job (shards, `qa-tour`, `testflight`, Agent QA) runs on literal
`xcode-27` with `DEVELOPER_DIR` = Xcode 27.2; `scripts/require-xcode.sh` fails red when the
pinned Xcode or its SDK major is missing, never the image default. Only `build` (Swift
CodeQL) uses `macos-26` + Xcode 26.6. Simulator picks require an iOS 27 runtime.
`workflow-invariants.rb` rejects an unpinned macOS job or a dynamic runner.

Agent QA ([ADR 0018](decisions/0018-agent-qa.md)): `agent-qa.yml` (dispatch,
`main`, `xcode-27` + Xcode 27.2, env `factory`, read-only) runs one Copilot CLI session
with `ios-simulator-mcp` against a fresh simulator: tired parent at 3 a.m. +
partner. Sign the simulator build ad hoc. Verify App Group entitlements in
the app and widget before install. Areas in `.github/agent-qa/areas.json` (every shipped PRODUCT
item, test-pinned) least recently covered first. App switcher privacy is tour-only: ios-simulator tools cannot open the switcher (coordinator 2026-12-19). Artifacts `agent-qa` (14
days): `report.json` verdict and `area` per flow, `report.md`, PNGs;
`agent-qa-report` = `report.json` alone, the coverage history. Shell tool denied.
Run dispatches gh-aw `factory-qa-judge`: at most 5 `factory:qa` ideas
(structured fields), one #147 summary with `Last covered` per area. Verifier takes gh-aw's normalized body
(spaced step list, `[url](url)` artifact link, `model:` in marker; #303, #353 sat unplanned 30 h). Recovery names the
owner in `aw_context` for gh-aw's role gate (judge author github-actions has none; run 50023707175). Planner admits them only after API
verification of judge + QA runs (planner recovery, FIFO). Redesigns → #79
cards (controller). Controller sweep wake dispatches Agent QA once per UTC day
when `App/` or `Packages/` changed since the last run.

QA tour: CI job `qa-tour` runs on the nightly main dispatch (backstop for PRs that skip
`ci-ios-screens`), never
as a required check. Coordinator 2026-12-18 (option B; run 50419238343 stopped at 60 min before the modes): Mac jobs
`qa-tour-shipped` (shipped flows + tab titles + Release hook check, 80 min: measured 68) and one job per enabled
mode (`QA_TOUR_PART=modes`, `QA_TOUR_MODES`); ubuntu `qa-tour` merges the artifacts and validates, so its success means
all passed. Coordinator 2026-12-19: enabled modes light and AX5 (`.github/factory/qa-tour.json`); dark and night
paused until the caregiver dialog failures are fixed (light and dark had stopped at the bottle step since 2026-12-16;
only AX5 ran in full). Validation skips paused-mode steps that did not run; #147's daily QA line names the pause. `scripts/qa-tour.sh` runs target `QATour` on a fresh
simulator with synthetic entries. `ci-ios` builds the target without running it.
The tour uses the same signing and entitlement check. It checks the day line
and bottle, left and right glyphs in synthetic faces, then installs the
small Care times widget before saving a synthetic bottle.
Open `manifest.json` beside its PNGs in artifact `qa-tour` (14 days).
`failed` includes missing selectors; `notShipped` means a planned feature;
`notCovered` explains a capture limit. CI checks the step list and evidence.
Shortcut replies come from the shipped handlers; no Siri voice activation.
Privacy steps capture the inactive app switcher. They pass only when the
card’s content area matches the light cover color. If SpringBoard does not
expose the card, the manifest records why the step could not be covered.
`baseline/` keeps the wider palette captures, accessibility audits and timing.
