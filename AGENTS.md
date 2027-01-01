# Agent guide

## Map

- `App/`: SwiftUI entry point.
- `Packages/Core/`: dependency-free domain package.
- `docs/PRODUCT.md`: product scope, UX principles.
- `docs/design/pebble-spec.md`: UI follows this spec; tokens in `pebble-tokens.json`, mockups beside it.
- `docs/ARCHITECTURE.md`: boundaries, factory overview.
- `docs/decisions/`: architectural decision records (ADRs).
- `.github/factory/models.yml`: pinned model per factory role; CI checks workflows match.
- `.github/factory/changes.json`: dashboard chart markers for events without a PR (limit change, runner outage).
  Factory and CI PRs mark themselves by title: `feat|fix|perf|refactor(factory|ci): …` or `ci: …`.
- `docs/THREAT-MODEL.md`: security requirements, release gate.
- `docs/PRIVACY.md`: published privacy policy, wording is the owner's. Fixed path: app and App Store Connect link to it.
  Change in what leaves the phone → check it, `App/PrivacyInfo.xcprivacy` and the
  [App Privacy list](docs/OWNER-SETUP.md#what-to-declare-under-app-privacy).

## Commands

- `swift test --package-path Packages/Core`
- `swift build --package-path Packages/Core`
- `swift format lint --strict --recursive App Packages/Core/Sources Packages/Core/Tests QuickLogUITests`
- `xcodegen generate`
- `xcodebuild -project Changelog.xcodeproj -scheme Changelog -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO build`
- `swiftlint lint --strict` before every push. Keep each Swift file you touch
  ≤380 lines and each type body ≤235: `--strict` fails at 400/250, and PRs
  merging together add up (#472 left the queue at 403).

iOS 27 only. Guard iOS 27-only APIs with `#if compiler(>=6.4)`: Swift CodeQL
builds on Xcode 26.6 until CodeQL supports Swift 6.4.

## Branches

Use `<type>/<slug>`, short kebab-case slug: `feat/` app features,
`fix/` bugs, `design/` UI/UX, `infra/` CI and factory, `docs/`, `chore/`.
GitHub manages `copilot/*` and `dependabot/*` prefixes.

## Definition of done

Everything here public. Synthetic data only. Never publish personal
information, secrets or private fixtures. Keep Core independent of UI and
backend frameworks. Test affected behavior. Run applicable checks; never
claim unrun checks passed. Prefer a unit test. New UI test or `QATour/` step →
PR names the serious failure only it catches (owner 2026-12-25, UI tests cut;
[ADR 0025](docs/decisions/0025-ui-test-budget.md)). Exempt: a test that only
takes an idea's pictures. They go in a short test of the idea's own: own launch,
own list, ≤4 min. List: new `area` with the idea's new files as `paths`; no new
file → the screen's `area`, no `paths`.
UI test → its area's `scripts/screenshot-sets/<area>.json` (`tests`, `minutes`,
picture names; one picture-taking test per set). Find controls by accessibility
identifier; shared steps per screen: `QuickLogUITests/Screens.swift`. Screen file → `paths` of its
own area, not of all that picture it. PR rounds run touched areas,
after a passed round only those changed since (`ci_paths.since`), light + dark,
one Mac (`ci_paths.shares`), main's full suite too; Mac builder PRs unit tests only
(`ci_paths.built`), its Mac only the idea's own UI test and the widget boards: old
UI tests it adapts run first on `main` (ADR 0025); merge queue runs no iPhone job. Main full suite runs every area every 2 h, 12 h in drain mode
(#79 comment 7925401172).
Amount control changes: set units in Settings. Check the visible unit and
spoken amount; see [pump spec §9](docs/design/pump-addendum.md#9-amount-control-bottle-and-pump).
Update product, architecture and decision docs
when affected. Docs touched → caveman full + update stale statements.
Code defines current behavior: flag discrepancies, fix docs.

Accepted ADRs bind. `decision:made` plus factory bot `Recorded your choice: X`
receipt authorizes the changes choice X covers. Amend conflicting ADRs in
same PR; cite the receipt in each. Conflict outside recorded choice, or no
receipt? Stop that work. File issue labeled `needs:decision`.
Owner asks live on the source issue (one card, context, options; owner
2026-12-22, no #79 hub). Ask only owner classes (`planner.OWNER_DECISIONS`);
decide the rest: `Decided by factory: X because Y`. Only owner answers
cards (reply on the issue or emoji); never answer for them.
Record consequential decisions in existing minimal ADR format.

## Factory controls

Only the owner clears `factory:halt`. Only the owner and the controller
can set it; the controller sets it only on privacy hits.
On a privacy hit after a push to `main`, the controller opens a PR to
restore the previous tree and labels it `factory:halt` and `factory:privacy`.
Hit only in an earlier commit of the push → issue with the same labels, no revert.
Generic card on that PR + `needs:decision`; no @mention (one reminder after 24 h). #147 Factory
status is retired (owner 2026-12-22); bot lines go to closed #84.
Report only `privacy check failed`; never quote the match or name its commit or
file (`privacy_scan find` is for the owner's machine). Leave existing halts for
owner review.

Ship useful partial work in a scoped PR; list blockers and follow-ups.
`Blocked:` PR title only when no useful change is possible: keep draft,
state blocker in body, link one issue in this repository, commit no
placeholders. Controller then parks linked issue for manual review (no
automatic resume), closes only placeholder drafts, keeps real changes open
as draft.

Defer open issue: factory bot adds `factory:parked` (create label if
missing), then posts one unedited bot comment:

```text
Parked: The implementation depends on the storage decision.
Resume when: issue #123 is completed.
<!-- factory-parked:v1:456 -->
```

Replace `456` with this issue's `factory:parked` **label event** ID.
Give real reason and one condition:
- Same-repo dependency: `issue #N is completed`.
- Decision on this issue: `the owner answers plan comment N` (plan comment
  ID, not issue number).

Controller verifies condition. Valid owner answer can clear matching park
immediately. Missing or ambiguous evidence leaves issue parked. Unparking
grants no assignment authority. Stuck sessions, retry limits:
[ADR 0013](docs/decisions/0013-factory-watchdog.md).

Shelve (not planned now): owner or coordinator only, never the factory.
Close as not planned, add `shelved`, post `Shelved: <reason>. Revive:
reopen this issue.` Allowlisted reopen revives it: controller retires old
bot comments, drops stale labels, plans fresh.

## Routing

Show, don't tell. Lead with evidence or the question. No recap.

Style:
- Non-owner text (plan comments, PR bodies, commits, code comments, docs,
  agent messages): `caveman` full. Commits: `caveman-commit`, with one
  override: use only `Refs #N` for issue references. The merge queue keeps
  commit messages. Closing lines belong only in the PR description, once per
  issue. Copilot's generated `- Fixes #N` counts.
- Owner-facing text (README, setup, briefs, @mentions, digest, owner-action
  issues, guardrail summaries, TestFlight notes, app UI copy): `humanizer`.
- Never compress: code, commands, paths, numbers, errors, security/legal
  wording. Never humanize factory markers, JSON or slash commands.

README status and `docs/PRODUCT.md` MVP checkboxes: weekly retro batches
updates. Outside that batch, edit README only when changing setup or usage
instructions it contains.

| Task | Skill |
|---|---|
| PR body | `pr` |
| Edit AGENTS.md, skills, agents | `writing-for-agents` |
| SwiftUI UI critique | `review-ios-ui-apple-hig` |
| VoiceOver, Dynamic Type, Voice Control | `ios-accessibility` |
| Red PR check | `diagnose-ci-gate` |
| Commit message | `caveman-commit` |
| Owner-facing prose | `humanizer` |
