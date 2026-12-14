# Decision inbox

Status: Accepted

## Context
Individual briefs can flood owner. Factory-only changes may not affect
end-user data or app-user authentication.

## Decision
Keep the high-risk and checked-sensitive-area decision guards until
trusted-base checks are enforced. Sensitive form options cover real end-user
data or privacy, money, and app-user authentication.

Collect decisions in one pinned issue, one comment per decision. Batch
notifications for 30 minutes. Urgent or blocking decisions may notify
immediately. Support reactions and commands in the inbox; retain source-issue
commands. Link the inbox in the digest. (Superseded below: emoji only.)

## Consequences
Each answer must remain bound to its source issue and be revalidated before
assignment. Batching must not bypass a required decision.

[#51](https://github.com/kivarsha/changelog/pull/51) merged the inbox,
reaction polling and source commands. Under the [#152 decision receipt](https://github.com/changelog-app/changelog/issues/152#issuecomment-7671608753),
the controller polls reactions on its backup schedule and handles `/decide`
on comment events. Both paths record the owner’s choice on the source
issue. Neither dispatches a separate assignment workflow. Phone push unverified.

Amended by owner decision 2026-12-13 (shrink pass, coordinator relay): emoji
only. One #79 card per plan comment; card @mention replaces notice batching.
Controller records one final receipt on source. Source and inbox commands,
acks, hold/question emoji, reminders, source links and inbox discovery
removed. Command-era answers without receipt get fresh card.
