# Two-caregiver sync: rollout

14 factory ideas, one PR each, in order. Section numbers (§) refer to
[`docs/sync-design.md`](sync-design.md). Owner setup steps (O1 to O3) are in
[`docs/OWNER-SETUP.md`, "Two-caregiver sync"](OWNER-SETUP.md#two-caregiver-sync).

- Owner setup needed before assignment: ideas 1 (O1), 6 (O2), 8 (O3).
- Run in parallel: ideas 2 to 5 (groundwork, no backend) alongside 1 and 6.
- Every idea: synthetic data only; "Saved" only after the verified local write;
  no new third-party SDK except `supabase-swift` (idea 6); Core stays
  framework-free.
- Real entries on since 2026-12-24 ([#525](https://github.com/changelog-app/changelog/issues/525), §15). Practice parts below are history.

## Real journal checks (#524)

Use synthetic entries only.

1. Run `swift test --package-path Packages/Core` in Debug: `RealSyncTests`,
   `SyncRaceTests` (two phones at once), `SharingReturnTests`, `LogRestartTests`,
   `TwoLogsTests` (one caregiver ID in two logs), `LastBuildFilesTests` (files from before an update).
   Check receipt mismatch, catch-up before upload and retry after checkpoint loss.
   Entries removed before sharing must stay on this phone and in its backups
   ([choice A](https://github.com/changelog-app/changelog/issues/524#issuecomment-7973166569)).
2. Run `CoreAppTests` in Debug. `CaregiverFlowTests` covers setup and sharing exits.
   `SharingDataBoundaryTests` checks bulk write restrictions and checkpoint cleanup
   on sign-out, account deletion and phone erase.
   `EncryptedPassTests`, `EncryptedEndTests`, `EncryptedSwitchTests` and `LogKeyRecoveryTests` run whole made-up
   phones against `PretendLogServer`. Run `supabase test db` against local migrations.
3. Run `QuickLogScreenshotTests/testRealJournalSharing`, then the caregiver QATour.
   Debug simulator only: `-qaJournal <fresh UUID> -qaCaregivers owner --fake-account-signed-in`
   or replace `owner` with `join`. The journal lives under `QATour` in temporary
   storage. Membership and transport stay in memory. Check Add and Archive,
   roster, Synced, Leave and End. `join` starts with 132 entries;
   `-qaRealSyncHistory YES` starts with two from an earlier shared log.
   `-qaSyncOutage YES` keeps the server down and shows the clock warning until Retry.
   `-qaSwitch YES` starts with a readable log from before, `-qaKeyLost YES` without the key,
   `-qaStoredBox newer` or `damaged` with a box this phone can't read.
   Use `-qaSharingStatus waiting`, `-qaSharingStatus offline` or
   `-qaSharingStatus failed` to stage sync status after Add.
   Check the entry count, date range, Offline, Couldn’t sync and entries waiting.
   Compare light, dark and AX5 captures.
   With VoiceOver on, swipe through the history choices and the Settings
   sharing row. Check that the selected choice, status and row action are spoken.
4. CI rejects QA launch keys in the Release executable.

## 1. Prove Supabase can send Apple pushes

Owner setup: O1. blocked_by: none.

- Adds `supabase/config.toml` (§13), migration `apns_token_cache`, shared
  `supabase/functions/_shared/apns.ts` (provider token, cache, HTTP/2 `fetch`;
  no third-party runtime dependencies) and function `apns-selftest` (§16).
- Adds `.github/workflows/supabase-deploy.yml` (§14) and pins its shape in
  `scripts/factory/workflow-invariants.rb` and its test. Missing secrets: notice
  and green.
- `ci-core` runs `deno check`, `deno test` and `scripts/check-migrations.sh`.
- Done when the first deploy run after merge shows every self-test line passing.
  If any fails, the run is red and ideas 7 to 14 wait for an owner decision.

## 2. Use event format v2 for journal lines

Owner setup: none. blocked_by: none. Coordinate with open PR #240.

- `CareEvent` encodes v2 (§2) with all kinds, including `pumpStart`, `pumpStop`,
  `pump` and bottle `milk`; decodes v1 and v2.
- `at` is Unix milliseconds, rounded at creation; own-write read-back stays
  byte-exact.
- Valid but unknown lines are kept verbatim, skipped and counted; malformed
  middle lines are corruption; incomplete last line rule unchanged.
- If #240 merged first, its correction maps to v2 `correction` with `observed`;
  otherwise #240 adopts it. Lands before #234.
- Tests: round trip of every kind, v1 fixtures, unknown type and enum value.

## 3. Merge entries from another phone and upgrade history

Owner setup: none. blocked_by: 2.

- Persisted HLC with quarantine (§3.2).
- `Journal.merge` with semantic equality and counted integrity conflicts (§3.1).
- Staged atomic rewrite helper; deterministic v1 to v2 upgrade (§2.1); a crash
  leaves the old file or the full new one.
- Persisted set of server-confirmed IDs; pending = journal minus confirmed.
- Tests: identical histories upgrade identically; merge is idempotent; conflicts
  never overwrite.

## 4. Build the timeline from any arrival order, with concurrent timers

Owner setup: none. blocked_by: 3, #240.

- Projection per §3.3: sessions by start ID, clamped earliest stop, held
  events, `openSessions` across nursing and pumping (pump timer gone since #807; old lines only).
- Causal corrections with `observed`; undo stop reopens the same start ID; a
  deleted entry stays deleted.
- `append` validates by session ID; a stop on a closed session writes nothing
  and returns "already stopped by X at T" (§3.4).
- Permutation property test; §3.6 as a test; pumps excluded from feeds, the
  estimate and the widget snapshot.
- Adds `fixtures/sync/*.json` session cases, read by Core tests.

## 5. Show who logged each entry and its sync status

Owner setup: none. blocked_by: 4.

- Practice entry point: Debug launch argument `-syncPractice fake`; no
  Settings switch ([owner choice A](https://github.com/changelog-app/changelog/issues/280#issuecomment-7751068927)).
- `SyncTransport` protocol and an in-memory two-phone fake; `QuickLogStore`
  merges through it.
- Attribution (§4) and status lines (§8) on Today and Timeline, hidden while
  sync is off; "Already stopped by Partner at 3:10 AM" banner without success
  haptic.
- `SyncPolicy.realDataEnabled = false`; practice journal (separate file, seeded
  with made-up entries); test that the real journal never reaches the transport
  while false (§15).

## 6. Sign the app for push and Sign in with Apple

Owner setup: O2. blocked_by: none.

- Adds `supabase-swift` (pinned) to the App target only; Core boundary check
  passes.
- `testflight` job writes `Config/Sync.xcconfig` from `SUPABASE_URL` and
  `SUPABASE_PUBLISHABLE_KEY`; PR builds leave sync unconfigured.
- App and widget: production push and App Group. App only: Sign in with Apple
  ([owner choice A](https://github.com/changelog-app/changelog/issues/281#issuecomment-7751067566)).
- Updates the `testflight` invariants and `docs/OWNER-SETUP.md`.
- App Privacy notes: health and fitness data plus user ID, linked, app
  functionality only. Another list since encryption: [owner setup](OWNER-SETUP.md#what-to-declare-under-app-privacy).

Amendments to the [#281 implementation plan](https://github.com/changelog-app/changelog/issues/281#issuecomment-7750924172):

- **Step 4:** The [coordinator decision](https://github.com/changelog-app/changelog/issues/281#issuecomment-7783844305)
  removes the Today notice and its UI test and QA tour step. TestFlight config
  is verified by `scripts/testflight_sync_gate.py`, not by a footer.
- **Step 6:** Keep [#272](https://github.com/changelog-app/changelog/pull/272)
  instead of profile-backed archive signing, which needs a development profile on
  a team without registered devices. Archive unsigned, then ad-hoc sign embedded
  bundles before the app, using each target's entitlements. Distribution signing
  happens at export. Check both exported signatures and the bundled sync settings
  before uploading that same IPA (§14).
- **Release proof:** PR fixtures test upload rejection, not Apple provisioning.
  Keep [#281](https://github.com/changelog-app/changelog/issues/281) open until a
  main-branch `testflight` run exports, verifies, and uploads the signed IPA.
  If export or verification fails, stop before upload and record the blocker there.

## 7. Create the shared-log database and its access rules

Owner setup: none (uses O1). blocked_by: 1.

- Migrations for every table, trigger and RPC in §6 and §7; `events` in the
  Realtime publication.
- pgTAP tests in `ci-core` on the local stack (§14): allow and deny cases per
  table and RPC, invite expiry and single use, no client update or delete on
  `events`, function-only tables unreadable.
- `scripts/check-migrations.sh` passes; existing migrations unchanged.
- Done when the deploy run after merge applies the migrations.

## 8. Sign in with Apple and delete your account

Owner setup: O3. blocked_by: 6, 7.

- Native Sign in with Apple with nonce, then `signInWithIdToken` (§11).
- `delete-account` function (§11) with Apple calls stubbed in Deno tests.
- In-app "Delete account" with confirmation and fresh Apple authorization;
  journal kept unless "Also erase the journal on this iPhone" is on.
- Signing out keeps the journal; Settings > About shows account state.
- Server cleanup uses the [shared-log migration](../supabase/migrations/20261217140000_shared_log.sql):
  deleting the Auth user cascades to `invites.consumed_by`. Never set it to
  `NULL`; an unexpired invite would become usable again.
- On sign-out or deletion, clear the app's Keychain session and the real
  journal's `sync-state.json`, `confirmed-ids.json` and `live-*.json`. Keep the local widget
  snapshot with the journal unless the caregiver chooses erase.
- Idea 8 stores no membership cache, device ID, widget credential or upload
  queue on the phone. The widget reads dates from the snapshot; it has no
  account key. Practice computes pending IDs from its separate journal and
  confirmations. Release blocks real transport. When later ideas add
  account-bound storage, clear it on **both** sign-out and deletion, even
  when the journal stays. Test each store after reopening.
- Synthetic screenshots.

## 9. Invite your partner in person

Owner setup: none. blocked_by: 5, 8.

- Settings > Caregivers: create a log (practice while the flag is off), choose a
  display name, show a QR with the invite code, log ID and key (10 minutes, single use).
- Scan, sign in with Apple, enter a name or confirm the existing name.
  Join immediately. Superseded 2026-12-29
  ([#883](https://github.com/changelog-app/changelog/issues/883)): a member's own extra device returns
  by Apple sign-in, no invite; it chooses only about entries the log lacks.
- Join prompt: "This iPhone has 132 entries from Jan 3 to Jan 5. Add them to the
  shared log?" Add merges by ID; Archive keeps them on that phone.
- First opt-in runs the history upgrade (§2.1).
- UI tests with the fake transport; synthetic screenshots.

## 10. Sync entries live between phones

Owner setup: none. blocked_by: 9.

- Supabase transport: upload pending lines, `put_summary`, Realtime subscribe
  plus catch-up with the 5-second rewind (§8).
- Status and Diagnostics screen, including the paused-server message (§12).
- Clock-skew warning (§3.5).
- Practice log syncs between two TestFlight phones; real journal blocked by the
  flag.
- Tests with recorded fixtures for upload, catch-up, duplicate key and outage.

## 11. Leave, remove a caregiver, delete the shared log, erase this iPhone

Owner setup: none. blocked_by: 10.

- Flows and copy per §5; each says what stays where.
- Leave or remove another caregiver by deleting the non-owner `members` row.
  Its `devices` and `activity_tokens` rows cascade. Only the owner can delete the `logs` row.
- "Sharing ended. Entries stay on this iPhone." on other phones.
- pgTAP: a removed member can't read the log.
- Synthetic screenshots.

## 12. Push updates to the other phone

Owner setup: none (uses O1). blocked_by: 10, 1.

- Registers the APNs token in `devices`; remote-notification background mode;
  background push triggers catch-up and the widget snapshot.
- Device marks with the `pg_net` hook, `push` function sweep and
  delivery with leasing, token cleanup, `push-sweep` cron (§9.1, §9.2).
- Background limit with `bg_dirty` catch-up (§9.2).
- Deno tests: payload builders, replaying a job sends nothing twice.
- pgTAP: which devices a change marks, and when each push may go.

## 13. Show the feed timer on both phones' Lock Screens

Superseded 2026-12-23 ([#662](https://github.com/changelog-app/changelog/issues/662)): timers stay on the device that started them.

Owner setup: none (uses O1, O2). blocked_by: 12, #230.

- `FeedTimerAttributes` in the widget extension (§10); local start with
  `.token` for nursing (pumping too until #807); uploads activity and push-to-start tokens.
- `push` creates a channel per nursing session and sends `la_start`,
  `la_update`, `la_end` (§9.2, §9.3); undo stop restarts; sweep deletes
  channels after 12 hours.
- App ends closed and duplicate activities.
- Test: Live Activity payloads contain only the allowed keys (§9.3).
- Synthetic Lock Screen and Dynamic Island screenshots.

## 14. Keep widgets fresh when the other phone logs

Owner setup: none (uses O1, O2). blocked_by: 12, #230.

- `WidgetPushHandler` token upload; `push` sends widget pushes (§9.2).
- Widget key, `register_widget_key`, `widget-summary` function; provider fetches
  with snapshot fallback (§10).
- "Updated 3:05 AM" on widgets; pumps never shown.
- Tests: `widget-summary` returns only times for the key's log (since #731 also
  [widget content](sync-design.md#94-widget-content)); an unknown key gets 401.
