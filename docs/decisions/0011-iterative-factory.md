# Iterative factory delivery

Status: Accepted

## Context
Prove factory loop before hardening, signing or shared storage.

## Decision
First, a walking skeleton: synthetic inputs, no secrets reachable by
agents. It plans an idea, assigns the coding agent, runs CI, merges an
eligible green change, produces an unsigned simulator artifact. Repository
already public. Bootstrap ruleset required strict CI checks. Scope and
privacy checks deferred until the loop worked; this iteration was not the
final security boundary.

Next, finish outstanding privacy and hardening checks; introduce the public
ruleset. [Owner decision in #143](https://github.com/changelog-app/changelog/issues/143)
replaces strict up-to-date checks with non-strict required checks and a
native merge queue. [ADR 0010](0010-control-plane.md) sets compensating
controls for automatic control-plane merges.

Signing and TestFlight follow public hardening; shared backend work follows
that.

## Consequences
[#55](https://github.com/changelog-app/changelog/issues/55) reached merged
[#56](https://github.com/changelog-app/changelog/pull/56) through planning,
assignment and auto-merge. First unsigned IPA
[`push` run](https://github.com/changelog-app/changelog/actions/runs/48977482288)
failed; a [later `main` run](https://github.com/changelog-app/changelog/actions/runs/49103299526)
published `Changelog-unsigned-device` and `Changelog-unsigned-simulator`.
End-to-end red-CI repair unverified. Under the [#152 decision receipt](https://github.com/changelog-app/changelog/issues/152#issuecomment-7671608753),
`ci.yml` owns both required jobs and unsigned artifacts; release stub
removed. Owner decision 2026-12-14 (Apple Developer Program): CI
`testflight` job uploads internal TestFlight builds from `main` pushes,
inactive until env `testflight` holds the App Store Connect key.
Owner decision 2026-12-31 ([from chat](https://github.com/changelog-app/changelog/pull/931#issuecomment-8251803119)):
every build is meant for his external TestFlight list too, without a click. Uploads are no longer internal-only; `testflight-external.yml` submits
the newest one to Apple's beta review and adds it to one external group.
Prepared only: nothing goes out until he has read the privacy policy, filled in
Test Information and said so. Switch: `TESTFLIGHT_EXTERNAL_GROUP`, unset until then.

Keep the [threat model](../THREAT-MODEL.md) release gate, including
check-provenance, head-binding and grant-consumption risks.
