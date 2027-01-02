# Crash and usage reports with Sentry

Status: Accepted. Owner decision 2027-01-01, from chat: "i want to use sentry for usage + crashes/perf".
He approved the words of the question and of the [privacy policy](../PRIVACY.md#crash-and-usage-reports-if-you-say-yes) the same day,
and decided: question is a step of its own in the first run; people who update get it in Settings only.

Replaces "No unrelated third-party analytics SDKs" in [PRODUCT](../PRODUCT.md#non-goals), for this one SDK.

## Context
Friends test the app. Owner sees no crash details, no speed on their iPhones and not which parts get used.
App promises that only the iPhones in a log can read it ([ADR 0028](0028-encrypted-shared-logs.md)). Reports must not weaken that, not even
indirectly: our own server can't tell a feed from a diaper, so Sentry must not either.

## Decision

Sentry, free plan, United States. One tool for crashes, hangs, speed and use. Alternative: Apple's reports only. They name no
slow screen and no used feature.

**Ask first.** [Guideline 5.1.1(ii)](https://developer.apple.com/app-store/review/guidelines/#data-collection-and-storage) wants consent for usage data, anonymous or not.
One question, two equal buttons, never again. Switch: Settings > About > Share reports.

- Before a yes: Sentry not started, no file, no ID, no request.
- New people: last page of the introduction. Update: first tap on Settings while no feed, backup or account action runs and nothing else is open.
  Never over Today or Trends.
- Off or Erase this iPhone: network gate closes first, running uploads end, then Sentry, then its folder and log, waiting days and ID go.
- Yes lies in a folder outside backups. A no may travel in one: nobody who declined is asked again. Both are files:
  before the first unlock iOS shows settings as empty, and a no would look like no answer.
- Build without `SENTRY_DSN` (every debug build, every CI build): no question, no switch. After a build with one, the answer stays on the
  iPhone, with its ID, waiting days and Sentry's files, and nothing runs: with the address back, nobody is asked twice.

**One way out.** `App/Reports/ReportFilter.swift` builds each report again from a list of fields, each with the form its value must have.
Rest is dropped. `ReportPrivacyTests` plants private values in every field of an event, in a crash file as iOS leaves it and in a
metric, runs them through the real SDK and reads what it hands to iOS. Headers iOS adds itself were read once on a local server: it named
the iPhone's languages, now `*`.

| Leaves | Never leaves |
|---|---|
| Kind of crash, addresses in our code, names of loaded binaries | Error messages, registers, memory, file paths, thread names |
| Length of a hang, signal number | Breadcrumbs, screen content, attachments |
| Day | Hour, time zone, language |
| App and iOS version, iPhone model | Device name, free space, battery |
| Random ID of this installation | Log, account and entry IDs, keys, codes, addresses |
| Log length: under 500, under 3,000, more | Number of entries |
| Once a day: feature was used | How often, when, which kind of entry |
| Once a day: usual and slowest time of six steps | Each single time |

East of UTC a crash in the first hours of a day gets the day before: Sentry replaces a time still to come with the second the report arrived.

Registers go because a short Swift text fits into two of them. Addresses outside a loaded binary go because they can be text, too.

**No spans, no sessions.** Both carry the second the app was opened, often the second before an entry. Speed is measured by
`AppReports`, kept on the phone for the day, with the versions that ran, and sent as application metrics on a later day. MetricKit's own daily numbers stay off:
one value per launch. Hangs, crashes before Sentry starts and crashes in the background come from MetricKit as diagnostics.

Sentry notes when a report arrives. No setting turns that off. It says "app was open", since numbers wait for a later day.

**Off in the SDK:** default PII, request tracking and its breadcrumbs, trace headers, file and Core Data tracking, all swizzling, sessions,
app hang and watchdog guessing, scope persistence, memory introspection, client reports, logs, raw MetricKit payloads.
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
No storing of IP addresses, data scrubbing with defaults. Both on for project `changelog` since 2027-01-01.

## Consequences
- Something new to send → `ReportFilter` and its test, this table, policy, `App/PrivacyInfo.xcprivacy`, App Privacy in App Store Connect.
- Crash before Today shows has no report from Sentry's own handler. MetricKit's comes with the next start that gets that far.
- Kept 30 days; crash reports 90 days for what arrives while the account is in its trial.
- Remove again: delete `App/Reports`, `Packages/SentryBinary`, their lines in `project.yml`, the question's page, `SENTRY_DSN` and the upload step.
