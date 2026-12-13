# Public agent output and private inputs

Status: Accepted

## Context
Public agent branches can expose content before privacy guard runs.

## Decision
Allow direct public agent pushes with bounded residual disclosure risk.
Agents have no secrets, real exports, private data or derived fixtures in
their environment, prompts or available inputs; use synthetic fixtures only.
Keep the firewall enabled with no additional hosts beyond build needs.
The planner ignores non-allowlisted authors. The denylist is available only
to trusted jobs that never execute PR code. Screen owner-authored inputs
privately before publication and scan public outputs as defense in depth.

## Alternatives
Rejected isolated private staging and publication. Revisit if agents
ever need private inputs.

## Consequences
Post-publication scanning cannot prevent prior exposure or guarantee absence
of personal information. Verify trusted check provenance, validate the base
atomically and protect the control plane. The [#161 rollout decision](https://github.com/changelog-app/changelog/issues/161#issuecomment-7681966839)
temporarily permits queue admission without verified trusted checks.
Before enabling public pushes, verify agent runtime, setup steps, connectors,
hosts and checkout credentials cannot access private inputs or privileged
credentials. Verify push capability narrowly scoped to factory-owned branches
without bypassing branch protection. Untrusted branch pushes must not trigger
privileged workflows or release jobs.
