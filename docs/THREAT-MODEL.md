# Factory threat model and hardening plan

Public repository. Active controls below are checked against workflow and
script code on `main`. GitHub settings and hardening requirements are not
proof of enforcement.

## Owner decisions and evidence

- Free-text notes stay in the local journal, device backups and manual JSON exports. The app
  shows them among Today's entries and in the edit drawer; keep them out of save feedback,
  Siri replies, widgets and Lock Screen content. Text of a new note not added yet stays in memory
  until added, erase or app quit; never on disk, never logged
  ([recorded choice A](https://github.com/changelog-app/changelog/issues/233#issuecomment-7732022835)).
- The app never covers its content when inactive. The app switcher may show the log and
  notes ([owner, from chat](https://github.com/changelog-app/changelog/issues/802#issuecomment-8147037965))
  and the partner invite code ([recorded choice A](https://github.com/changelog-app/changelog/issues/802#issuecomment-8148527874)).
  A code also holds the log's key. So the app covers the code, and only the code, whenever it is inactive:
  the invite and the code for a new iPhone ([#939](https://github.com/changelog-app/changelog/issues/939)).
  Any iPhone in the log shows the second one, without Face ID or passcode, with a warning (owner 2026-12-31). It holds log ID and
  key, no invite: no membership, no request to show it. In memory until hidden, page left, sign-out or sharing ends.
  Anyone who scans an unused code within ten minutes can sign in with Apple and read the
  shared log. Whoever keeps a picture of it keeps the key, but reads nothing without membership. iOS keeps the switcher behind device unlock. Widget and Lock Screen rules below stay.
- Manual backups contain plaintext care history, including edited and hidden
  entries. The caregiver chooses a destination in the system share sheet. A
  recipient can read or copy the file; Changelog cannot retract it. The app
  protects the temporary file and does not upload it. Files imports are
  untrusted. Validate the format and IDs before merging; never log file contents
  ([recorded choice A](https://github.com/changelog-app/changelog/issues/234#issuecomment-7732021160)).
- Huckleberry CSV imports stay on device. Bound the Files read and row count;
  reject the whole file if a row is malformed. Show counts and dates before
  confirmation. Never log file names, row contents or notes. Use only synthetic
  exports for tests and screenshots.
- Home Screen widgets reveal up to 48 feed and diaper marks from the last 12 hours.
  VoiceOver can read the last bottle amount, nursing side and diaper kind on all sizes.
  The large widget also reveals their totals.
  Lock Screen widgets (Care times, Next feed estimate) and StandBy
  expose only times. Lock Screen times stay visible while the phone is locked, including
  Always On ([owner choice L5 B on #79](https://github.com/changelog-app/changelog/issues/79#issuecomment-7884069023)).
  Anyone who sees the phone can read time since the last feed and diaper, the next feed
  estimate and the last 12 hours as dots. Never kind, side, amount or names. The system's
  Allow Access When Locked switch for Lock Screen widgets hides them until unlock.
  Home Screen and StandBy mark all care values `privacySensitive` for system redaction.
  Gallery previews use synthetic data.
  The extension cannot read the private journal. Its local App Group file holds only
  the [approved fields](decisions/0002-storage.md#widget-snapshot). It excludes notes,
  growth, birth date, sex, names, milk type and all pump data.
  Care times never displays pumps. Beside it, `phone.json` holds the running nursing start, two
  settings and one ID computed from all entry IDs. The files stay unreadable until first unlock
  after restart and are excluded from backups. The remote widget answer has its own
  [field list](sync-design.md#94-widget-content).
- Quick log shows running timers and accepts taps in locked StandBy after first unlock
  ([choice A](https://github.com/changelog-app/changelog/issues/435#issuecomment-7875951609)).
  Anyone holding the phone can log diapers, change a visible timer or repeat a bottle
  without authentication ([#664 choice A](https://github.com/changelog-app/changelog/issues/664#issuecomment-8018608849)).
  A mistaken tap can add a real entry. Correct it in Today's entries.
  Only the app reads the last usable bottle's amount and milk type from the journal.
  Without one, Bottle opens the sheet. The app rejects stale log actions outside real mode.
  `confirmation.json` reveals only recent Bottle, Wet, Dirty and Mixed
  ([#799 choice A](https://github.com/changelog-app/changelog/issues/799#issuecomment-8147086733)) tap counts and expiry.
  It shares the snapshot's protection and backup exclusion. Neither file includes milk type.
  Delete confirmations on expiry, foreground, erase or any other publication.
  Never show or speak them under redaction, on the Lock Screen or in StandBy.
- Timeline deletion hides an entry from app reads. Original values remain
  recoverable from the local journal and device backups. No delete asks or discloses
  retention: not the swipe or VoiceOver Delete
  ([owner choice A on #770](https://github.com/changelog-app/changelog/issues/770)), not Delete in the
  edit drawer ([owner on #882](https://github.com/changelog-app/changelog/issues/882)).
  The [privacy policy](PRIVACY.md#how-to-delete-things) does. Removing deleted values for good: [#657](https://github.com/changelog-app/changelog/issues/657),
  before the App Store ([recorded choice B](https://github.com/changelog-app/changelog/issues/231#issuecomment-7732024307)).
- The [sync opt-in upgrade](https://github.com/changelog-app/changelog/issues/278#issuecomment-7751071769)
  and [growth unit migration](https://github.com/changelog-app/changelog/issues/377#issuecomment-7805919887)
  keep the pre-upgrade journal beside it for 7 days with the same file protection.
  Device backups can include it. The next open after expiry removes the local copy.
- 2026-12-11: owner authorized publication before hardening after a scan of
  all refs, commits, issues and PRs (15 commits, no personal-term hits, only
  noreply author emails). Scan did not cover artifacts, logs, attachments or
  any other gate below.
- Owner accepts own GitHub profile display name in Copilot co-author
  trailers. Keep it out of the denylist; baby-related terms remain
  prohibited.
- Owner accepts gh-aw prompt and session artifacts as another copy of
  public inputs and outputs, not private storage. Planner artifacts: one-day
  retention; Actions logs public for normal retention. The controller does
  not delete runs, logs or artifacts on a privacy hit. Copies there can
  outlive a revert, and deletion cannot retract downloaded copies.
- 2026-12-11: owner disabled Copilot workflow-run approval. Copilot-triggered
  workflows can run without an owner reviewing the diff first. PR job
  permissions limit exposure but do not replace approval.
- 2026-12-13: owner removed the isolation canary workflow. The generated
  AWF invocation excludes `COPILOT_GITHUB_TOKEN` from the agent container.
  No live canary verifies that credential boundary.
- 2026-12-13: owner removed PR-time trusted checks (`changelog-checks`,
  #89/#151/#161 gates), post-merge smoke and Swift CodeQL shadow
  ([ADR 0010](decisions/0010-control-plane.md)). Owner accepts residual
  risk: no trusted PR-time privacy, scope, invariants or review gate. A PR
  can go beyond its plan or weaken in-repo guards for future PRs. No
  dedicated post-merge smoke or auto-revert for non-privacy regressions.
  No Swift CodeQL shadow run to surface findings outside normal CI.
- 2026-12-15: Swift CodeQL returns on main push inside CI job `build`
  (App and Core, read-only token). No Security tab upload: code scanning
  rejects advanced CodeQL while default setup is on. Any finding fails the
  job as annotation. PRs get no Swift scan (macOS capacity); findings show
  after merge. Controller posts one bot-log line per finding: link to the public run,
  no rule, file or message (owner 2026-12-29; until then a planned App idea per rule + file).
- 2026-12-15: two-caregiver sync on Supabase Free
  ([ADR 0017](decisions/0017-two-caregiver-sync-supabase.md); real entries since
  2026-12-24, [#525](https://github.com/changelog-app/changelog/issues/525)). Owner accepts: automatic server
  deploys after merge without review; quiet-week pause. Until 2026-12-31 also: no app end-to-end encryption. Deltas below
  ([design §17](sync-design.md#17-threat-model-deltas)).
- 2026-12-29: Agent QA removed ([ADR 0018](decisions/0018-agent-qa.md)). `COPILOT_GITHUB_TOKEN` on a macOS runner: only
  the Mac builder below. No model-written issue is planned by itself anymore.
- 2026-12-26: Mac builder pilot ([ADR 0026](decisions/0026-mac-builder-pilot.md)).
  Job `build` in `mac-builder.yml` (`main`, owner account only, read-only token) holds
  `COPILOT_GITHUB_TOKEN` on a macOS runner next to an agent with a shell. The CLI
  strips the key from the agent's commands, `ps` and `sudo` are denied, artifacts are searched
  for the key before upload. No write token, no other secret on the Mac. Residual: a same-user
  process could still reach the key (worst case Copilot spend) or the runner's own upload token
  every job has (that run's artifacts; caches of `main`, restored only by nightly CodeQL `build`
  in `ci.yml`, never by TestFlight). Artifacts are public before the privacy scan: Mac holds
  public and synthetic data only.
- 2026-12-28 (owner, from chat): the builder opens its own pull requests with the factory App's existing key. Job `open` in
  `mac-builder.yml`: `main`, owner account only, Linux, env `factory-write`, main's code only. Token: pull requests write, nothing
  else; invariants pin that. It can't push code or merge; it could bring `main` into a PR's branch. Worst case: a bug opens, closes,
  rewords, labels, comments on or approves pull requests as the factory App (none needs an approval). A stolen key can do more
  (hardening requirements below); same protected place as before.
  Title and text come from the agent, both scanned. The line that links the idea comes from main's code. The agent's text sits in one
  code block: GitHub makes no link, mention, escape or entity of it, so the scanned text is the shown text. It may hold no issue, pull
  request or github.com address, no `@`, no HTML comment (factory markers): the factory's own code reads the text as written. Only
  letters, digits and common signs: an invisible character could split a word for the scan. Title: no `\`, `&`, backtick or emoji code for the
  same reason, no `[`: `[skip ci]` in the commit message would stop the checks. The scan knows listed terms only, spelled in another way
  they pass, as in every change. Whether the text is true: review judges it against the diff.
  Fix runs bring new text to the Mac: review verdict (model-written; bot account, exact version, receipt), error lines of the PR's
  checks or, without one, lines from the failed job's log (both written by PR code), the owner's comments. All public. The prompt calls them findings to check, not orders. The agent has no write
  token either way; the change passes the same scans, refused paths, review and checks. Branch, number and commit come from the
  Linux job `start`, never from the Mac. In a merge with `main` the agent's part is what differs from git's own merge: only that is
  scanned and checked for refused paths, so a Mac can't pass a workflow or factory change off as main's.
  Same chat: fix rounds may start by themselves, at most two per PR, never under `factory:halt` or `factory:parked`. Controller job
  `repair` then uses `GH_AW_AGENT_TOKEN` for one more thing: it starts `mac-builder.yml` on `main` with the idea's number as
  only input, so the run counts as the owner's. Same token, same job, no new permission. Off unless variable `MAC_BUILDER_FIXES` is `on`.
  Worst case: two unneeded runs per PR, each up to 5 h and 3,000 credits. Deleting the bot's notes on a PR resets its count.
  Same day, from chat: a build he started that never got a Mac may start again, at most five times, within 24 h. Job
  `builder-restart` (checkout-free, `factory-assign`) uses the same token for the same call. Worst case: a build he no longer wants
  starts hours later and uses one Mac for up to 5 h and 3,000 credits; cancelling the run ends it for good. When it gives up it
  comments on the idea: `issues: write` on GitHub's own token, this job only; his token still makes only the start call. Text is fixed,
  plus idea number, count, time and run ID. Worst case: a bug comments again and again or changes issues. Deleting the comment brings it back.
  Same day, from chat: planned ideas he filed may start by themselves. `builder-restart` makes the same start call with the same token, after `assign`
  checked the evidence. No new secret or permission; off unless variable `MAC_BUILDER_STARTS` is `on`. Limits: ideas filed by his
  account only, plan and idea unedited, one per controller pass, one build by itself per idea, none under any open `factory:halt`. No limit on
  how many ideas a day. Worst case: someone who can file issues as him, or an idea he no longer wants, gets a build: up to 5 h of a Mac and 3,000 credits
  each, before anyone looks. Its PR still passes the same scans, review and checks. A deleted run counts as never built: the idea could start once more.
  To stop one: cancel its run, or close the idea before it starts. To stop all: `factory:halt`, or another value in the variable.
  2026-12-29, from chat: repairs of a red `main` start the same way, though the factory App filed them. No new secret or permission, App not a trusted
  author. `assignment.failing` proves each one before a Mac is used: App's account ID, its exact text, never edited, plan, job still red on `main` with
  an error in an app or test file. New in the brief: those error lines, from a run of `main`'s own code, marked as data. Worst case: App key stolen,
  or a merged test that prints misleading text while `main` is red → one unwanted build per idea, same limits, scans, review and checks as any.
  2026-12-28, from chat: a build may start on another build's open PR before any review. New on the Mac: that PR's unreviewed code and title, public, from the
  builder itself, scanned at its push, `ci-core` green. No secret or permission added. Base, branch and what it stands on come from Linux jobs
  or main's code, never from the Mac. The build's own PR opens only after that merge. Its branch waits in between; text for the PR sits in the commit
  message, scanned before the push, checked and scanned again before it opens. Someone with write access could push another commit there: without the
  line `Stands on` no PR opens by itself, with it only their change since the parent commit is scanned again; review and checks see all of it.
  Worst case: PR underneath thrown out, one build wasted. `builder-restart` comments once more per dropped build: fixed text plus numbers.
  2026-12-29: a fix run that gives up says why on the PR. Job `say` in `mac-builder.yml`: `main`, owner account only, Linux, env `factory` for
  the private word list, main's code only, `pull-requests: write` on GitHub's own token, no App key; invariants pin that. 2026-12-31: a first build that
  ends without a PR says so on its idea, so `issues: write` too. The agent's words: scanned
  like the PR text, at most 1,500 characters, in one code block, without `@`, `#`, `<`, `>`, backticks or invisible characters, so no mention, link or factory
  marker. A hit → only `privacy check failed`. The next review reads them as a claim to check. Worst case: a wrong claim costs one review inside the
  usual limits, or a bug comments on or changes PRs or ideas as the bot.
- The deterministic QA tour uses DEBUG simulator hooks and a separate
  synthetic journal. It does not publish widget snapshots. The QA job checks
  that the Release executable contains no QA launch keys or probe.

## Sync backend

- `supabase-deploy.yml` deploys migrations and Edge Functions on `main`
  pushes touching `supabase/**`, or on an input-free dispatch whose job runs
  only on `main` (self-test re-run). The `supabase` environment holds deploy
  credentials. The deploy job masks the project secret key before use.
  CLI output reaches the log only on a failed step, through `scripts/supabase_redact.py`: a failed
  migration shows its error code and statement number, nothing else; other steps their last 20 lines
  (token, DB password raw and URL-encoded, project ref, key and JWT shapes, URL credentials → `***`).
- `supabase-sync-check.yml` (coordinator 2026-12-21, owner sync trial):
  dispatch on `main` only, `supabase` environment, access token only. Fixed
  read-only SQL returns counts in the window: practice-log events written,
  practice push jobs by state, gateway requests (widget-summary, push,
  realtime) by ok/4xx/5xx; gateway totals span every client. Rows outside the
  allowlisted labels and whole counts print `unavailable`; never rows, IDs,
  payloads or HTTP bodies. Output goes through `supabase_redact.py` to the log
  and job summary. `workflow-invariants.rb` pins the workflow shape, single step command and env.
- Gateway JWT verification is off for `apns-selftest`. The function checks
  the project secret key before signing or sending requests
  ([owner choice A](https://github.com/changelog-app/changelog/issues/276#issuecomment-7751074506)).
  Only the server uses the APNs token cache. RLS has no client policies;
  neither client role has table privileges. Check output excludes keys,
  tokens and channel IDs.
- `push` verifies an expiring signature bound to one job or sweep, not a
  client JWT. The pg_net request queue never holds the Vault secret. Replay
  within the window can only repeat the same idempotent action. Clients cannot
  claim jobs or reserve delivery slots. Before sending, check the device,
  active membership and token again. A rejection for an old token must not
  erase its replacement.

- `delete-account` requires a gateway-verified JWT. Supabase Auth identifies
  the caller; the request body cannot choose the account. Before deleting any
  rows, the function exchanges a fresh Apple code, matches Apple's subject to
  the caller's linked identity and revokes the refresh token. Neither the app
  nor the function logs codes or tokens. Deletion does not erase another
  caregiver's phone or earlier device backups.
- A missing Auth user does not authorize local erasure. The app checks the
  fresh Apple identity against the original session. The app never resumes
  interrupted local erasure automatically. Losing the session does not
  count as proof of server deletion.

### Journal sync

- Real entries upload since 2026-12-24 ([#525](https://github.com/changelog-app/changelog/issues/525)), only from a device where
  someone created a log, or joined one and chose Add or Archive. Off on every other device.
  Only finished entries upload; a running timer stays on its phone. A phone from practice
  sharing opens as not sharing: no practice enrollment carries over, no practice sample uploads.
  Debug launches with `-syncPractice fake` connect a separate practice journal to an in-memory
  transport ([owner choice A](https://github.com/changelog-app/changelog/issues/280#issuecomment-7751068927)),
  never the network or the widget snapshot.
  The signed-in account and log scope uploads, callbacks and catch-up.
  Diagnostics contains counts, times and error codes, never entries or tokens.
  Siri uses the local journal only after the private mode store grants
  real access; it refuses an active demo, a transition, or an unreadable mode record.
- [Real-journal QA](sync-rollout.md#real-journal-checks-524) uses isolated synthetic data.
  Upload requires a completed receipt for
  this account, log and enrollment. Keep pre-sharing removals in local history
  and backups only. Sign-out clears checkpoints and the receipt, before the account goes; exclusions stay.
  Someone else can use the phone in between: anything new needs a new Add or Archive answer
  before upload ([sync design §5](sync-design.md#5-deletion-semantics)).
- Birth date and sex ([#884](https://github.com/changelog-app/changelog/issues/884)): linked to the account through the log, used only for growth
  percentiles and the shade for today's weight ([ADR 0027](decisions/0027-weight-band.md)), both computed on the phone. The
  shade never becomes a number and never reaches list, Today, widgets, Siri, export, backup, server or logs. No tracking. If set, they leave a phone without a question
  after Create or a tap on Add, or after a change in a log already shared; Settings and the drawer say who sees them.
  Never after Archive, a return nobody had to answer, or into a log that has either or that the phone couldn't read whole.
  Accepted by the owner ([#982](https://github.com/changelog-app/changelog/issues/982), choice A): no way to leave them out, and values kept from an
  earlier shared log, maybe typed by another caregiver, go along into the next. Every active member reads and changes them;
  strangers, former members and ended logs can't. The server holds them only inside encrypted uploads, old
  values included, until sharing ends. Never in entries, widgets, Siri,
  pushes, diagnostics or logs. In a backup file: yes, the export screen says so. Sign-out, Leave and End keep them
  on the phone; Erase removes them there.
- Add and Create can upload entries, notes included, that other people logged in an earlier shared log.
  Members of the new log can then read them. The screen says that this can happen first.
- `events.by` = claimed author, `created_by` = verified uploader. A member can upload an
  entry under an ID nobody in the log has now, never under another current member's. The app shows
  no name for an unknown ID. `log_roster` gives members' join IDs to active members; their
  entries carry them already.
- A locked phone can read its enrollment and device binding after
  the first unlock. Both are excluded from backup. The binding stores IDs,
  not the APNs token. `shared.json` in the App Group binds the last server times to the
  account, log and join. A different enrollment cannot reuse it. Exit, sign-out and erase delete it.
  The extension stages its APNs token in a protected App Group file excluded from backups.
  Sign-out removes the device before clearing the session. Membership removal cascades to devices.
  During explicit local recovery from an unconfirmed account deletion, the old session may be gone.
  If revocation fails, erase the usable local key and retain only the device and account IDs
  for retry. A previously copied key may still work until the server revokes it.
  Block a new widget registration while revocation is outstanding.
- The server accepts `DELETE` on `widget-summary` with the device UUID and
  its widget key. It hashes the key and uses a service-role-only RPC to remove
  that exact device and its dependent timer tokens. A wrong key and a missing
  device return the same response. Registration can save a device and its key
  in one transaction; the separate timer update cannot recreate a revoked row.
  The legacy app flow still uses signed-in revocation. Offline demo exit and
  retry storage are not wired yet.
- Data holder: Supabase and its cloud host. Wrong RLS policy or takeover of owner's Supabase account exposes boxes and
  the readable fields listed under encrypted shared logs, no entries. Rows from before the switch stay readable until
  [#966](https://github.com/changelog-app/changelog/issues/966) deletes them. Takeover of owner's GitHub account: same, and a changed app could give keys away. RLS tests in
  CI; publishable key public by design.
- Unreviewed deploys: merged PR can deploy function or migration that reads or
  exports all server data with secret key; boxes stay closed. Compensating: migrations only add: `ci-core` fails on words that can lose
  data, and runs each new migration over made-up rows in every table and fails on any change to existing data,
  unless [`intended_changes.txt`](../supabase/tests/intended_changes.txt) lists it; RLS tests, one list of what
  clients can reach in the app's schemas (policies, grants, functions, live updates) that the database must
  match, post-merge privacy scan, deploy only from `main` via env
  `supabase`, access token scoped to project where Supabase allows. Not covered: an update under a condition
  no made-up row meets, and what a new function or trigger does later. Accepted residual.
- Shared server: each account has limits on number and size, never on content
  ([list](sync-design.md#12-free-plan-behavior-and-limits)). Phone over a limit keeps logging, entries wait,
  sync warning shows. Stored entries stay. Live updates announce inserts and updates only. Removing a member
  expires the log's unused invites. Residual: no limit on how often an account asks.
- Encrypted shared logs ([ADR 0028](decisions/0028-encrypted-shared-logs.md)): the only way to share since
  `20270103000000_encrypted_switch.sql`. Readable rows from before stay 30 days, closed to every app and to writes;
  whoever has server access can still read those. Clients reach encrypted logs only through
  the functions and read rules in `access.test.sql`. What the server holds:
  - Unreadable: entries, names, birth date, sex, widget content. A table takes only version 1 and a fixed size. That
    keeps a readable line out, it doesn't prove encryption.
  - Readable: account, who is in which log since when and as what, uploader, time and size step of each
    upload, who stored a log's first widget box, invites, devices, push tokens. Times tell when a family is awake.
  - One random caregiver ID per account outlives its logs, until the account is deleted
    ([#937 choice A](https://github.com/changelog-app/changelog/issues/937#issuecomment-8255798120)). It tells that
    this account shared once. No client can read or choose it. Deletions aren't announced to anyone.
  - Removed, left or deleted: no reading, writing, widget or push, also for a request already waiting and
    a live connection already open. Realtime asks the read rule for each row. Tests: two sessions at once, in both orders.
  - Clients can't read who uploaded, nor any widget box but their own phone's through its key. Accepted: whoever
    knows a log's ID can tell from `start_log` that it still exists.
  - App's requests: one account each, checked before and after. Join and Take the key compare log ID and
    `key_check` before the key is kept. A log answered under a foreign ID or key check is never success.
    `LogRequestPrivacyTests`: whole requests hold only the readable fields above, no key or value made from it but check
    value and upload IDs. One save = one size.
  - Accepted by the owner (#942, choice A): a corrected or removed birth date or sex stays in its box until sharing ends.
    App shows only the current one; anyone in the log, also who joins later, could dig it out.
- APNs key theft: attacker pushes to app users (no data access). Sign in with
  Apple key theft: attacker revokes users' Apple tokens. Both: revoke at Apple,
  replace.
- Background and widget push bodies contain only an APS refresh flag. Apple
  sees the destination token and timing, not journal entries or caregiver IDs.
- Every active device in a log gets pushes, the author's other devices included
  (#662). Leave, Remove and End drop active membership. Sweep and send both recheck.
  Sign-out waits for device removal. Offline erase and local recovery from an
  unconfirmed account deletion can leave the device row behind. That device may
  still get contentless wakes; local credentials and journal data cannot be restored.
- `x-device-id` = random install ID. It only skips a push to the caller's own device; naming
  another member's device does nothing. The private `marks` table holds a SHA-256 of account and
  device until the next sweep, normally seconds, then clears it. The row goes with its job after
  1 day. No client role can read the table.
- No timer is pushed to other devices since 2026-12-24: Apple gets no session,
  caregiver or channel identifiers from new entries. Someone looking at the Lock
  Screen or Dynamic Island of the device that runs the timer may see elapsed time
  and the kind from the local timer cache, and since 2026-12-27 the current nursing side
  ([#775 choice A](https://github.com/changelog-app/changelog/issues/775)). The side stays in the activity on that
  phone; iOS may mirror the activity to StandBy or a paired Apple Watch or Mac. Later builds upload no Live Activity tokens;
  builds through 2489 still do, and nothing is sent to them.
- Anyone holding the locked phone after first unlock can stop a displayed private
  timer or switch nursing sides, in a shared log too. The app checks the open session
  ID before saving. A timer this phone's journal didn't start requires opening the
  app. The locked surface shows the side, never receipt details. Turning off Live
  Activity dismisses this phone's timers. It sends nothing to the server.
- `widget-summary` accepts a device secret instead of a user JWT. Since the switch a copied key gets ID and time of the
  newest upload and one box with what a widget shows. Only the widget value in the phone's Keychain opens it. Before, a copied
  key could read the last feed, last diaper, nursing start and last change
  times for one active membership, and since 2026-12-25 what a widget shows
  ([owner decision, #731](https://github.com/changelog-app/changelog/issues/731)): feed and diaper
  marks of the last 12 hours, since 2026-12-26 with each bottle's amount and each diaper's kind
  ([choice A, #743](https://github.com/changelog-app/changelog/issues/743#issuecomment-8090149134)),
  one day's totals, kind, side and amount of the last feed, kind of the last diaper, the automatic next-feed time. It cannot read or write journal entries. Never in
  the answer: notes, names, milk type, growth, birth date, sex, pumps, entry IDs, authors. Database and function
  each rebuild it from the field list, whatever a phone sends. Stale content reveals no amount or
  diaper kind from more than 12 hours ago, except the last feed and diaper
  and one day's totals for builds through 2836.
  Leave, Remove, End, sign-out, erase and account deletion end access as before. `Cache-Control: no-store`; no logs of content.
- A member's phone sends that content. A modified client could publish wrong totals
  to the other phones' widgets, as it could already log wrong entries. Opening the app shows the
  entries themselves.
  Keep the random 32-byte key in shared Keychain storage; register only its
  SHA-256 digest. Check membership on each read. Deleting the device revokes
  its key and push tokens. Never cache the response or log the credential.
- Invites: the camera reads a code in person. The QR holds log ID, key and invite; no link, journal
  data or account identifier. Keep the code in memory and out of diagnostics.
  Anyone who sees an unused, unexpired QR can sign in with Apple, join
  immediately and read the log without owner approval. Explain this before
  the owner taps Show code. Redemption checks the
  practice flag. Codes expire after ten minutes and work once. Owner Remove
  stops future access on every device for that member. It cannot undo a read.
  Migration activates existing requests. A `pending` status grants no access.
  Archive keeps pre-join history outside the shared journal.
- Return by Apple sign-in ([owner choice A](https://github.com/changelog-app/changelog/issues/883)): an active
  member's phone gets the log without a code. RLS already let that session read it; the
  RPC only registers the phone. `account_logs`, `return_to_log` and
  `members_on_several_devices` take the account only from `auth.uid()`, require a linked Apple
  identity and active membership, keep practice and real logs apart. Removed, left, ended, foreign and
  invented logs get one refusal, so nobody learns who was in a log. Return locks log and
  membership: a removal at the same moment leaves no access. pgTAP and race tests cover this.
  Accepted risk: whoever gets into a member's Apple Account and has the log's key (iCloud Keychain or a code)
  can read all entries and notes and add new ones from a new phone. Owner Remove ends every device of that member.
  The other caregivers see “on more than one device”: a best guess from push tokens, not an alarm.
  Offers and names stay in memory. The pending return on disk holds IDs, the choice, the
  count and dates of missing entries and their IDs, no names or entries. Sign-out and account change
  delete it.
- Paused project: availability loss only; phones keep data.
- Leaving or removal revokes access to the log and deletes that caregiver's
  recovery nonces, device registrations and activity tokens for the log. It cannot revoke
  entries already on a phone. Deleting the shared log also leaves those copies.
  Owner Off loads what is new, then deletes the log on the server, for everyone. A failed request alone never
  proves access ended. Recheck membership under the same account before clearing it.
- Real entries, notes included, may leave a closed or locked phone that shares a log
  ([#694 choice A](https://github.com/changelog-app/changelog/issues/694#issuecomment-8049744699)):
  after a widget or Siri save, when the app leaves the screen, and on a silent push. Less time to
  fix a mistake first. Each such pass needs the completed Add or Archive answer, the same
  account and an active server membership. It checks for an unfinished erase before it connects
  and before every request. A phone that doesn't share makes no request. No entry data in logs.
- Sync problem details can use last sync and unsent count from the matching enrollment.
  Cached enrollment is not proof of membership. Keep roster names in memory only.
  After relaunch, show no name until the roster loads. Diagnostics exports gain no names, counts or times.
- Erase this iPhone leaves earlier backups and exports intact. Unlike sign-out,
  [device erase](sync-design.md#erase-this-iphone) proceeds without confirmed
  device removal. Block late registration, refresh and widget writes. Verify no
  local session, key, binding, staged token or removal ID remains. A push or
  widget reload cannot restore the journal. A copied widget key may still work
  until server revocation.
- Shared log keys ([ADR 0028](decisions/0028-encrypted-shared-logs.md)). Two Keychain
  items per log, both in the app's private group (iOS's default, never named), out of the widget's reach:
  - `com.kivarsha.changelog.logkey`: this iPhone only, after first unlock, never synced.
  - `com.kivarsha.changelog.logkey.icloud`: iCloud Keychain, after first unlock. Never deleted by the app. Replaced
    only by a key that fits the log's `key_check`.

  Erase and a fresh start delete the first and check it's gone. The second stays, on this iPhone too while
  iCloud Keychain is on: whoever can read it can open that log's boxes, but gets none from the server without
  membership. No key write during an unfinished erase. Key, values made from it and QR text never go into logs,
  diagnostics, errors, files, clipboard or backups; types that hold them print only their name.
  A phone in the log without the key shows how many other caregivers it has, no names (#939 owner choice A).
  Giving up a log without key: deletion can't be undone, so it fails closed. Key found, Keychain unreadable, offline or role
  changed → nothing deleted.
  The widget's own item can also hold the widget value. It opens widget boxes, no upload or name.
- Keychain outlives a deleted app. [#885 choice A](https://github.com/changelog-app/changelog/issues/885):
  a reinstalled app starts signed out. A provably fresh start clears session and widget key before anything
  reads them; shared log back only after a new Apple sign-in. Keychain refuses → no first run yet, retry at the
  next foreground or launch. "Start due" is saved first, without file protection, so it survives a launch
  before first unlock. Entries logged meanwhile keep Today, but the old session still goes. Limit: the old device row stays on the server, since its ID went with the app. It
  gets contentless wakes at most.
- First-run progress holds page, how the log arrived, unit origin and finished marker. Never invite code, birth date,
  sex or account. Unconfirmed removal warning: phone or account, plus owner or partner. No IDs. Saved before the erase
  record goes, so a crash can't lose it. Failed erase never opens the first run. Practice and replay write nothing.
- [#652 choice A](https://github.com/changelog-app/changelog/issues/652#issuecomment-8012375052):
  erase even if device removal is unconfirmed. Warn and explain how to stop sharing.
  Erase ends local and legacy practice Live Activities. Relaunch leaves the erased journal absent.
  A signed-out background wake or interrupted erase only ends unmatched timers.
  [Current delivery](sync-design.md#92-planning-per-event)
  sends no remote starts, even for retained tokens. The migration ended legacy sessions, so queued
  starts fail validation.
  The simulator cannot prove APNs delivery.

## Credentials and admission

Controller separates credentials by job. `assign`, `repair`, `builder-restart` and
`design-relay` run on `main` and resolve `GH_AW_AGENT_TOKEN` in
`factory-assign`; none checks out code. `design-relay` re-reads each input
(bot design task, Copilot PR, owner comment, approval receipt, factory
judge pick) before it assigns the designer or posts `@copilot` (ADR 0020).
Since 2026-12-29 ([ADR 0026](decisions/0026-mac-builder-pilot.md)) `assign` gives Copilot no idea: its one write is the fixed request to review a major update. `repair`
mentions `@copilot` on designs, and on other PRs only to merge `main`. Same token, fewer writes; no idea text or plan reaches the cloud agent from there.
Judge pick only chooses among the round's variants; an injected round can
steer the pick, never skip the build critic, CI or admission. `design`
(no secret) holds `actions: write` only to dispatch the judge; `project`
(no secret) only to dispatch `factory-project.yml`. Only `enable`,
`autonomy` and `privacy-revert` mint App tokens using
`FACTORY_APP_PRIVATE_KEY` in `factory-write`. None executes PR-head code.
`open` in `mac-builder.yml` mints one for pull requests only.
Merger gets no assignment token and skips PR writes if minting fails.
`factory-project.yml` `sync` mints one too (ADR 0021): Actions, Issues and
Pull requests read, Organization projects write. Runs `main` code on
schedule, dispatch, or a dispatched Mac build's start or end (signal only:
state is read again), writes only Project items, fields and views; values
are dates, numbers, option IDs and digit text, validated before write.

Owner PAT identity can wake Copilot; permissions exceed comment creation.
Keep it out of reporting and merge jobs. Repair runs no PR code, posts only
fixed text with validated PR number and SHA, checks live eligibility and
session history. Two-request limit relies on owner's marked comments:
deleting one erases history; editing one blocks repair. Comment API has no
conditional head write; comment names checked SHA, authorizes no merge.

Owner decision 2026-12-13 (option A): Copilot Automation `Factory heartbeat
(user)` acts as owner daily (user-owned, owner's Copilot seat, requires actor
write permission). Tools only `issue_read`, `add_issue_comment`,
`update_issue_comment`; write scope repository; prompt: edit own marker
comment on #147 only (closed 2026-12-22; factory no longer posts there). It
reads #147 comments = prompt-injection surface,
limited by repository interaction limit `collaborators_only` (expires
2027-06-11; renew before). Worst case: owner-attributed comments on any repo
issue or PR, including `@copilot` mentions that start Copilot work; no labels,
assignment, code or merge. Controller treats heartbeat only as wake (owner
author, #147, marker → sweep). Suspected misuse → disable automation.

Critics ([ADR 0015](decisions/0015-adversarial-review.md)) are quality gates,
not security gates. Build critic reads untrusted diff and plan as data; no
GitHub tools, bash or network; output = one comment on the bound PR, threat
detection then route verifies format or deletes it. Fix nudge links the
verdict, never copies its text into the owner-PAT comment. Two failed reviews
→ most PRs proceed, so a broken critic cannot block the queue. PRs touching
sync, server, restore, consent, workflows or factory code never fail open:
clean verdict on the final version from the critic or, once, from a second
model family, or held (owner 2026-12-24). Rules and path
lists come from main; the PR's own copy is diff data.

[Owner's queue decision](https://github.com/changelog-app/changelog/issues/143):
`ci-core` and `ci-ios` required, no bypass; merge groups run the Linux checks
against `main`, the iOS round is the PR's own (owner 2026-12-26). Verify effective ruleset and bypass settings separately.
Controller checks live PR state and required CI before requesting admission.
Copilot PRs also need a finished session on the live head and no hold label.
A PR by the factory App from `mac-builder/*` in this repository follows the rules for the owner's own
([ADR 0026](decisions/0026-mac-builder-pilot.md)): App account, branch name and repository are all
needed. Pushing that branch needs write access, opening it as the App needs its key.
Runner stop between `gh pr merge --auto` and queue check can leave a
pending request that a writer's push keeps: after interrupted admission,
inspect pending auto-merge requests before pushing another head. Hold
labels trigger reconciliation, not an atomic stop.

Issue-form headings and checkboxes show input shape, not proof of which UI
created the issue. Assignment accepts only allowlisted authors; rechecks
input hash, last edit and labels; decisions also need source plan and exact
controller receipt (Actions bot, unedited, bound to plan + card). A privacy idea
without a question needs a comment of his on it for every privacy point, proven
by `decided.check` (owner 2026-12-31, [ADR 0014](decisions/0014-decision-inbox.md)).
Residual: what a comment means and whether a point is missing is the plan
critic's judgment; that it ran is the planner's word, as on every plan. Only the
controller writes receipts, after verified owner emoji on the card or an
owner reply on the same source issue newer than the card (owner 2026-12-22:
cards live on the idea; #79 hub closed). Free-text reply → quoted custom
receipt (≤1000 chars, no HTML comments);
the Mac builder's brief carries the owner's words.
Label or collapsed card alone cannot authorize. Reads and assignment not
atomic: hold blocks next assignment, cannot cancel a started session.

## Assets and trust boundaries

Protect private family information, credentials, integrity of `main` and
releases, Actions and AI budgets. Public issues, comments, PRs, branch
names, file contents, logs, artifacts and model output are untrusted.
Allowlisted accounts can be compromised: identity alone does not make
content safe. Approval authorizes only the described change, not
instructions embedded in it.

Attacker may submit or edit issues, comments or fork PRs; influence agent
prompt, output or dependencies; impersonate a check; cause repeated or
expensive runs. Compromised collaborator or automation credential has
larger blast radius; must be revocable.

## Active factory controls and gaps

| Threat | Active control on `main` | Gap |
| --- | --- | --- |
| Prompt injection | [Planner](../.github/workflows/factory-planner.md) gates issue triggers by actor and author, with verified controller red-main ideas and a bounded retry path. Planner disables GitHub and bash tools. It also reads plans, owner comments and pull request code of ideas that land first: only plans the Actions bot posted, idea text from the owner or the factory, branches in this repository. Of the idea itself: the owner's comments only, and error lines of `main`'s own CI runs, marked as data. Controller verifies decision receipts before assignment. | Allowlisted inputs and model output remain untrusted. A compromised account can still submit hostile input. |
| Spoofed checks and agent-edited workflows | [Controller](../.github/workflows/factory-controller.yml) runs privileged jobs on `main` without executing PR code or consuming upstream artifacts. [CI](../.github/workflows/ci.yml) runs workflow syntax and invariant checks and rejects `pull_request_target`. The weekly digest lists merged guardrail changes. | PR code can weaken its own CI checks or emit a same-name Actions check. Actions App identity does not identify the workflow. Restricting environments to `main` would not protect secrets from a malicious workflow already merged there. |
| Secrets and untrusted PRs | `ci-core` runs redacted Gitleaks over the tested commit's history (each PR branch in its own run; #338: an all-branch scan let one branch fail every run). PR CI jobs use read-only permissions and do not reference secrets. Controller separates credentials as described above. | These are properties of the checked-in workflows, not guarantees about GitHub settings or future PR changes. Gitleaks does not replace a privacy or scope gate. |
| PII leaks | On pushes to `main`, the [controller](../.github/workflows/factory-controller.yml) runs the [privacy scan](../scripts/factory/privacy_scan.py). It checks added lines, touched paths and commit messages against the denylist, for the push as a whole and for each of its commits, and checks author and committer emails for GitHub noreply addresses. It returns a hit flag without printing matches. | The privacy scan does not cover agent branches, PR diffs, issues or comments. No general PII detection. Content is public before the scan; a scan error does not trigger a revert. A revert restores the tree, not history, and cannot retract copies. |
| Runaway cost | Workflows restrict triggers, set concurrency and timeouts, and bound planner retries and repair requests. | These limits do not prove a spending cap. Confirm billing separately: alerts do not stop spending, and an Actions budget does not cap AI usage. |

### Privacy hit response

Controller opens or reuses a PR restoring the pre-push tree. It applies
`factory:halt` and `factory:privacy` to the revert PR, not the whole
factory. Any open halt pauses repairs of a red `main`, automatic Mac builder
starts, conflict fixes on the builder's PRs and most Project updates; merges
and Copilot's work on designs and major updates go on. The
[card helper](../scripts/factory/health_cards.py) posts one generic
`privacy check failed` card per push on the revert PR and labels it
`needs:decision`; unanswered for a day → one mention. Owner reviews the revert.

Term only in an earlier commit of the push (owner 2026-12-28, from chat): no
revert, because it can't change history. Job `privacy` opens one issue with
fixed words and the same three labels, so the same halt and reminder. Only
closing it lifts the halt. Issue and log name no term, file, line or commit. Owner
finds them on his own machine: `python3 -m scripts.factory.privacy_scan find
FILE` (his list, one term per line) prints commit and file of every match on
`main`; it refuses to run in Actions. Removal: rewrite history, then GitHub
Support. `privacy` therefore holds denylist and `issues: write` in one job; it
runs `main`'s code only.

Only the owner clears `factory:halt`. No private notification channel is
configured. Never include matched content in reports.

## Hardening requirements, not active controls

- Each protected change binds one issue to an immutable plan revision and
  specific owner approval. Grant binds repository, PR, base and head SHAs,
  policy revision, plan hash, narrow path globs, expiry. Validate author,
  exact IDs, creation and edit state via API, expiry under seven days,
  durable single-use grant. Revalidate at merge. Changed revisions, edits,
  ambiguity, missing records, incomplete diffs, renamed sources, deletions
  or API failures deny. Comment merely containing an approval is not
  enough. Owner approves a plan, not a PR: trusted gate binds resulting
  machine grant to final base and head after checking approved scope. Path
  containment does not prove semantic plan compliance (accepted
  limitation); mechanical invariant checks add evidence, not proof.
- Run security-critical checks from trusted base code against the complete
  head tree, with an independent check issuer whose credentials PR code
  cannot access. Static checks cannot prove control-plane behavior safe.
  Supabase RLS requires pgTAP tests on the local stack; signing changes
  require a build check.
- Evaluate the complete base-to-head change, never a paginated or truncated
  subset; check both ends of a rename. Architecture boundary changes require
  an architecture or ADR update. Policy and allowlists come from a trusted
  base revision; a PR cannot expand its own authorization.
- Merge only the exact validated head SHA: all current required checks, no
  halt, no unresolved authorization failure. Resolve concurrency and replay
  with atomic grant consumption or equivalent durable serialization; a
  workflow concurrency group alone is no durable grant store. Merge queue or
  equivalent fail-closed serialization keeps validated base fixed until
  merge. Validate actual merge candidate and policy revision, make halt
  remove queued work, reconcile ambiguous merge outcomes before retrying.
  Unavailable → keep automated merge disabled.
- Native queue does not bind owner label to head SHA: label events record
  actor and time, not labeled head; authors choose commit dates. Needs a
  trusted record of the labeled head. A passing check does not expire when
  approval, issue, label or PR body changes. Closing an issue on merge alone
  cannot serialize two PRs that both passed while it was open. Unresolved
  limitations, not guarantees.
- Keep the write App installed only on `changelog`, with no ruleset
  bypass. A stolen key can mint tokens up to the installation's full
  permissions. Keep repository-level secrets empty, restrict secret
  environments to `main` and default `GITHUB_TOKEN` to read-only. Verify
  effective settings in GitHub. Never use `secrets: inherit` or put secrets
  in prompts, PR jobs, artifacts, command arguments or logs.
- Signing and publishing: owner decision 2026-12-14. Two jobs get `ASC_KEY_ID`,
  `ASC_ISSUER_ID`, `ASC_KEY_P8`; invariants pin both shapes. CI job
  `testflight` (main push, after `ci-ios`, env `testflight` main-only, iOS
  runner, contents + actions read) uploads; the other is the next point. It
  builds its own SHA or the newest proven
  `main` commit the pinned `ci_flow.py latest` step names (owner
  2026-12-22); never a branch or PR ref. PR code never gets signing credentials. Key =
  Admin team key (cloud-managed certificates need Account Holder or Admin):
  can manage the whole team, so revoke on suspicion. `.p8` written mode 600
  under `RUNNER_TEMP`, deleted by trap and `always()` step; never in logs,
  artifacts or arguments beyond its path. Uploads serialize (no cancel);
  rollback = expire build in TestFlight. CI checks the
  distribution entitlements and bundled sync settings before uploading that IPA.
  Only the app links the pinned Supabase SDK. Its publishable key is public;
  row-level security must protect journal data. Never bundle a service-role key.
- Sentry: owner decisions 2027-01-01 and, for live reports, 2027-01-02 ([ADR 0029](decisions/0029-crash-and-usage-reports.md)). New data holder, United States, only for people who said yes.
  Gets crashes, hangs, failed steps with error codes, traces with rounded sizes, feature use, when an entry of which kind was saved and when one arrived,
  each with its time, and a random installation ID. Never what an entry says, names, IDs, keys, message texts or registers: allow list with a form per
  value, tests read the real SDK's bytes. So for people who said yes, the kind of entry leaves the iPhone unencrypted, to Sentry only. Times make the ID
  and the kind of an upload linkable for whoever reads Sentry and Supabase, both the owner's: accepted, in the policy. Sentry still sees the IP address of a request (neither it nor a city is stored). DSN is public: anyone can send junk to the project, nobody can read with it.
  Takeover of the owner's Sentry account shows reports, no entries. Binary SDK, pinned by checksum: its code runs inside the app after a yes and
  could read what the app reads, so update only by hand. `SENTRY_AUTH_TOKEN` (`org:ci`) and `SENTRY_ORG`: environment `testflight`, `main` only, one fixed step
  after the release, without Apple's key. That step runs Sentry's CLI, pinned by checksum, and keeps its output out of the public log.
- External TestFlight group: owner decision 2026-12-31
  ([from chat](https://github.com/changelog-app/changelog/pull/931#issuecomment-8251803119)), off until he sets
  `TESTFLIGHT_EXTERNAL_GROUP`. `testflight-external.yml` job `send`: Linux, `main`
  code only, contents read, issues write; Apple's key in one step, GitHub's token in
  another. Reads groups, builds and review states; submits a build and adds it to that
  group; never requests testers. The Admin key could do more: the script is the limit,
  not Apple. Logs hold build numbers, states and Apple's error codes, never key, token,
  Apple's error text or testers. GitHub prints the group's name as a step variable, so
  setup says no person's name. People outside the team then run `main` builds that only
  Apple reviewed.

## Public-release gate and incident response

Use synthetic data only. Screen owner-authored inputs before posting. Keep
personal information, real exports and derived fixtures out of public
content, prompts, logs and artifacts.

Before any visibility change, scan every reachable commit and relevant Git
metadata for secrets, PII patterns, private denylist and author emails in a
trusted environment; no output contains matches. Separately inspect
repository settings, issue and PR history, PR refs, LFS, release assets,
attachments, Actions logs and artifacts. Remediate privately, rescan. Never
flip visibility automatically. GitHub may retain disclosed data; history
rewriting cannot retract copies. Reverify protections after a visibility
change: Actions logs become public, push rulesets get disabled.

After the public flip, enable available secret scanning, push protection,
CodeQL, Dependabot alerts and private vulnerability reporting; verify actual
availability and configuration. Disable Wiki and Discussions, restrict
interactions, apply main-branch rules with no bypass. Review the diff before
manually re-running an automation-triggered workflow.

Suspected leak or compromise: halt automation, revoke credentials, preserve
minimal non-sensitive evidence. Use [security reporting](../SECURITY.md)
only when a private route is available. Never repeat sensitive content in
alerts or public issues.
