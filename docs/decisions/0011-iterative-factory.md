# Iterative factory delivery

Status: Accepted

## Context
Prove factory loop before hardening, signing or shared storage.

## Decision
First build a walking skeleton using synthetic inputs and no secrets
reachable by agents. It plans an idea, assigns the coding agent, runs CI,
merges an eligible green change and produces an unsigned simulator artifact.
Owner had already made repository public. The bootstrap ruleset required
strict CI checks. Scope and privacy checks were deferred until the loop
worked; this iteration was not the final security boundary.

Next, complete the outstanding privacy and hardening checks and introduce the
public ruleset. The [owner decision in #143](https://github.com/changelog-app/changelog/issues/143)
replaces strict up-to-date checks with non-strict required checks and a native
merge queue. [ADR 0010](0010-control-plane.md) sets the compensating controls
for automatic control-plane merges.

Signing and TestFlight follow public hardening; shared backend work follows
that.

## Consequences
[#55](https://github.com/kivarsha/changelog/issues/55) reached merged
[#56](https://github.com/kivarsha/changelog/pull/56) through planning,
assignment and auto-merge. Unsigned iPhone IPA workflow merged. First
[`push` run](https://github.com/kivarsha/changelog/actions/runs/48977482288)
failed building the IPA. A [later `main` run](https://github.com/changelog-app/changelog/actions/runs/49103299526)
published both `Changelog-unsigned-device` and `Changelog-unsigned-simulator`.
End-to-end red-CI repair remains unverified. Under the [#152 decision receipt](https://github.com/changelog-app/changelog/issues/152#issuecomment-7671608753),
`ci.yml` owns both required jobs and unsigned artifacts. Remove the release
stub. No workflow signs or publishes a TestFlight build.

Keep the [threat model](../THREAT-MODEL.md) release gate, including
check-provenance, head-binding and grant-consumption risks.
