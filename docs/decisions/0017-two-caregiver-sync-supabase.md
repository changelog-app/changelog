# Two-caregiver sync on Supabase

Status: Accepted

Supersedes [ADR 0002](0002-storage.md) phase 2 (Firestore, Firebase Auth, Sign
in with Apple on the Spark plan). The ADR 0002 quick-log journal rules stay.

## Context
Two caregivers need the same log on both iPhones, fresh within seconds,
including the Lock Screen timer, Dynamic Island and widgets. The owner wants it
free with no card on file, low maintenance, Android possible and secrets held
only by the owner. Firebase sends no server pushes on the free Spark plan: Cloud
Functions need the Blaze plan and a card. CloudKit can't send Live Activity or
widget pushes, so it would still need a server. A survey of free backends found
Supabase Free the only single service with a database, realtime, native Sign in
with Apple and a function runtime that can call APNs over HTTP/2.

## Decision
Owner decisions, 2026-12-15 (Project chat):

- Backend: Supabase Free (Postgres with row-level security, Realtime, Auth, Edge
  Functions). No card, no paid plan.
- No app-level end-to-end encryption. Superseded 2026-12-31 by [ADR 0028](0028-encrypted-shared-logs.md), in force.
- Accept the free plan's pause after a quiet week; no keep-awake job.
- Original decision, superseded by [finished entries only](#amendment-finished-entries-only-2026-12-23):
  a partner's nursing session started a Live Activity on the other phone.
  [Recorded choice B on #288](https://github.com/changelog-app/changelog/issues/288#issuecomment-7751060774)
  limits the timer label to kind from the local cache. No caregiver name.
  [Recorded choice A on #775](https://github.com/changelog-app/changelog/issues/775)
  adds the current nursing side, on the phone that runs the timer only. Nothing new reaches the server or a push.
- Server deploys run automatically after merge to `main`, with no reviewer gate.
  The post-merge privacy scan stays.
- At join, show the joining partner the count and date range of entries
  on this iPhone. Add merges by ID. Archive keeps the entries on this iPhone
  for export, outside the timeline and upload source
  ([owner choice B](https://github.com/changelog-app/changelog/issues/284#issuecomment-7754066128)).
- Build the backend-independent groundwork now; run a two-phone trial with
  made-up entries before any real entry leaves a phone.
- Nursing is the only timer since [#807](https://github.com/changelog-app/changelog/issues/807); a pump can be logged while it runs.

Every phone keeps the full append-only journal; the server is a replica and
relay. "Saved" still means saved on this iPhone. Sync is off by default, and real
entries upload only after the owner reports the trial passed. Design:
[`docs/sync-design.md`](../sync-design.md).

## Amendment: real entries, 2026-12-23

[#525](https://github.com/changelog-app/changelog/issues/525) scope: turn sharing on for real entries, with no further practice
round. Replaces the trial gate above. Sync stays off on each device until
someone creates or joins a log there. Demo mode has no sharing. Practice sharing
leaves the app: never promote its enrollment or upload its samples. The app no longer
lists leftover practice logs; Delete account removes them.

One choice per stretch of sharing: all finished local entries, or none. All includes
entries from an earlier shared log, whoever logged them. Real logs therefore accept an author
who isn't in the log, never another current member. Coming back to a log asks again only
about something new ([sync design §5](../sync-design.md#5-deletion-semantics)).

## Amendment: uploads while the app is closed, 2026-12-24

[#694 recorded choice A](https://github.com/changelog-app/changelog/issues/694#issuecomment-8049744699):
a phone in a shared log sends everything waiting, notes included, while the app
is closed or the phone is locked. The other phone is current soonest. A mistaken
entry or note may go out before it is removed; the other phone and the server
then keep a hidden copy. Entries removed before sharing, running timers and
archives still never upload.

How: iOS background time around the upload after a Quick log widget or Siri save,
and when the app leaves the screen with entries waiting.
A silent push uploads as well as catches up. No new background mode, scheduler or
background `URLSession`. If iOS refuses time, still try. If the upload goes
unconfirmed, keep the entry waiting. Retry on the next save, push or app open
([sync design §8](../sync-design.md#8-realtime-and-transport)).

## Amendment: offline erase, 2026-12-23

[#652 recorded choice A](https://github.com/changelog-app/changelog/issues/652#issuecomment-8012375052):
erase this iPhone even when the server cannot confirm device removal.
Warn about unconfirmed removal and explain how to remove this iPhone from the shared log.
Do not warn about a partner's timer appearing here:
[the #662 scope change](https://github.com/changelog-app/changelog/issues/662#issuecomment-8019061330)
ended remote starts.

## Amendment: finished entries only, 2026-12-23

[#662 scope](https://github.com/changelog-app/changelog/issues/662#issuecomment-8019061330): a running timer stays on the device
that started it. Replaces the partner Live Activity above: no push-to-start or
broadcast channel. Every active device in the log gets widget and background
pushes, whichever account it uses, except the device that wrote the entry.

## Amendment: removed entries, 2026-12-23

[#524 choice A](https://github.com/changelog-app/changelog/issues/524#issuecomment-7973166569):
entries removed before sharing stay on this iPhone and in its backups.
Exclude their originals and corrections from upload, including later undo.
The shared replica may therefore omit parts of local history.

## Amendment: instant join, 2026-12-20

[#79 choice B](https://github.com/changelog-app/changelog/issues/79#issuecomment-7884318729):
require Sign in with Apple. Redeeming a valid invite grants immediate access
without owner approval. Activate existing pending memberships. Each extra
device uses a fresh invite (superseded below for members' own phones) and keeps the account's caregiver identity and role.
Each joining device chooses Add or Archive before upload.

Anyone who sees a valid QR can join and read the log. Keep invites single-use
with a ten-minute expiry
([#483 recorded choice A](https://github.com/changelog-app/changelog/issues/483#issuecomment-7885128676)).
Owner Remove revokes future access across the member's devices, not copies already read.

## Amendment: end sharing, 2026-12-21

[#79 S4 B](https://github.com/changelog-app/changelog/issues/79#issuecomment-7905398900):
only the owner can end sharing. Stop sync for everyone, including the owner.
Keep each device's local entries. End is final: invalidate unused invites and
start a new log from a local copy to share again.

[#518 recorded choice A](https://github.com/changelog-app/changelog/issues/518#issuecomment-7906721756):
keep the server log and events until the owner deletes the log or their account.
Replaced by [ADR 0028](0028-encrypted-shared-logs.md#end-sharing): End loads what is new, then deletes the server copy at once.
No separate Delete shared log anymore.

## Amendment: return by Apple sign-in, 2026-12-29

[Owner direction](https://github.com/changelog-app/changelog/issues/883#issuecomment-8203263547) of 2026-12-29 and his recorded answer A on the plan of [#883](https://github.com/changelog-app/changelog/issues/883):
an account that is an active member right now gets its log on a new phone with one tap,
without a code. Same caregiver identity, name and role. Anyone inside that Apple Account
can read and extend the log; the owner accepts this. Since [ADR 0028](0028-encrypted-shared-logs.md) they need the log's key too.

Three additive functions answer only for `auth.uid()` with a linked Apple identity. Used
codes prove former membership; no new list of former members. Somebody else's log still needs a code.
A returning phone is asked only about entries the log lacks, none missing → no question.
Rejected: a network monitor for retries. A 10-second retry of an accepted return also covers a server outage.

## Amendment: birth date and sex, 2026-12-30

[#884](https://github.com/changelog-app/changelog/issues/884): a shared log can have one birth date and one sex, in a row of their own
(`birth_details`), changed through `put_birth_details`. Not entries: older builds keep syncing and backing up.
Rules: [sync design §3.7](../sync-design.md#birth-date-and-sex).
Since [ADR 0028](0028-encrypted-shared-logs.md#birth-date-and-sex): no row, only inside encrypted uploads.

- Create and a tap on Add send them with the entries, no separate consent
  ([owner](https://github.com/changelog-app/changelog/issues/982#issuecomment-8297677383) on [#982](https://github.com/changelog-app/changelog/issues/982), 2027-01-01; choice A, from chat: also after an earlier no and
  from an earlier shared log). Archive and a return without an answer send nothing.
- A log's own values are never replaced by those of a joining phone.
- Removal wins over changes from phones that hadn't seen it.
- Server decides about each change once and keeps the IDs. Phone repeats a change until answered. Rejected: guessing
  on the phone whether a lost reply meant stored or not. Three reviews found three gaps in that.
- The migration goes live before the app that needs it. Without the table entries still sync.

## Amendment: limits per account, 2026-12-31

One server for every log, so each account gets limits on number and size, far above a family's use, never on
content ([sync design §12](../sync-design.md#12-free-plan-behavior-and-limits)). Request through the
coordinator. [ADR 0028](0028-encrypted-shared-logs.md) counts the same way.

- Over a limit: phone keeps logging, entries wait, usual sync warning. No new screen.
- Phones and unused codes make room for a new one. A refusal there would only confuse.
- Counted per account, not per log: one account's use never costs another its share.
- Rejected: limit as a table constraint. Checked on every update of a stored row, so an old row could stop pushes.

## Consequences
- Supabase and its cloud host can read entries. A wrong access rule or a takeover
  of the owner's Supabase or GitHub account exposes the log. RLS tests run in CI.
  Ended by [ADR 0028](0028-encrypted-shared-logs.md#what-the-server-holds) for logs started since 2027-01-01.
- A merged pull request deploys functions and migrations without review and can
  read all data with the secret key. Migrations must be additive; owner accepts
  the residual risk.
- A quiet week pauses sync and pushes until the owner resumes the project; phones
  keep logging. The free plan has no server backups; each phone holds the whole
  log.
- New owner-held secrets: APNs key, Sign in with Apple key, push hook secret,
  Supabase access token and database password
  ([owner setup](../OWNER-SETUP.md#two-caregiver-sync)).
- Supabase's function runtime is built on Deno, which is winding down; Supabase
  has promised a migration path. The push code uses only web-standard APIs.
- The free plan fits a few dozen families; more needs Supabase Pro ($25/month,
  card) or a move. The data is plain Postgres and the client is open source, so
  moving is possible.
- An Android client would use Sign in with Apple through the web flow, which
  needs a key rotated every six months.
