# Shared storage and local journal

Status: Accepted. Phase 2 superseded by
[ADR 0017](0017-two-caregiver-sync-supabase.md).

## Context
Two caregivers need shared data and fast local interactions.

## Decision
Phase 2 (Firestore, Firebase Auth, Sign in with Apple, Spark plan):
superseded by [ADR 0017](0017-two-caregiver-sync-supabase.md), Supabase Free.
Keep a thin on-device journal and App Group snapshot for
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
append. Match nursing stops and side switches to the open start by event ID.
A switch adds an event without changing the start time
([recorded choice A](https://github.com/changelog-app/changelog/issues/222#issuecomment-7719489826)).
Store the bottle unit and display preference in `UserDefaults`; keep event
data in the journal. No App Group or backend for quick log.

## Consequences
Offline reconciliation and privacy: [sync design](../sync-design.md).
Phase 1A shipped no backend.

## Prototype display preferences
[ADR 0016](0016-design-language.md) replaces the proposed synthetic
appearance override with Pebble. Follow system light/dark unless night is
active. Store only `off`, `on` or `automatic` (default) in
`@AppStorage("nightPalette")`. Keep this preference local to the app.
Do not sync it or send it as telemetry.
