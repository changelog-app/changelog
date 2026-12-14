# Changelog

Changelog is a planned iPhone care log for feeds, diapers and growth, with widgets, Siri shortcuts and sync between two phones.

## Status

- Built: A SwiftUI app shell, a standalone Swift core package and unsigned simulator builds.
- In progress: [Factory sweep](https://github.com/kivarsha/changelog/issues/82).
- Next: Care logging, the rest of the [app MVP](docs/PRODUCT.md#mvp-checklist) and the [factory dashboard](https://github.com/kivarsha/changelog/issues/73).

The [iPhone build workflow](https://github.com/kivarsha/changelog/pull/56) has merged, but a successful device build is unverified. Find the [GitHub Pages dashboard](https://github.com/kivarsha/changelog/deployments) in the latest `github-pages` deployment.

[Open PRs](https://github.com/kivarsha/changelog/pulls) · [Copilot agent sessions](https://github.com/kivarsha/changelog/agents)

## How it's built

```mermaid
flowchart LR
    Idea --> Plan --> Copilot --> CI --> Merge[Auto-merge] --> Build[Unsigned build]
```

Copilot implements the plan. The owner weighs in when a decision is needed. Eligible PRs merge after required checks pass, and CI packages unsigned builds from `main`.

## Propose an idea

Use the [Idea form](https://github.com/kivarsha/changelog/issues/new?template=idea.yml). You don't need to add labels.

Check [Factory status](https://github.com/changelog-app/changelog/issues/147) for open work and the weekly digest. Answer a question in [Decisions](https://github.com/changelog-app/changelog/issues/79) with a reaction or `/decide #34 A`, using your issue number and choice. The source issue records your answer.

To try the app, download the unsigned iPhone artifact from a **CI** run on `main`. Follow the [installation steps](docs/OWNER-SETUP.md#try-changelog-on-an-iphone) to sign it locally.

- `factory:parked` means the work is deferred. It can resume if its recorded condition is met.
- `factory:halt` stops automation where the label applies until the owner clears it.

## Repository map

- [`App/`](App/): SwiftUI app.
- [`Packages/Core/`](Packages/Core/): Swift domain package with no dependencies.
- [`scripts/factory/`](scripts/factory/): Factory automation.
- [`docs/`](docs/): [Architecture](docs/ARCHITECTURE.md), [threat model](docs/THREAT-MODEL.md) and [decision records](docs/decisions/).

This repository is public. Use synthetic data only, including in issues, screenshots and test fixtures.
