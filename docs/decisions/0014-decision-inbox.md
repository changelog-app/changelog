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
[#51](https://github.com/changelog-app/changelog/pull/51) merged inbox, reaction
polling and source commands. [#152 decision receipt](https://github.com/changelog-app/changelog/issues/152#issuecomment-7671608753)
moved polling and `/decide` handling into the controller, recording choices
on the source issue without a separate assignment workflow. Phone push
unverified.

Amended by owner decision 2026-12-13 (shrink pass, coordinator relay):
emoji only. One #79 card per plan comment; card @mention replaces notice
batching. Controller records one final receipt on source. Source and inbox
commands, acks, hold/question emoji, reminders, source links and inbox
discovery removed. Command-era answers without receipt get a fresh card.

Owner decision 2026-12-14, Project chat: answer decision cards by comment
(option C); no self-dispatch. Owner reply on #79 wakes controller: letter,
`ok`/`yes`/👍 recommendation, `no`/👎 hold, `?` question; `#<source> <letter>`
when several cards wait; ambiguous → one bot note, no receipt. Card emoji
still count on next wake. Same receipt format.

Extended 2026-12-15 (#228: free-text reply ignored): any other owner reply is
a custom answer (≤300 chars, no HTML comments; `#<source> <text>` when
several wait). Receipt `Recorded your answer` quotes it; card collapses; assign
tells Copilot to follow it over the plan's options; build critic sees it. No
re-plan: edits after a plan still need a new issue. One comment may answer
several cards, one `#<source> <answer>` per line; each good line gets its own
receipt, bad lines get one note.

Owner 2026-12-15 (coordinator relay): cards only for owner classes: product
direction, design or UX; privacy or where data lives; money; health wording;
irreversible data changes; anything lowering rigor; architecture (new or
reversed ADR, new vendor, service or SDK, one-way door in the server data
model or sync protocol). The factory decides engineering detail, sequencing
and test strategy, informed by PRODUCT, ADRs, design docs and recorded owner
answers, and writes `Decided by factory: X (why, cites)`. The plan critic
checks each; a disagreement shows both cases and the factory's pick stands
unless the question is an owner class. High-risk and sensitive-area guards
above stay; their card asks an owner-class question. No override machinery:
the owner asks the coordinator for follow-ups.

Owner 2026-12-18 (coordinator relay; "No progress" pings did not help): factory-health notes leave #79. Four-hour
stall and autonomy-gate failures become one #147 line, same `factory-health` marker and dedupe, no @mention; the
coordinator watches #147. #79 and its @mention stay for owner classes: decisions, privacy revert, Agent QA redesign
(design, [ADR 0018](0018-agent-qa.md)), anything the factory can't fix itself.

Owner 2026-12-21 (coordinator relay, [ADR 0020](0020-factory-designer.md)): design round pings join #79 (design
class), one per round with @mention; owner answers on the idea, not #79. Not a card: no receipt, no `#N` parse.

Owner 2026-12-22 (verbatim via coordinator: "the decisions issue is so full that it's hard for me to track what needs
a response … i would rather the decisions come from the source issues"): the hub is retired; #79 closes, its comments
stay as receipts. One card per plan on the idea itself: @owner, the ask, 1-4 lines of context (what is being built,
why it needs him, what each option changes for people), options with a one-line tradeoff each, recommendation. Any
owner reply on the idea after the card answers it (letter, `ok`/👍, `no`/👎, `?`, or own words ≤1000 chars); no
`#<source>` parsing. Notes go on the idea. Same receipts (`source` kind); old `inbox` receipts stay valid; card marker
v3. Owner classes narrow: `product` = a brand-new product direction (design and UX are the factory's,
[ADR 0020](0020-factory-designer.md)); `architecture` retired (factory decides, one-way doors too); `reversal` added
(undoing an owner answer or owner ADR). High risk alone no longer asks; checked Data or privacy and Money or billing boxes still do (privacy: until 2026-12-31, below). Owner 2026-12-23
02:35Z (coordinator relay): asks post without @mention (card + `needs:decision`; he checks that view); an ask still
open with no owner comment 24 h after its `needs:decision` label event gets one `@owner` reminder on the item
(`factory-ask-reminder:v1:<event id>`, never repeated; `decisions.remind`). Applies to idea cards, Dependabot-major
and privacy-revert cards, design-judge asks and the token renewal issue. Owner 2026-12-22 23:50Z (coordinator relay): an Authentication or authorization box alone no longer asks; the factory decides and records "Decided by factory"; that build keeps the sensitive builder model, no batching, same critics and checks. Privacy
revert and Firebase-major cards move to their PR; Agent QA redesigns become ideas (#147 retired the same day; Agent QA itself 2026-12-29).

Decided by factory 2026-12-30 (#884: his answer was over 1000 chars, refused; a factory note 19 s later became the receipt): replies that start with
`Decided by factory` or `Summary for the build` answer nothing. Too-long reply that starts with a clear letter → that letter (his comment stays,
builder and critic read it), unless another capital A to E stands on its own: could be a second option, so also an article ("A test …", as in #884's
answer) asks again. One more letter from him costs less than a wrong build. Else the question stays open, and own words count again only after the note that says so. `assign` takes own words
given on the idea (`source`), not only from the hub (`inbox`).

Owner 2026-12-31, [from chat](https://github.com/changelog-app/changelog/pull/958#issuecomment-8266562599): "yes for both", to "May it skip that when all your decisions are already written down?" about ideas with the Data or
privacy box; he only hears about truly new privacy questions. Until then each new plan had to invent one: #938 asked again what he had answered on an
earlier plan. Box ticked, every privacy point decided by him, nothing new → the plan goes ahead. Something new, or in doubt → it asks. Money or
billing always asks; the other owner classes stay. Not on the planner's word: it names his comment per point, a script proves that it is his and names that
point, the plan critic reads it in full and looks for a point without one ([what counts](../ARCHITECTURE.md), `scripts/factory/decided.py`).
Decided by factory: only his comments on the idea count. Not the idea's own text, else every idea would decide its own privacy. Not an ADR: sessions and builds
write there too, and of 105 passages in 0002, 0017, 0027 and 0028 a script could prove 6 his. Decided only there → it asks, or he says it on the idea. A comment
he edits or deletes before the start is chosen stops it, with a note: the build reads only his newer comments.
