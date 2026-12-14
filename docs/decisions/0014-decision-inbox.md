# Decision inbox

Status: Accepted

## Context
Individual briefs can flood owner. Factory-only changes may not affect
end-user data or app-user authentication.

## Decision
Keep high-risk and checked-sensitive-area decision guards until
trusted-base checks are enforced. Sensitive form options: real end-user
data or privacy, money, app-user authentication.

Collect decisions in one pinned issue, one comment per decision. Original
mechanics superseded below: 30-minute notification batching, immediate
notice for urgent or blocking decisions, reactions plus inbox and
source-issue commands, inbox link in digest.

## Consequences
Each answer stays bound to its source issue and is revalidated before
assignment. Batching must not bypass a required decision.
[#51](https://github.com/kivarsha/changelog/pull/51) merged inbox, reaction
polling and source commands. [#152 decision receipt](https://github.com/changelog-app/changelog/issues/152#issuecomment-7671608753)
moved polling and `/decide` handling into the controller, recording choices
on the source issue without a separate assignment workflow. Phone push
unverified.

Amended by owner decision 2026-12-13 (shrink pass, coordinator relay):
emoji only. One #79 card per plan comment; card @mention replaces notice
batching. Controller records one final receipt on source. Source and inbox
commands, acks, hold/question emoji, reminders, source links and inbox
discovery removed. Command-era answers without receipt get a fresh card.
Reactions emit no event: controller polls waiting cards every 5 min for
48 h, then heartbeat only (#205 stall, 2026-12-14).
