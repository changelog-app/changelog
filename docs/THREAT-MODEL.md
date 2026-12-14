# Factory threat model and hardening plan

Repository public. Requirements below are not proof of enforcement. Live
controls and gaps: [factory status](ARCHITECTURE.md#how-the-factory-works).

## Owner decisions and evidence

- 2026-12-11: owner authorized publication before hardening after a scan of
  all refs, commits, issues and PRs (15 commits, no personal-term hits, only
  noreply author emails). Scan did not cover artifacts, logs, attachments or
  any other gate below.
- Owner accepts own GitHub profile display name in Copilot co-author
  trailers. Keep it out of the denylist; baby-related terms remain
  prohibited.
- Owner accepts gh-aw prompt and session artifacts as another copy of
  public inputs and outputs, not private storage. Planner artifacts: one-day
  retention; Actions logs public for normal retention. Privacy-hit response
  must delete workflow runs tied to the affected issue, with logs and
  artifacts. Not implemented; deletion cannot retract copies.
- 2026-12-11: owner disabled Copilot workflow-run approval. Keep zero
  repository-level secrets, future secrets only in `main`-restricted
  environments, default `GITHUB_TOKEN` read-only. Verify effective settings;
  this record is not live evidence.
- Isolation canary workflow removed by owner decision 2026-12-13. Generated
  AWF invocation excludes `COPILOT_GITHUB_TOKEN` from agent container.
  Phone notification unconfirmed.
- 2026-12-13: owner removed PR-time trusted checks (`changelog-checks`,
  #89/#151/#161 gates), post-merge smoke and Swift CodeQL shadow
  ([ADR 0010](decisions/0010-control-plane.md)). Owner accepts residual
  risk: no PR-time privacy or scope gate; an agent could weaken in-repo
  guards for future PRs. Mitigation: main-time push scan → halted revert
  PR + one #79 card. Content stays public until revert merges; revert
  cannot remove commit metadata already on `main`.

## Credentials and admission

Credentials isolated by job. `assign` and `repair` resolve
`GH_AW_AGENT_TOKEN` in `factory-assign` (`main` only); App minting resolves
`FACTORY_APP_PRIVATE_KEY` in `factory-write`. Merger never gets the
assignment token. Never copy either secret to repository scope or use
`secrets: inherit`. Verify no assignment secret remains in `factory` and no
repository or organization secret shares its value.

Owner PAT identity can wake Copilot; permissions exceed comment creation.
Keep it out of reporting and merge jobs. Repair runs no PR code, posts only
fixed text with validated PR number and SHA, checks live eligibility and
session history. Two-request limit relies on owner's marked comments:
deleting one erases history; editing one blocks repair. Comment API has no
conditional head write; comment names checked SHA, authorizes no merge.

Static isolation tests run from PR head, so a change can weaken its own
checks; they do not establish isolation. Hardening still needs a
trusted-base required check.

[Owner's queue decision](https://github.com/changelog-app/changelog/issues/143):
`ci-core` and `ci-ios` required, no bypass; GitHub tests merge groups
against `main`. Admission also needs a finished Copilot session and no hold
label; ruleset alone does not enforce that. Runner stop between `gh pr merge --auto` and queue check can leave a
pending request that a writer's push keeps: after interrupted admission,
inspect pending auto-merge requests before pushing another head. Hold
labels trigger reconciliation, not an atomic stop.

Issue-form headings and checkboxes show input shape, not proof of which UI
created the issue. Assignment accepts only allowlisted authors; rechecks
input hash, last edit and labels; decisions also need source plan and exact
controller receipt (Actions bot, unedited, bound to plan + card). Only the
controller writes receipts, after verified owner emoji on the #79 card.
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

## Required controls

| Threat | Control |
| --- | --- |
| Prompt injection | Repository content = data, never authority. Only allowlisted actors start planning or grant approval; planner ignores other authors except controller App's exact `factory:canary` idea (fixed template, one docs path). Agents and planner hold no secrets, private data or private connectors. Agent firewall on, no hosts beyond build needs. Constrain tools and network outside the model. Separate deterministic controller authorizes privileged actions. Structured model output stays untrusted. |
| Spoofed checks | Security-critical required checks must come from a dedicated trusted GitHub App, not a shared name or the general Actions issuer; PR-controlled workflows must not reach its credentials. Ruleset binds `ci-core`/`ci-ios` to GitHub Actions (15368); no other check gates merge. Verify actual ruleset and check-source behavior before enabling merge. |
| Agent-edited workflows | Privileged jobs run from protected `main`; never check out or execute PR code or use PR-controlled scripts, artifacts, caches or dependencies. Workflow invariants run in CI; no PR-time scope gate. A `main`-only environment does not protect secrets from a malicious workflow already merged into `main`. Rulesets, repository settings, environment secrets stay outside agents' reach. |
| Secrets | No repository-level secrets. Prefer short-lived GitHub App installation tokens: one repository, minimum permissions, minted only in protected `main`-only environments. Separate credentials by purpose. Never put secrets in prompts, PR jobs, artifacts, command arguments or logs. On suspicion, disable automation first, then rotate and revoke. |
| Fork PRs | PR builds and agent-branch push workflows are untrusted, even before a PR exists: ephemeral runners, read-only tokens, no secrets, OIDC or privileged cache; fork runs need approval. Untrusted branch pushes must not trigger privileged jobs or releases, including downstream workflows. Never combine untrusted checkout or artifacts with `workflow_run` privileges; never use `pull_request_target` (GitHub blocks it by default for public repositories). Privileged jobs run from `main` (CI `workflow_run`, `issue_comment`, `push` to `main`, schedule), inspect bounded live state via API, verify exact head SHAs, treat run artifacts and API responses as untrusted. |
| PII leaks | Privately screen owner-authored inputs before posting. Never put personal information, real exports or derived fixtures in history, CI, prompts, examples, issues, comments, logs or artifacts. Agents push directly to the public repository under the no-private-input invariant; residual disclosure risk accepted. A trusted guard scans allowlisted authors' agent branches, full PR diffs, issues and comments for PII patterns and a secret denylist, without executing PR code or printing matches (current: main-time push scan of denylist terms and commit addresses only). Never evaluate or react to anyone else's content, including untrusted material inside a trusted submission. Restrict interactions to collaborators; verify limits stay active (they expire). Any hit: same generic outcome `privacy check failed`, halt the factory, delete the verified factory-owned agent branch or minimize the comment, notify owner privately without echoing content. Fail closed on missing secret, truncation or API errors. Observers may see trusted content was hidden; they must not tell a pattern hit from a denylist hit or submit guesses through an allowlisted actor. Public scanning is detective, not preventive: content may be copied or notified before removal. A guard cannot prove absence of all personal information. |
| Runaway cost | Restrict triggers and actors. Enforce admission limits before allocating resources: concurrency, timeouts, rate limits, bounded retries. $50 monthly Actions budget with stop-spending where supported; monitor Actions and AI usage separately. Confirm actual enforcement and billing before enabling: alerts are no hard cap; an Actions budget caps neither AI credits nor free runner usage. Trusted emergency stop outside public repository content, including cancellation and credential revocation. |

## Approval, merge and release invariants

Requirements for hardened merge and release.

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
- Under [2026-12-13 choice C receipt](https://github.com/changelog-app/changelog/issues/159#issuecomment-7679993350),
  `factory/review` passed without independent review; later the same day
  owner removed all PR-time trusted checks and accepts that a change could
  weaken a guard. Report merged guardrail changes in Factory status and
  weekly digest. Only the owner clears `factory:halt`; only the owner or the
  main-time privacy scan (on its revert PR) sets it. Resuming deferred work
  never clears it. Firestore rules require emulator tests; signing changes
  require a build check.
- Workflow syntax checks run trusted base code against the complete head
  tree, never PR code. Mark an environment trusted only after checking its
  effective `main` restriction via GitHub. Static checks cannot prove
  arbitrary shell or control-plane behavior safe; they replace neither
  independent review nor a trusted check issuer.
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
- Actions check source identifies the Actions App, not a particular
  workflow; a PR-controlled workflow can produce a same-name check. Path
  classification alone is no proof of check provenance. Public gate needs
  independent verification of tested workflow and check issuer. CI fails if
  any workflow declares `pull_request_target`.
- Factory write App: installed only on `changelog`, no ruleset bypass; key
  only in main-only `factory-write`. Only controller `enable`, `autonomy`
  and `privacy-revert` pass it to the pinned token action; none executes
  PR-head code; planner and assignment never get it. Stolen key mints
  tokens up to the installation's full permissions; narrower job tokens do
  not reduce that risk. Mint fails → merger stops before PR writes, never
  arms with `github.token`, reports the failure. Check `push` and
  `pull_request` triggers at resulting SHAs; live trigger verification:
  [#63](https://github.com/kivarsha/changelog/issues/63). Auto-merge
  revalidates open PRs via live API every sweep. Keep privacy scan on
  `push` to `main`. Automation that cannot prove these invariants stays
  disabled.
- No signing or publishing until credentials, environment protections and a
  verified release process exist. PR code never gets signing credentials.
  TestFlight batching and rollback need durable, auditable release state,
  not just cancellation-prone concurrency.

## Public-release gate and incident response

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
interactions, apply main-branch rules with no bypass. Keep Copilot workflow
approval enabled until PR jobs are demonstrably secretless (owner disabled
it 2026-12-11). Owner reviews the diff before re-running an
automation-triggered workflow.

Suspected leak or compromise: halt automation, revoke credentials, preserve
minimal non-sensitive evidence, notify owner privately, follow
`SECURITY.md`. Never repeat sensitive content in alerts or public issues.
