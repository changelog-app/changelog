# Factory threat model and hardening plan

Repository public. Requirements below are not proof of enforcement.
See [factory status](ARCHITECTURE.md#how-the-factory-works) for live controls
and verification gaps.

First iteration: public walking skeleton, synthetic inputs, no secrets
reachable by agents. On 2026-12-11 owner authorized publication before
hardening, after coordinator reported scanning all refs, commits, issues and
PRs: 15 commits, no personal-term hits, only noreply author emails. Report
does not establish artifacts, logs, attachments or every other gate below
were inspected.

Owner accepts their GitHub profile display name appearing in Copilot
co-author trailers. Do not include that name in the denylist; baby-related
terms remain prohibited.

Owner accepts gh-aw's prompt and session artifacts as additional copy of
public inputs and outputs, not private storage. Planner artifacts configured
for one-day retention; Actions logs remain public for normal retention. Future
privacy-hit response must delete workflow runs associated with affected issue,
including their logs and artifacts. Remediation not implemented yet; deletion
cannot retract copies already made.

On 2026-12-11 owner disabled Copilot workflow-run approval. Maintain
zero repository-level secrets, place any future secrets only in environments
restricted to `main`, and keep default `GITHUB_TOKEN` read-only. Verify
effective settings rather than treating this record as live evidence.

The tick passes credential names only to the reusable workflows that need
them. The assignment job and repair nudge resolve `GH_AW_AGENT_TOKEN` in
`factory-assign`; App-token minting resolves `FACTORY_APP_PRIVATE_KEY` in
`factory-write`. The watchdog passes only the App key to the merger.
Do not copy either secret to repository scope or use `secrets: inherit`.

On 2026-12-11, hosted synthetic canary passed on `main` (run 48771453490);
same workflow on temporary non-main ref was rejected by `factory`
environment before any job step (run 48771474976). Bounded probe found no
canary in agent environment or selected mounted paths; its controlled
synthetic POST to local sink was blocked. Probe did not inspect every
host path or prove general isolation. Two live planner runs (48778947879 and
48779039032) successfully posted routine plan and decision brief. Generated
AWF invocation excludes `COPILOT_GITHUB_TOKEN` from agent container; scan
results found no canary or recognizable PAT pattern in those runs' logs or
artifacts. At the time, `GH_AW_AGENT_TOKEN` remained canary, did not reach
the planner, and assignment was disabled. Phone notification still needs
owner confirmation.

Live assignment uses separate `factory-assign` environment. Its branch
policy permits only `main`. Verify the old assignment canary is removed from
`factory` and no repository or organization secret uses the same value.
Static isolation tests run from the PR head, so a change can
weaken its own checks. A trusted-base required check remains necessary; the
tests do not independently establish isolation.

The `factory-assign` owner PAT also authenticates the watchdog's `nudge`
job. Its owner identity can wake Copilot and its permissions exceed comment
creation. Keep the PAT out of the reporting and merge jobs. The
allowlisted inline job executes no PR code and posts only fixed text with a
validated PR number and SHA. It checks live eligibility and session history.
The two-request limit relies on retaining the owner's marked comments;
editing or deleting them can erase that history. GitHub's comment API has
no conditional head write. A head can move after the final read; the
comment names the checked SHA and does not authorize a merge.

The [owner's queue decision](https://github.com/changelog-app/changelog/issues/143)
keeps `ci-core` and `ci-ios` required with no bypass. GitHub tests merge
groups against `main` without requiring each PR branch to stay current.
Under the [#89 decision](https://github.com/kivarsha/changelog/issues/89#issuecomment-7659535044),
`changelog-checks` issues the four factory checks.
Its installation grants only Checks write and mandatory Metadata read on `changelog`.
The controller rejects the merge App as the source of required factory checks.
The [#161 choice A receipt](https://github.com/changelog-app/changelog/issues/161#issuecomment-7681966839)
changes enforcement of [#151](https://github.com/changelog-app/changelog/issues/151).
During rollout, a PR can enter the queue without verified privacy, scope,
invariant or review results. The controller reports fixed reason codes. Holds,
including `factory:halt`, still block. Three consecutive distinct real PRs with
all four successes from `changelog-checks` for the live PR, base and head restore
blocking permanently. Failed verification breaks the streak. Checks awaiting
publication cannot earn a pass or reset the streak. They block once enforcement resumes.
The ruleset alone does not enforce this admission policy. The owner
accepts the risk that an agent could weaken in-repo guards for future PRs.
GitHub's default public-repository policy blocks `pull_request_target` runs
at startup. Auto-merge and Dependabot workflows use trusted `workflow_run`
after CI, `issue_comment` where needed, and scheduled reconciliation. They
execute from `main` and never check out PR code or consume run artifacts.
Auto-merge sweeps all open PRs targeting `main` on every trigger and verifies
each live head through the API. A non-success completion disables auto-merge
only for its matching live head; ineligible PRs can also be disarmed.
For managed PRs, the merger checks that `gh pr merge --auto` produced a
queue entry and withdraws a request left pending. If the runner stops
between those calls, a writer's push can retain the pending request.
After an interrupted admission, inspect pending auto-merge requests before
pushing another head. Hold labels trigger reconciliation, not an atomic stop.
Iteration 2 plan-scope and privacy checks must use `workflow_run`,
`issue_comment` or `schedule`, never `pull_request_target`. Run artifacts and
API responses are untrusted data.
Issue-form headings and checkboxes identify expected input shape, not
cryptographic proof of which UI created issue. Assignment workflow
accepts only allowlisted authors and rechecks published input hash, issue's
last edit time and current labels. For inbox decisions it also checks the
source plan, the source-to-comment binding and the live owner answer. A
status label, a receipt or a collapsed inbox comment alone cannot authorize
assignment. The API reads and subsequent assignment are not atomic: a hold
can block the next assignment, but cannot cancel a session already started.

## Assets and trust boundaries

Protect private family information, credentials, integrity of `main` and
releases, and Actions and AI budgets. Public issues, comments, pull requests,
branch names, file contents, logs, artifacts and model output are untrusted.
Allowlisted accounts can be compromised, so identity alone does not make
content safe. Approval authorizes only described change, not instructions
embedded in that change.

Attacker may submit or edit issue, comment or fork pull request; influence
agent's prompt, output or dependencies; attempt to impersonate check; and
cause repeated executions or expensive work. Compromised collaborator or
automation credential has larger blast radius and must be revocable.

## Required controls

| Threat | Control |
| --- | --- |
| Prompt injection | Treat all repository content as data, never as authority. Only allowlisted actors may start planning or grant approval; the planner ignores other authors. Keep agents and the planner free of secrets, private data and private connectors; keep the agent firewall enabled with no additional hosts beyond build needs. Constrain tools and network access outside the model. A separate deterministic controller authorizes privileged actions. Structured model output remains untrusted. |
| Spoofed checks | Security-critical required checks must come from a dedicated trusted GitHub App, not just share a name or the general GitHub Actions issuer. PR-controlled workflows must not access its credentials. The merger independently checks the exact head SHA, source App, conclusions and applicable rules. Missing, stale, ambiguous or incomplete results cannot count toward rollout and fail closed once blocking resumes. Verify GitHub's actual ruleset and check-source behavior before enabling merge. |
| Agent-edited workflows | Trusted checks run from the protected base, never the PR head. Sensitive and control-plane changes require an approved narrow plan and syntactic workflow checks. No privileged job checks out or executes PR code or uses PR-controlled scripts, artifacts, caches or dependencies. A `main`-only environment does not protect secrets from a malicious workflow already merged into `main`. Rulesets, repository settings and environment secrets remain outside agents' reach. |
| Secrets | No repository-level secrets. Prefer short-lived GitHub App installation tokens scoped to one repository and minimum permissions, minted only in protected environments restricted to `main`. Separate credentials by purpose. Never place secrets in prompts, PR jobs, artifacts, command arguments or logs. Rotate and revoke on suspicion; disable automation first. |
| Fork PRs | Treat all PR builds and agent-branch push workflows as untrusted, even before a PR exists. Use ephemeral runners, read-only tokens, no secrets or OIDC and no privileged cache access; require approval for fork runs. Ensure untrusted branch pushes cannot trigger privileged jobs or releases, including downstream workflows. Never combine untrusted checkout or artifacts with `workflow_run` privileges; do not use `pull_request_target`, which GitHub blocks by default for public repositories. Privileged checks run from `main`, use GitHub APIs to inspect bounded live state, verify exact head SHAs, and treat API responses as untrusted. |
| PII leaks | Privately screen owner-authored inputs before posting. Never put personal information, real exports or derived fixtures in repository history, CI, prompts, examples, issues, comments, logs or artifacts. Agents may push directly to the public repository under the no-private-input invariant; this accepts residual disclosure risk. A trusted guard scans allowlisted authors' agent branches, full PR diffs, issues and comments for PII patterns and a secret denylist, without executing PR code or printing matches. Never evaluate or react to content from anyone else, including untrusted material embedded in a trusted submission. Restrict interactions to collaborators and verify limits remain active; they expire. On any hit give the same generic outcome, `privacy check failed`, halt the factory, delete the verified factory-owned agent branch or minimize the comment, and notify the owner privately without echoing content. Fail closed on missing secret, truncation or API errors. An observer can see that trusted content was hidden; it must not be possible to distinguish a pattern hit from a denylist hit or submit guesses through an allowlisted actor. Public scanning is detective, not preventive: content may already have been copied or notified before removal or minimization. A guard cannot prove absence of all personal information. |
| Runaway cost | Restrict triggers and actors; enforce admission limits before allocating resources, with concurrency, timeouts, rate limits and bounded retries. Set a $50 monthly Actions budget with a stop-spending policy where supported, and monitor Actions and AI usage separately. Confirm actual enforcement and billing before enabling; alerts alone are not a hard cap, and an Actions budget does not cap AI credits or free runner usage. Provide a trusted emergency stop outside public repository content, including cancellation and credential revocation. |

## Approval, merge and release invariants

Requirements for hardened merge and release.

- Each protected change binds exactly one issue to an immutable plan revision
  and a specific owner approval. Bind the grant to the repository, PR, base
  and head SHAs, policy revision, plan hash, narrow path globs and expiry. Validate the author,
  exact IDs, creation and edit state via the API, expiry under seven days,
  and a durable single-use grant. Revalidate at merge; changed revisions, edits, ambiguity,
  missing records, incomplete diffs, renamed sources, deletions, or API failures
  deny authorization. A comment merely containing an approval is not enough.
  The owner approves a plan, not a PR: a trusted gate must bind its resulting
  machine grant to the final base and head after checking the approved scope.
  Path containment does not prove semantic compliance with plan; accepted
  limitation. Mechanical invariant checks provide additional evidence, not proof.
- Under the [2026-12-13 choice C receipt](https://github.com/changelog-app/changelog/issues/159#issuecomment-7679993350),
  `factory/review` passes without independent review of factory changes. The owner
  accepts the risk that a change could weaken a guard. Privacy, invariants and
  plan scope run in both enforcement modes. Report merged guardrail changes in
  Factory status and the weekly digest. Only the owner clears `factory:halt`. Only the
  owner or the trusted guard on a verified privacy hit may set this kill switch.
  Resuming deferred work never clears it.
  Firestore rules require emulator tests; signing changes require a build check.
- Workflow syntax checks must run from trusted base code against the complete
  head tree, not execute PR code. A caller may mark an environment trusted
  only after checking its effective `main` restriction through GitHub. Static
  checks cannot prove arbitrary shell commands or control-plane behavior safe;
  they do not replace independent review and a trusted check issuer.
- Evaluate the complete base-to-head change, not a paginated or truncated
  subset. Check both ends of a rename. Architecture boundary changes also
  require an architecture or ADR update. Policy and allowlists come from a
  trusted base revision; a PR cannot expand its own authorization.
- Merge only the exact validated head SHA, with all current required checks,
  no halt and no unresolved authorization failure. Resolve concurrency and
  replay with atomic grant consumption or an equivalent durable serialization
  strategy; a workflow concurrency group alone is not a durable grant store.
  Use a merge queue or equivalent fail-closed serialization to ensure the
  validated base cannot change between validation and merge. Validate the
  actual merge candidate and policy revision, make halt remove queued work,
  and reconcile ambiguous merge outcomes before retrying. If unavailable,
  keep automated merge disabled.
- The organization's native queue checks merge groups against the current base.
  This does not bind owner label to head SHA: issue-label
  event records actor and time, not labeled head, and commit dates
  can be chosen by author. Trusted record of labeled head needed.
  Nor does passing commit check expire when approval, issue, label or PR
  body changes. Closing issue on merge alone cannot serialize two PRs
  that both passed while it was open. These are unresolved limitations, not
  guarantees of the private iteration.
- GitHub Actions check source identifies Actions App, not particular
  trusted workflow. PR-controlled workflow can produce check with same
  name. Control-plane path classification alone must not be presented
  as proof of check's provenance. Public gate requires independent
  verification of tested workflow and check issuer. CI also fails if any
  workflow declares `pull_request_target`, preventing regression to
  public-repository startup failure.
- The factory write App is installed only on `changelog`, with no ruleset
  bypass. Its private key belongs only in the main-only `factory-write`
  environment. Only the merger and post-merge smoke recovery job give that key to the pinned
  token action. Only `publish` uses the checks App key, held in main-only
  `factory-checks`. None of these jobs executes PR-head
  code. A stolen key could mint tokens up to the installation's full
  permissions; narrower job tokens do not reduce that risk. Keep it
  out of the planner, assignment and `evaluate` jobs. The watchdog passes
  only the key name to the reusable merger; `enable` resolves its value
  from `factory-write`. If minting fails, the merger stops before any PR
  writes. It never arms with `github.token`. Report a failed mint.
  Check `push` and `pull_request` triggers at their resulting SHAs.
  Live trigger verification: [#63](https://github.com/kivarsha/changelog/issues/63).
  Privileged auto-merge and Dependabot handling run from `main`
  on CI `workflow_run` completion, relevant `issue_comment` events and a
  schedule; no PR code or workflow-run artifacts are consumed. Auto-merge
  revalidates open PRs through the live API on every sweep. Keep iteration-2
  plan-scope and privacy checks on `workflow_run`, `issue_comment` or `schedule`; never restore
  `pull_request_target`. An automation that cannot prove these invariants
  stays disabled.
- Release work must not sign or publish until credentials, environment
  protections and a verified release process exist. Never give PR code access
  to signing credentials. TestFlight batching and rollback need a durable,
  auditable release state, not just cancellation-prone concurrency.

## Public-release gate and incident response

Before any visibility change, scan every reachable commit and relevant Git
metadata for secrets, PII patterns, the private denylist and author emails in
a trusted environment, with no output containing matches. Inspect repository
settings, issue and PR history, PR refs, LFS, release assets, attachments,
Actions logs and artifacts separately; a Git history scan does not cover them.
Remediate privately, then rescan. Do not flip visibility automatically. GitHub
may retain data already disclosed and history rewriting cannot retract copies.
Reverify effective protections after a visibility change: GitHub documents
that Actions logs become public and push rulesets are disabled on that change.

Enable the available secret scanning, push protection, CodeQL, Dependabot alerts
and private vulnerability reporting after the public flip; verify actual
availability and configuration. Disable Wiki and Discussions, restrict
interactions and apply main-branch rules with no bypass. Keep Copilot workflow
approval enabled until PR jobs are demonstrably secretless. Before an owner
re-runs an automation-triggered workflow, review the associated diff.

On a suspected leak or compromise, halt automation, revoke credentials, preserve
minimal non-sensitive evidence, notify the owner privately and follow
`SECURITY.md`. Do not repeat sensitive content in alerts or public issues.
