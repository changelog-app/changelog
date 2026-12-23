# Factory flow: Project and local dashboard

Status: Accepted

## Context
Factory work needs one live view of items and stages, and a separate view of
factory health (throughput, stage lead time, CI health, manual recovery).
Nothing publishes per commit. Free only.

## Decision
One pure module (`scripts/factory/flow.py`) turns GitHub history into item
facts; `flow_fetch.py` reads flags, times, titles and cause codes, never
comment or annotation text. Two consumers:

- Private org Project, pinned by number. `factory-project.yml`: hourly cron,
  issue events + dispatch, ubuntu, job `sync` in `factory-write`. Factory App
  token scoped to Actions, Issues, Pull requests read + Organization projects
  write; no `GITHUB_TOKEN` rate budget. Writes only Project items, fields,
  views. Refuses a public or renamed destination. Off unless variable
  `FACTORY_PROJECT_SYNC` = `on`.
- Local dashboard (`flow_dashboard.py`, `flow_page.py`): renders one HTML file
  on the machine that runs it. Never committed or published by CI. Cache
  private to the user; code changes only on an explicit update.

Manual recovery is counted as incidents from evidence, not raw actions under
a shared login (`flow.Incidents`). Change markers:
`.github/factory/changes.json`; factory changes that may move flow metrics
append a line.

## Consequences
Factory App needs Organization projects write + Actions read. No controller
behavior change. Project charts and roadmap date fields have no API and are
set in the UI.
