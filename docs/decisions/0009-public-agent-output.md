# Public agent output and private inputs

Status: Accepted

## Context
Public agent branches can expose content before privacy guard runs.

## Decision
Allow direct public agent pushes; accept bounded residual disclosure risk.
Agent environment, prompts and inputs hold no secrets, real exports,
private data or derived fixtures; synthetic fixtures only. Firewall on, no
hosts beyond build needs. Planner ignores non-allowlisted authors. Denylist
reaches only trusted jobs that never execute PR code. Screen owner-authored
inputs privately before publication; scan public outputs as defense in
depth.

## Alternatives
Rejected isolated private staging and publication. Revisit if agents ever
need private inputs.

## Consequences
Post-publication scanning cannot prevent prior exposure or guarantee
absence of personal information. Owner decision 2026-12-13 removed PR-time
trusted checks: queue admission needs only required CI; each push to `main`
is scanned, as a whole and commit by commit, for denylist terms and
non-noreply commit addresses; hit → halted revert PR. Term only in an earlier
commit → halted issue, no revert: history stays public either way (owner
2026-12-28, chat). Protect the control plane. Before enabling public pushes,
verify agent runtime, setup steps, connectors, hosts and checkout
credentials cannot reach private inputs or privileged credentials. Verify
push capability narrowly scoped to factory-owned branches without bypassing
branch protection. Untrusted branch pushes must not trigger privileged
workflows or release jobs.
