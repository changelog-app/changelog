# Factory flow: Project and local dashboard

Status: Accepted

## Context
Owner 2026-12-22: wants overview of all development, place to check decisions
without pings, and factory health view (throughput, stage lead time, where
time goes, CI health, owner load). Laptop interventions (decisions, reruns,
hand fixes) should trend to 0. Nothing publishes per commit. Free only.

## Decision
One pure module (`scripts/factory/flow.py`) turns GitHub history into item
facts; `flow_fetch.py` reads (facts only, no comment text). Two consumers:

- Org Project "Development" (private). `factory-project.yml`: hourly cron,
  issue events (cron fires every few hours at best) + dispatch, ubuntu, job
  `sync` in `factory-write`. Factory App token scoped
  to Actions, Issues, Pull requests read + Organization projects write; no
  `GITHUB_TOKEN` rate budget. Writes only Project items, fields, views.
  Project = state: finished items skipped; backfill newest first,
  `FLOW_CAP` items/run. Off until variable `FACTORY_PROJECT_SYNC` = `on`.
- Local dashboard (`flow_dashboard.py`, Plotly via `uv`): owner's Mac,
  daily launchd + on demand, incremental cache. HTML stays local, never
  committed or published by CI.

Interventions = human-identity actions by kind (everyone acts as owner
login). Owner-PAT factory comments carry `<!-- factory-` markers, so
excluded; Copilot commits as owner with committer GitHub, so pushes count by
committer. Change markers: `.github/factory/changes.json`; factory changes
that may move flow metrics append a line.

## Consequences
App gains org Projects write + Actions read (owner grants once). No
controller behavior change; owner @mentions unchanged. Insights charts and
roadmap dates are owner clicks (no API). Counts before 2026-12-14 are noisy:
old factory dispatched its workflows with owner token.

Amended 2026-12-23 (Astra review; owner approved the incident counter 07:14Z):
Project pinned to #1, refuses public. Shipped needs a merged linked PR.
Headline = recovery incidents by evidence class, not raw actions; owner
answers, device checks and relays shown apart. `needs:test` items get
their own view.
