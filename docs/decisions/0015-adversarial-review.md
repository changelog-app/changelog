# Adversarial review

Status: Accepted (owner decision 2026-12-14, Project chat)

## Context
One model plans, one implements; nothing challenges either before merge.
Old trusted `factory/review` check deadlocked the queue (removed 2026-12-13).

## Decision
Cross-family critic at plan and build stage. Owner decision 2026-12-17
(relayed, "always latest"): roles pin a family, not a version.
`.github/factory/models.yml` maps role → family and family → pinned version;
`models.rb` fails CI if a workflow drifts. No cheap tiers.

| Role | Family |
| --- | --- |
| planner | Opus (high reasoning) |
| plan_critic | Astra |
| Mac builder | Opus, pinned in `scripts/mac_builder.py`, not here ([ADR 0026](0026-mac-builder-pilot.md)) |
| build_critic | Sonnet (also `factory-diagnose`, coordinator 2026-12-16) |
| final_critic | Astra: last verdict on a sensitive PR (coordinator 2026-12-24) |
| threat_detection, rest | Astra |
| designer | Astra ([ADR 0020](0020-factory-designer.md), owner 2026-12-21) |

Resolver (`factory-models.yml`, daily + after a failed agent run): lists the
factory token's Copilot models; per family, newest GA (no preview, internal,
experimental or `-fast`) that answers one tiny request. Change → factory App
PR with `models.yml`, regenerated `.md` pins and compiled locks; auto-merges
on a resolver receipt for its head when only pin lines change. Pin stops
answering → falls back to newest older model that answers, + a note on the bump PR. Pins
stay in git: runs reproducible, every switch in history.

Plan: planner run drafts, calls inline `plan-critic` sub-agent once, folds
must-fix into the one published plan; comment line `Critic (plan-critic): …`.
Small idea ([owner 2026-12-27, from chat](https://github.com/changelog-app/changelog/pull/789#issuecomment-8134149702)):
short plan, no plan critic. Decided by factory
([#789](https://github.com/changelog-app/changelog/pull/789#issuecomment-8134150006)): small = one or two screens, nothing that
touches data, sync, privacy, the server, sign-in or another sensitive area; planner decides, in doubt not small. ≤400 words is
an instruction, not a check: a longer plan still publishes. Line says
`not run, small idea: <why>`. Code accepts it only with every Sensitive areas box unchecked, `risk` `low` and no owner
decision; else `factory:critic-skipped`. Build critic unchanged for every PR.
Design fidelity (coordinator 2026-12-21, [ADR 0020](0020-factory-designer.md)): a PR whose plan has
`design_shots` gets its critic once this head's CI run completes, with approved mockup | screenshot pairs it opens
as images; missing or diverged state = must-fix.
Build: first time a managed PR has Copilot finished, admission posts a
request marker and dispatches `factory-review` (+1 workflow, no new secrets).
Coordinator decision 2026-12-17 (efficiency retro, owner asked 08:34Z): the
critic runs beside CI, not after green (requested on the wake after the session ends; a verified Copilot
reply waits ≤5 min for that end, coordinator 2026-12-18: marker delay median 3.9 min, p75 8.2); a must-fix waits ≤45 min for this
head's CI, and one round carries the must-fix plus any red CI, plus the merge of `main` when the PR conflicts
([ADR 0013](0013-factory-watchdog.md)). Owner 2026-12-18 (Mac contention): PR iOS shards wait
for this head's pending verdict (no request yet: up to 10 min after Copilot's session ends, coordinator 2026-12-18)
and hold on must-fix until the fix push cancels them; the must-fix round waits for
ci-core only, so the fix push is the first Mac round. Fail open on critic failure or timeout. A red-CI nudge
waits ≤30 min for a pending verdict. Admission still needs green + verdict. Critic gets plan, PR description, changed-file list, screenshot
artifact presence (one look at collect, no wait: factory review 2026-12-18) and up to 480 KB of whole-file diffs (sensitive files, then what ships in the app, then tests;
generated/binary listed only; carried as a file from `collect` to `activation`, there in env-sized pieces the prompt joins). Was 195 KB, 480 only for the last review, until
the owner's go of 2026-12-29 (from chat): #835 and #843 (354 and 360 KB) lost 59 and 56 paths, seven of them shipped code, so
#807 couldn't close by itself. Now one limit, and admission reads the same selection. Files left out →
`factory:critic-partial`, never a must-fix (#223). Same for cut text; limits since 2026-12-31 in ARCHITECTURE.md (4,000 characters of criteria held #955). Checks each
acceptance criterion and evidence requirement (tests, screenshots); missing
or code-contradicted evidence = must-fix (#206 gap, 2026-12-14). Rounds capture touched areas and the pictures the
plan maps ([ADR 0025](0025-ui-test-budget.md)). The critic must not require others
([owner answer #578, 2026-12-22](https://github.com/changelog-app/changelog/issues/578#issuecomment-7951241700)). Verdict
comment lists must-fix and nits; route verifies or deletes it. Must-fix →
on a design one owner-PAT `@copilot` round linking the verdict (plus this head's failed
checks when red); on the Mac builder's PR a fix round there ([owner 2026-12-29, from chat](https://github.com/changelog-app/changelog/pull/858#issuecomment-8184135414)) → next green head admits.
Clean → admit. Nits never block. Review run is Actions-token dispatched, so
its completion emits no `workflow_run`: `route` ends with one controller
dispatch per review (event-driven, not polling; ADR 0010/0013 no
self-dispatch stands, #213 stall 2026-12-14).
Every PR (owner 2026-12-24, relayed; was: Copilot PRs and local PRs closing one planned idea; 46 of 57 PRs merged since
12-23 came from other branches): the critic reviews every PR people or Copilot open. Dependabot and model-pin PRs keep
their own proof. Local PR: no Copilot-session wait, drafts wait until the author readies them, must-fix → the author's
next head is the fix round (no `@copilot`). Same for a PR someone gave Copilot by hand, since 2026-12-29. No linked plan → judged against the description and `AGENTS.md`. Docs-only PR
that links no idea and touches no ADR, sync-design or THREAT-MODEL → no verdict. Rules (workflow, prompt, scripts, path
lists, `AGENTS.md`) come from main, never the PR.
Sensitive PRs (same decision; paths: `review.SENSITIVE` = sync, server, restore, consent, workflows, factory code): merge
only with a clean verdict on the final version, at most three verdicts, no fail open. A clean merge of main or a
docs-only push keeps the verdict; a hand-edited merge or one that drops a main change doesn't. Reviews two and three wait for green CI. Exception (owner request 2026-12-25): after a
first must-fix, the second runs before the iPhone tests on a changed, finished or ready version with green ci-core (Mac builder's PR: may still run,
[ADR 0026](0026-mac-builder-pilot.md)) and no `design_shots`; PR shards wait for it within the limits above (its request: up to 10 min after ci-core). Second one (2026-12-29, #892): a must-fix the Mac builder calls wrong, nothing red → next review of the same version at once (ADR 0026). A clean verdict still needs green CI and the delivery
check. Failed review (declined, malformed, none, >30 min) → same request once more, never
reworded. Second failure in a row, or third verdict not clean → one last review
of the same head by `final_critic`: another family and vendor, so one model's refusal or repeated wrong must-fix (#631:
three times) doesn't end a good PR. It gets every earlier must-fix, the author's replies and every sensitive file, and must
rule on each one. Decided by factory (2026-12-25): a must-fix in the third verdict gets its fix round like the first two, and
the last review judges the author's next version, because on the same one it could only confirm a real finding. Of 15
sensitive PRs since #705, 3 went straight to it: #684 cleared, #699 and #718 held. The author's reply instead of a push, or
4 h without either (the stall limit; parked time not counted, coordinator 2026-12-27, #742), sends the same version. Still three verdicts, one last review. Clean admits; anything else holds, as does a sensitive file no review can show and a later push beyond main or plain docs: PR note +
`factory:parked`. Nobody lifts a hold; way out = new,
smaller PR.
Decided by factory (2026-12-26): no review, first to last, of a version that conflicts with `main`. Solving the conflict makes a
new version, so the review is spent, and after the last one it means a hold (#741).
The critic also sees `Decided by factory: …` comments on the idea and the owner's own, before and after its plan (2026-12-29: the plan follows them, also against the issue text), and those and his chat answers (` (from chat)`) on the PR itself. Decisions
settle what to build, never excuse a defect.
Mac builder PRs ([owner 2026-12-27, from chat](https://github.com/changelog-app/changelog/pull/785#issuecomment-8132258441); [ADR 0026](0026-mac-builder-pilot.md)): head branch `mac-builder/*` in this
repository → must-fix only for a real defect, a missing part of the idea (approved mockup included), a data or privacy risk,
a security problem. Decided by factory
([#785](https://github.com/changelog-app/changelog/pull/785#issuecomment-8132258833)): missing test = nit unless it leaves such a
defect or risk uncovered; changed screen without a light and a dark picture = must-fix. Other pictures, `QATour/` steps, scope
beyond the plan = nit. `Delivery` follows: a gap that is only a nit doesn't count against `complete`, a must-fix does. Flag from `collect` (`ci_paths.built`, main's code), not PR text. Must-fix keeps its effect; every other PR keeps the full list.
PR with several linked ideas (old bundles, or by people; new bundles ended
2026-12-23): the critic gets every linked plan (`Plan for #N`); delivery and
the partial-delivery rule apply per issue.

## Consequences
Fail open, sensitive PRs aside: missing critic line → proceed; review run ended without a usable
verdict (route posts `factory-review-failed` marker, #223), or none 30 min after the request → asked once more, then
proceed. Both label `factory:critic-skipped`. Bounded: one plan round, one
review, one re-review and one fix round per PR. Re-review: after a clean
verdict, commits that change `ci_paths.TRIGGERS` paths beyond a clean merge
(merge commit: files differing from both parents; rebase or caps = doubt) get
one request on the new head before admission; same fail-open rules
(coordinator relay 2026-12-15, #252 hand-merge into 6 App files). Critics are quality gates, not security
gates; required CI and admission controls stay authoritative. Plan critic
use is self-reported by the planner (line, not proof).
