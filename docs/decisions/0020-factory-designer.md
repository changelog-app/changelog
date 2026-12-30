# Factory designer

Status: Accepted (owner request 2026-12-21, coordinator relay; amended 2026-12-22, 2026-12-24, 2026-12-29)

## Context
Design rounds ran on owner's laptop: local session wrote HTML mockups,
rendered PNGs with Chrome, drafted `docs/design/<topic>-addendum.md`; owner
picked; docs PR merged; ideas filed after. Owner 2026-12-21: "a separate
design special agent … html should be ok … we should be able to do it somehow
on linux". Follow-up same day (coordinator relay): conversation on the idea
issue, any number of rounds, owner says when it's good; labels show the state.
SwiftUI previews need Mac minutes; HTML + headless Chrome runs on Linux.

## Decision
- Role `designer` in `.github/factory/models.yml` (Astra, latest GA). Runs
  before planner and builder when an idea needs a design.
- Labels: `design:needed` (planner `needs_design` or owner/coordinator),
  `design:iterating` (rounds open), `design:approved` (owner said good).
  Planner and builder skip `design:needed` and `design:iterating`.
- Controller job `design` (no secret) opens one bot task issue
  `factory:design` per idea, native blocker of the idea; `design-relay`
  (checkout-free, owner PAT, re-reads inputs) assigns Copilot with the
  designer model. Design work holds no build back; at most 2 open at once.
  Task names the ideas that land first (owner 2026-12-28): designer reads their plans and merged designs.
- Amendment 2026-12-22 ([owner answer #578](https://github.com/changelog-app/changelog/issues/578#issuecomment-7951241700)):
  show light and dark variants. Old night mockups remain historical.
- Round = docs PR push of `docs/design/mockups/<topic>/r<N>/`: HTML, PNGs
  (synthetic data), `round.json`. Session over → controller
  posts the round on the idea (thumbnails, numbered variants, what changed),
  no mention (owner 2026-12-22: no #79 hub). Owner replies on the idea
  in his own words; relay posts it to the PR as `@copilot` feedback.
  Non-owner comments ignored. No round limit.
- Amendment 2026-12-22 (owner, coordinator relay: "the mastermind/controller
  can make some decisions, doesn't need to involve me with every design";
  "3 variants instead of 2"): round 1 = 3 clearly different variants; later
  rounds refine the pick (1–3). Factory judge picks each round:
  `factory-review` in design mode (build-critic model, other family than
  the designer), dispatched by the design job per round head. Reads idea,
  owner comments on it, `docs/design/flat-addendum.md` (supersedes Pebble),
  addenda headers, one sheet of the round's PNGs. Posts `Factory design pick (v1)` on the PR;
  route verifies or deletes it and marks the head failed. Clean pick →
  receipt `j<id>` on the idea (FYI, no mention) → finalize. Judge
  `Owner: new direction` or `reversal` → one ask on the idea +
  `needs:decision`, no mention (24 h reminder, ADR 0014).
- Amendment 2026-12-24 (owner via coordinator: a failed pick is not his
  question): failed run, no pick in 30 min or a pick outside the round →
  the designer's `recommend` from `round.json` → receipt `d<round comment
  id>` with its reason (FYI) → finalize; owner reply still wins.
- Owner, 2026-12-29, from chat: "for the first run, let me decide on the
  designs, don't decide for me". Label `design:owner` on an idea → he picks.
  No judge run, no pick, no `recommend` fallback, no timeout. Every round,
  until he picks, is his question: variants in columns, light above dark,
  designer's recommendation with reason, how to answer, `needs:decision`.
  Labeled after a factory pick (`j`, `d`), PR unmerged → pick void,
  admission holds (`design_open`), he is asked. Other ideas unchanged.
- Owner always wins. Exact owner comment `approved`, `this is good`,
  `looks good`, `lgtm`, `go` or `ship it`, plus the variant number when a
  round has several, or owner adds `design:approved` → receipt. Any other
  owner comment → feedback relay, also over a factory pick while the PR is
  open (drops `design:approved`). Owner words never inferred. His approval
  waits for the redraw (#572). Idle after 30 min: ask again, never auto-approve. Receipt →
  `@copilot` finalize: keep the picked set, delete other rounds, addendum
  with Rejected list. Admission waits for the finalize request of the
  newest receipt.
- Controller binds the design PR to its task with one bot comment, found via
  the task timeline's cross-reference (PR body is Copilot's; edits can't
  unbind). Admission holds design PRs
  (`design_open`, `design_scope`) until bound and the finalize request on an
  approved idea; `docs/design/` only; closes only its task. Unbound Copilot
  PR with a `round.json` holds too. Build critic then reviews like any managed PR. Merge closes the task
  → idea unblocked → planner plans against the merged addendum.
- Rendering: `scripts/design/render.py` (headless Chrome, 1206×2622),
  `scripts/design/fonts.sh` fetches Apple SF Pro / SF Pro Rounded / SF Mono
  in Copilot setup steps, outside the checkout. Apple license: mockups of
  Apple-platform apps only → never commit, cache or upload font files;
  `tests/test_design.py` rejects font binaries. Download fails → Inter, PNGs
  stamped "fallback font". Mockup colors from `docs/design/mockups/pebble.css`
  (generated from `pebble-tokens.json`).
- Real app chrome (owner 2026-12-21 on #528, coordinator relay): setup also
  fetches the newest green `main` CI screenshots (`scripts/design/baseline.py`,
  gitignored); mockups draw on them via `docs/design/mockups/chrome.css`
  (backdrop, top/tab-bar crops, title patch, sheet frame measured from the
  screenshots). `round.json` names its baseline run; controller verifies it
  and flags newer screens. No hand-kept chrome to go stale.

## Consequences
Owner hears about a design only for a new visual direction, a reversal or
an idea labeled `design:owner`: one ask on the idea with `needs:decision` (owner 2026-12-22, 2026-12-24;
were #79 pings, ADR 0014); replies go on the idea. Each round costs one
build-critic run (≤10 min); the design job gains `actions: write` to
dispatch it. Guardrails: new `design-relay` job holds `GH_AW_AGENT_TOKEN`
(`workflow-invariants.rb` SECRET_JOBS). Copilot setup downloads ~220 MB per
session (7 s on `ubuntu-24.04`, run 50769297528). A planned idea labeled later keeps its plan; the build reads the
merged addendum. Guide: [`docs/design/designer.md`](../design/designer.md).

Coordinator 2026-12-21 (design fidelity; #541 built #528's sparse and long-gap
states off the mockups, #546): `design:approved` idea → plan JSON
`design_shots` maps every approved image (receipt → round → manifest variant,
final path on main) and any other mockup it implements to a PR screenshot
stem; verifier rejects gaps (`design_shots`, bounded retries). PR closing such
an idea: critic requested once this head's CI run completes; collect pairs each mockup with the
screenshot (Chrome, Linux) for the critic to open; missing or diverged state
= must-fix, one fix round. No Mac time; iOS shards may wait ≤10 min grace.
