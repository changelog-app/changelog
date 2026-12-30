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
  batch partners; current state. A Mac build queued, started or over starts the
  same update directly (`workflow_run`; signal only, state read again; under
  `factory:halt` too, like cron). Decided by factory 2026-12-28: no controller
  wake there, because GitHub keeps one waiting controller run and a skipped one
  for every other workflow's start could replace it. Daily full run (cron, else that job once due;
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
  One idea (owner 2026-12-27, `flow_idea.py`): picked on the served page, its time from filing to merge in five
  chapters next to a typical idea from before #794 (middle half of that week's merges, builder ideas out) or another
  idea. `GET /idea` answers only with the page's token, same Host rule. Nothing preloaded; file on disk has none of it.
  Reads artifact `mac-builder*` of that idea's and the older Mac builds once, keeps command names and times only.
  Credits section (owner 2026-12-26) also reads usage records of the app's local
  logs. Session names and amounts never leave that machine.
  Accepted: other accounts on the same Mac can open the address.

Shipped = idea closed completed + merged PR that closes it, says `Part of`
it (owner 2026-12-25: demoted closing lines hid shipped ideas) or comes from
its Mac build: branch `mac-builder/<idea>-<run>` in this repository, never a
fork (2026-12-27: #775 read as "Done, no PR"). Builds and their PRs after the
idea closed = replays: not its time, stage or cost, still in Mac usage.

Mac builds ([ADR 0026](0026-mac-builder-pilot.md)) count as building, their
queue as Mac wait. Once an idea had a build, its `factory:parked` counts as
hold only up to the plan; no build or open PR in hand = still "on hold" now.
Starting a build by hand = no rescue, unless that idea's build before failed.
Mac wait includes jobs no Mac ever took. Planning and review times come from
the run each plan and review comment names; a design request names none, there
the planner run that started with the idea counts. On the Project an idea is
Building from dispatch until the run is over, however it ends, then back until
its PR is open (owner 2026-12-28, from chat: card stayed in Planned). Exception (2026-12-28, ADR 0026): build pushed on top of another
PR = own stage "Built, waiting" until its PR opens or the factory's comment says
dropped. Known from branches `mac-builder/*` without a PR.

Mac minutes = builds + PR and merge-queue runs, in both views. Amended
2026-12-29 (owner, from chat: progress easy to follow in Project and
dashboard): until then Project read build runs, not their jobs, so #799 showed
46 there and 94 on the dashboard (48 building). Rule came with the Building
stage, which needs no job; it saved reads. Two needs now: same total, and a run
says `in_progress` during its Linux jobs too, so only its Mac job proves that a
Mac was free. Cost: one read per build; update reads only open ideas' builds
that aren't over or failed, and open PRs' tests that go on.

"Right now" (owner 2026-12-29, from chat): each open idea says in one line what
it waits for and who moves it on. One source, `Flow.step` in the shared record;
Project field and dashboard show the same words. Fixed phrases + issue numbers,
no title or comment text. Facts don't settle it → "being checked" or "the
factory checks", never a guess. Display only: nothing starts, stops or
selects on it. No label, no second tracker. Every update rewrites all open ideas:
one closing changes what others wait for. Same day (owner, from chat): open PRs without an idea get a card and
a line too, they need Macs and hold ideas up (#878 held #881 for hours, unseen). Both say if tests wait for a Mac or
run on one; an idea behind the same app files names that work (`assignment.start_on` decides, not a second rule).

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
