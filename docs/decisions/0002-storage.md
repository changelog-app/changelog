# Shared storage and local journal

Status: Accepted

## Context
Two caregivers need shared data and fast local interactions.

## Decision
Phase 2: use Firestore and Firebase Auth with Sign in with Apple on the
Spark free plan. Keep a thin on-device journal and App Group snapshot for
widgets and shortcuts. Say "Saved" only after a locally verified write. Keep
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

Sync each append to disk and read it back before confirming a save. Replay
complete lines on launch; discard an incomplete final line before the next
append. Match nursing stops to starts by event ID. Store only the bottle
unit preference in `UserDefaults`; keep event data in the journal. No App
Group or backend for quick log.

## Consequences
Design offline reconciliation and privacy before implementation. Phase 1A
shipped no backend.

## Prototype display preferences
Use SwiftUI `@AppStorage` with standard app `UserDefaults` for synthetic
appearance. Default to `system` on clean install. `light` and `dark` overrides
survive relaunch without a new dependency or backend. Decision only:
`App/ChangelogApp.swift` has no appearance preference on merged `main`.

Store only `system`, `light`, or `dark`; never store personal or production
data in this preference. Keep it in the SwiftUI app, outside Core and the
Phase 2 shared-storage path. Do not sync it or send it as telemetry.
