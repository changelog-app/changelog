# Agent guide

## Map

- `App/`: SwiftUI entry point.
- `Packages/Core/`: dependency-free domain package.
- `docs/PRODUCT.md`: product scope and UX principles.
- `docs/ARCHITECTURE.md`: boundaries and factory overview.
- `docs/decisions/`: architectural decision records (ADRs).
- `docs/THREAT-MODEL.md`: security requirements and release gate.

## Commands

- `swift test --package-path Packages/Core`
- `swift build --package-path Packages/Core`
- `swift format lint --strict --recursive App Packages/Core/Sources Packages/Core/Tests`
- `xcodegen generate`
- `xcodebuild -project Changelog.xcodeproj -scheme Changelog -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO build`

Set `IOS_RUNNER` repository variable to `macos-26` if `xcode-27`
unavailable; runner change requires explicit retry.

## Branches

Use `<type>/<slug>` with short kebab-case slugs: `feat/` app features,
`fix/` bugs, `design/` UI/UX, `infra/` CI and factory, `docs/`, `chore/`.
GitHub manages `copilot/*` and `dependabot/*` prefixes.

## Definition of done

Everything here public; never include personal details.
Synthetic data only. Keep Core independent of UI and backend frameworks.
Test affected behavior. Run applicable checks. Update product, architecture,
and decision docs when affected. Never claim unrun checks passed. Never
publish personal information, secrets or private fixtures.

Docs touched → caveman full + update stale statements.
Owner-facing prose uses `humanizer`.

Accepted ADRs bind. `decision:made` plus a factory bot `Recorded your choice: X`
receipt authorizes the changes choice X covers. Amend conflicting ADRs in the
same PR. Cite the decision receipt in each amended ADR. Conflict outside the
recorded choice or no receipt? Stop that work. File issue labeled `needs:decision`.
Code defines current behavior. Flag discrepancies. Fix docs.
Record consequential decisions in existing minimal ADR format.

## Factory controls

Only the owner may set or clear `factory:halt`, with one exception: the trusted
guard may set it on a verified privacy hit. Ping @kivarsha privately on that
path. Report only `privacy check failed`; never quote the match. Leave existing
halts for owner review.

Ship useful partial work in a scoped PR. List blockers and follow-ups.
Use `Blocked:` only when no useful change is possible. Keep draft, state
blocker in body, link one issue in this repository. Do not commit placeholders.
Controller parks linked issue for manual review. Closes only placeholder
drafts. Keeps real changes open as a draft. No automatic resume condition.

Defer open issue: factory bot adds `factory:parked`. Create label if missing.
Auto-resume: post one unedited bot comment after labeling:

```text
Parked: The implementation depends on the storage decision.
Resume when: issue #123 is completed.
<!-- factory-parked:v1:456 -->
```

Replace `456` with this issue's `factory:parked` **label event** ID.
Give real reason and one condition. Same-repo dependency: `issue #N is completed`.
Decision on this issue: `the owner answers plan comment N`.
Use plan comment ID, not issue number, for that decision.
Daily watchdog verifies condition. Valid owner answer can clear matching
park immediately. Missing or ambiguous evidence leaves issue parked.
Unparking grants no assignment authority.
Only the stuck-session controller may set a dated retry. See [ADR 0013](docs/decisions/0013-factory-watchdog.md).

## Routing

Show, don't tell. Lead with evidence or the question. No recap.

Style:
- Non-owner text (plan comments, PR bodies, commits, code comments, docs,
  agent messages): `caveman` full. Commits: `caveman-commit`.
- Owner-facing text (README, setup, briefs, @mentions, digest, owner-action
  issues, guardrail summaries, TestFlight notes, app UI copy): `humanizer`.
- Never compress: code, commands, paths, numbers, errors, security/legal
  wording. Never humanize factory markers, JSON, `/decide` commands.

README status: weekly retro batches updates. Outside that batch, edit README
only when changing setup or usage instructions it contains.

| Task | Skill |
|---|---|
| PR body | `pr` |
| Edit AGENTS.md, skills, agents | `writing-for-agents` |
| SwiftUI UI critique | `review-ios-ui-apple-hig` |
| VoiceOver, Dynamic Type, Voice Control | `ios-accessibility` |
| Red PR check | `diagnose-ci-gate` |
| Commit message | `caveman-commit` |
| Owner-facing prose | `humanizer` |

