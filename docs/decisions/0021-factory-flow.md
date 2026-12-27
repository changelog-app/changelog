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

- Private org Project, pinned by number. `factory-project.yml`, ubuntu, job
  `sync` in `factory-write`, one concurrency group, never on push. Event
  update: controller's last job `project` (dispatch only, no secret) starts it
  after a wake when a stage input moved; changed rows + linked ideas, PRs,
  batch partners; current state. Daily full run (cron, else that job once due;
  at most one a day) + manual dispatch: history, CI rounds, Mac minutes,
  TestFlight. Each run
  reads changes since the last successful run, never its trigger. Amended
  2026-12-23 (owner choice): replaces hourly polling. Factory App
  token scoped to Actions, Issues, Pull requests read + Organization projects
  write; no `GITHUB_TOKEN` rate budget. Writes only Project items, fields,
  views. Refuses a public or renamed destination. Off unless variable
  `FACTORY_PROJECT_SYNC` = `on`.
- Local dashboard (`flow_dashboard.py`, `flow_front.py`, `flow_credits.py`, `flow_page.py`): renders one HTML file
  on the machine that runs it. Never committed or published by CI. Cache
  private to the user; code changes only on an explicit update.
  `--serve` (owner 2026-12-25): same page at `http://127.0.0.1:8421/` with a
  Refresh button; file on disk has none. Refresh = POST with random token per
  server start; other Host or Origin refused, page read too (DNS rebinding).
  Opening it with data older than an hour refreshes too (no daily job).
  One refresh at a time: second click joins, file lock across processes.
  Failure keeps last page, shows one reason. Logs no token.
  Credits section (owner 2026-12-26) also reads usage records of the app's local
  logs. Session names and amounts never leave that machine.
  Accepted: other accounts on the same Mac can open the address.

Shipped = idea closed completed + merged PR that closes it or says `Part of`
it (owner 2026-12-25: demoted closing lines hid shipped ideas).

Manual recovery is counted as incidents from evidence, not raw actions under
a shared login (`flow.Incidents`).

Change markers come from titles of merged factory and CI PRs. Amended
2026-12-25 (owner choice): replaces one line per PR in
`.github/factory/changes.json`, where any two open PRs conflicted. File keeps
older entries and events without a PR.

## Consequences
Factory App needs Organization projects write + Actions read. No controller
decision change; controller `project` job holds `actions: write` only to
dispatch the sync. Project charts and roadmap date fields have no API and are
set in the UI.
