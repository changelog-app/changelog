# Crash and usage reports with Sentry

Status: Accepted. Owner decision 2027-01-01, from chat: "i want to use sentry for usage + crashes/perf".
He approved the words of the question and of the [privacy policy](../PRIVACY.md#crash-and-usage-reports-if-you-say-yes) the same day,
and decided: question is a step of its own in the first run; people who update get it in Settings only.

**Live since 2027-01-02.** Owner, from chat: "It should all be realtime, why is there a delay?", then "thats fine - telemetry should be realtime -
and we should log anything that would help us identify issues", and "we need much more gradnular breakdowns". Replaces this record's first rules
(only the day, sent on a later day, no count, no spans, no sessions, no logs). Old yes doesn't carry over: everyone is asked again, a no stays a no.

Replaces "No unrelated third-party analytics SDKs" in [PRODUCT](../PRODUCT.md#non-goals), for this one SDK.

## Context
Friends test the app. Owner sees no crash details, no speed on their iPhones and not which parts get used.
App promises that only the iPhones in a log can read it ([ADR 0028](0028-encrypted-shared-logs.md)). Reports must not weaken that, not even
indirectly: our own server can't tell a feed from a diaper, so Sentry must not either.

## Decision

Sentry, free plan, United States. One tool for crashes, hangs, speed, problems and use. Alternative: Apple's reports only. They name no
slow step and no failed one: for two weeks no iPhone could save a key to the Keychain (-34018, #983), and nobody knew.

**Ask first.** [Guideline 5.1.1(ii)](https://developer.apple.com/app-store/review/guidelines/#data-collection-and-storage) wants consent for usage data, anonymous or not.
One question, two equal buttons, once per version of the question. Switch: Settings > About > Share reports.

- Before a yes: Sentry not started, no file, no ID, no request. What happens before the answer is read waits in memory.
- New people: last page of the introduction. Update: first tap on Settings while no feed, backup or account action runs and nothing else is open.
  Never over Today or Trends.
- `ReportFiles.Consent` names the question it answers. More in the reports than the question says → raise its version, everyone is asked again.
- Off or Erase this iPhone: network gate closes first, running uploads end, then Sentry, then its folder and log, limits and ID go.
- Yes lies in a folder outside backups. A no may travel in one: nobody who declined is asked again. Both are files:
  before the first unlock iOS shows settings as empty, and a no would look like no answer.
- Build without `SENTRY_DSN` (every debug build, every CI build): no question, no switch. After a build with one, the answer stays on the
  iPhone, with its ID and Sentry's files, and nothing runs: with the address back, nobody is asked twice.

**One list, one way out.** `Core/Reports/ReportNames.swift` has every name, field and word, `ReportCause.swift` every error domain and code.
`App/Reports/ReportFilter.swift` builds each crash, problem, log, breadcrumb and number again from them, each value with the form it must have;
`ReportEnvelope` writes traces and profiles field by field. Rest is dropped. `ReportPrivacyTests` plants private values in every field of
every kind, in a crash file as iOS leaves it and in a profile, runs them through the real SDK and reads what it hands to iOS. Headers iOS adds itself
were read once on a local server: it named the iPhone's languages, now `*`.

| Leaves | Never leaves |
|---|---|
| Kind of crash, addresses in our code, names of loaded binaries, length of a hang | Error messages, registers, memory, file paths |
| Step that failed, domain and code of the error, HTTP status, which request | Message, address of the request, anything from the answer |
| Trace: steps with start, length, main thread or not | Which drawer, which kind of entry |
| Rounded sizes: bytes, lines, entries, days, uploads | One entry's length, exact numbers |
| Time of each, cold or warm start, rough time since the last opening | Time zone, language |
| Low Power Mode, heat, app and iOS version, iPhone model | Device name, free space, battery level |
| Feature used, page shown, drawer opened or closed, entry saved, pass with its result, permissions | Screen content; that a timer was started or a measurement saved |
| Random ID of this installation | Log, account and entry IDs, keys, codes, IP address, city |

Registers go because a short Swift text fits into two of them. Addresses outside a loaded binary go because they can be text, too.

**Never the kind, also not by comparing.** With real times, small differences would tell:

- Running timer isn't uploaded, so "saved" without an upload means a feed began. Start, side switch and their undo say nothing:
  `Report.hush` drops saves, passes and widget updates for 10 seconds. Looks like a drawer that was closed again. Siri and widget don't count a start.
- Measurements the same: on Trends nothing else can be saved. There the drawer and + go unmentioned, too.
- Birth date and sex that can't be saved: `save entry`, no name of its own. Refusal with a kind in its name: `other`, without what it holds.
- Stop on Today counts as ring, Stop on the Lock Screen as widget.
- Steps and sizes of a save are the same for every kind: `ReportKindTests`, `everySaveOfTheStoreLooksTheSame`. New kind or new step → extend them.
  Whatever one entry can cause is one lowest step: 100,000 bytes, sent, received or in the journal (500 of the longest emoji make an
  upload of 66 KB), and 10 lines, entries, days or uploads. Above: two digits.
- Left: how many milliseconds a save took. And a crash or hang names its place in the code, which can be one kind's drawer. Policy says so.

**Times can be matched.** Our server knows when an account sent something, Sentry when an entry was saved. Whoever reads both could tell whose
installation ID it is. Policy says so, and that the owner doesn't. Nothing in the repo joins them, keep it so.

**Limits.** Free plan: 5,000 errors a month. Same failure: 3 reports a day, 10 minutes apart, with its count; 20 a day per iPhone in all, kept on disk.
Everyday causes (offline, locked iPhone, used-up code) only as a log. Traces: 6 a minute and 60 an hour per name. Notes: 20 and 200.

**Times.** `StepTimes` notes only clock values. What becomes of them is decided on a background queue after the screen has changed. Steps of other tasks
count for what the person waits for. `uncovered_ms` is what no step covers. Traces are our own envelopes, given to the SDK through
`SentrySDK.internal.envelope` (private interface, version pinned): the SDK's own spans carry fields no filter reaches. So every trace it makes itself is dropped.

**Sessions.** One is a time on the screen. Without UIKit the SDK can't see that, so the app starts, ends and flushes. Sentry would name a session after an
ID of its own: its `INSTALLATION` file gets the reports' ID first.

**Profiles until 2027-01-15, 00:00 UTC.** Free only in the trial, so `ReportProfiler.end` stops them without a new build. Functions of the app's start, coming back and
opening Trends, about 100 samples a second. Not drawers, saves and passes: functions there name the kind of entry (coordinator asked for them, rule above wins).
Same reason: thrown away if a timer ran or a drawer was open at any moment of it, and half of the rest isn't made, so that a missing one says nothing. Trace says `profiled`.
Addresses only, names come from the symbols at Sentry. After that date: iOS's own diagnostics of slow starts (`MXAppLaunchDiagnostic`).

**City.** Sentry writes `user.geo` on every step of a trace, and the project's rule covers only the trace itself. An empty `geo` from the app stops it.
Checked 2027-01-02 in the test project: no city and no IP address in traces, logs, numbers and problems.

**Off in the SDK:** default PII, request tracking and its breadcrumbs, trace headers, file and Core Data tracking, all swizzling, automatic
sessions and traces, app hang (deprecated) and watchdog guessing, scope persistence, memory introspection, client reports, raw MetricKit payloads.
Hangs, slow starts and crashes outside Sentry's own handler come from MetricKit, with the time iOS gives.
Replay, screenshots, view hierarchy, touch tracking and feedback form aren't in the product we link.

**Dependency.** `Sentry-WithoutUIKitOrAppKit` 9.38.0, app target only, never the widget extension. `Packages/SentryBinary` names this one binary with
version and checksum: Sentry's package makes SwiftPM fetch all seven, 918 MB per CI Mac. Not in `Package.resolved`, no Dependabot:
update version and checksum by hand, run `ReportPrivacyTests`, read the changelog for new automatic parts.

**Cost.** App: 2.6 MB more installed, 1 MB more to download, measured in a release archive. Xcode would ship 8 MB more, data for
merging the library into another binary: `testflight-upload.sh` strips it before signing. Launch: one more library to load, also without a yes. Sentry starts one
second after Today can be used, file work off the main thread (4 to 12 ms in all on a Mac).

**Symbols.** TestFlight job uploads them after the release with an organization token (`org:ci`). Step can't fail the job, and runs after
Apple's key file is deleted: it starts Sentry's tool.

## In Sentry, by hand
No storing of IP addresses, data scrubbing with defaults, rule that removes `user.geo` and `user.ip_address`. On for project `changelog`.
Test data goes to project `changelog-test`, never to `changelog`.

## Consequences
- Something new to send → `ReportFilter` and its test, this table, policy, `App/PrivacyInfo.xcprivacy`, App Privacy in App Store Connect.
- Crash before Today shows has no report from Sentry's own handler. MetricKit's comes with the next start that gets that far.
- Widget extension has no Sentry and can't report. App's side of the widgets does.
- Live Activity that can't start isn't reported: only a feed has one.
- [Kept](https://docs.sentry.io/security-legal-pii/security/data-retention-periods/) 30 days; crashes and problems 90 days for what arrives while the account is in its trial, 30 after. Sessions aren't in Sentry's table.
- Remove again: delete `App/Reports`, `Packages/SentryBinary`, their lines in `project.yml`, the question's page, `SENTRY_DSN` and the upload step.
