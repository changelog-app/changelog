"""Project sync trigger (ADR 0021): the controller's last job (`project`) runs this after every eligible wake, once
that wake's jobs are done. It only dispatches `factory-project.yml`, the one job holding the Project credential.

- Daily full sync (`daily`): due once per UTC day after FULL_HOUR (Actions cron rarely fires) unless a full run
  succeeded since then, one is queued or running, or one started within RETRY (failed fulls retry at most hourly). The
  cron run is `daily` too, and a `daily` run that finds a full run succeeded since FULL_HOUR stops at once
  (`daily_done`): cron and this fallback never both scan the same day. Manual `full` always runs.
- Otherwise an event update, only when a stage input changed at or after the newest sync run's start (`changes`; no
  slack here, that run reads after it starts), no sync run is waiting to start (it reads current state after this
  wake, so it covers it) and the newest finished run did not fail within BACKOFF.
- A Mac build queued, started or over wakes no controller: `factory-project.yml` starts that update itself.

Every sync run shares one concurrency group and reads changes since the last successful run started, never its
trigger payload, so a pending run replaced by a newer one loses nothing. `changes` is shared with the update run."""

from datetime import datetime, timedelta, timezone
import os
from urllib.parse import urlencode

from . import flow, flow_fetch
from .watchdog import api, timestamp, write_json

WORKFLOW = "factory-project.yml"
FULL, UPDATE = "Project full sync", "Project update"
FULL_HOUR = 13
RETRY = timedelta(hours=1)
# After a failed sync run, wakes wait this long before the next update.
BACKOFF = timedelta(minutes=10)
# A sync run re-reads changes this close before the last success started (API lag). Reads only: the trigger compares
# against the newest start without it, so a handled change never starts another run.
SLACK = timedelta(minutes=2)
LOOKBACK = timedelta(hours=48)
PAGES = 5
# Stage, date and live-filter inputs (flow.stage, flow.record, the Needs views). Project item events stay out: the
# sync's own writes never wake it again.
EVENTS = {"closed", "reopened", "merged", "added_to_merge_queue", "removed_from_merge_queue", "ready_for_review",
          "convert_to_draft", "copilot_work_started", "copilot_work_finished", "copilot_work_finished_failure",
          "blocked_by_added", "blocked_by_removed"}
LABELS = flow.DESIGNING | {"design:approved", "plan:posted", flow.ASK, *flow.STUCK, *flow.IDEA_HOLDS}
WAITING = {"queued", "pending", "waiting", "requested"}


def stamp(when):
    return when.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def relevant(event):
    kind = event.get("event")
    if kind in ("labeled", "unlabeled"):
        return (event.get("label") or {}).get("name") in LABELS
    if kind in ("assigned", "unassigned"):
        return (event.get("assignee") or {}).get("login") == flow.COPILOT
    return kind in EVENTS


def changes(get, repo, since):
    """({number: latest change}, complete) for issues and PRs whose stage inputs moved at or after `since`: stage
    events (repository issue events, newest first), new issues and PRs, factory comments that say where an item stands
    (`flow_fetch.FACTS`, a review), CI runs of PRs and merge groups and Mac builds of open planned ideas that started,
    re-ran or finished (job progress inside a run is no stage change).
    complete=False when a list ran past its page limit (the caller widens its read)."""
    s, out, complete = stamp(since), {}, True

    def add(n, when):
        out[n] = max(out.get(n, when), when)

    for page in range(1, PAGES + 1):
        rows = get(f"repos/{repo}/issues/events?per_page=100&page={page}")
        for e in rows:
            if (e.get("created_at") or "") >= s and e.get("issue") and relevant(e):
                add(e["issue"]["number"], e["created_at"])
        if len(rows) < 100 or (rows[-1].get("created_at") or "") < s:
            break
    else:
        complete = False
    rows = get(f"repos/{repo}/issues?" + urlencode({"state": "all", "sort": "created", "direction": "desc",
                                                    "per_page": 100}))
    new = [r for r in rows if r["created_at"] >= s]
    for r in new:
        add(r["number"], r["created_at"])
    complete &= len(new) < 100
    told = get(f"repos/{repo}/issues/comments?" + urlencode({"since": s, "sort": "created", "direction": "desc", "per_page": 100}))
    for r in told:
        fact = flow_fetch.event_facts(r | {"event": "commented"})
        if r["created_at"] >= s and ("agent" in fact or fact.keys() & flow_fetch.FACTS.keys()):
            add(int(r["issue_url"].rsplit("/", 1)[1]), r["created_at"])
    complete &= len(told) < 100
    runs = get(f"repos/{repo}/actions/workflows/ci.yml/runs?per_page=100")["workflow_runs"]
    for r in runs:
        moved = max(r["created_at"], r.get("run_started_at") or "", r["updated_at"] if r["status"] == "completed" else "")
        if moved < s:
            continue
        if r["event"] == "pull_request":
            for p in r.get("pull_requests") or []:
                add(p["number"], moved)
        elif r["event"] == "merge_group":
            match = flow.QUEUE_BRANCH.match(r.get("head_branch") or "")
            if match:
                add(int(match[1]), moved)
    complete &= len(runs) < 100 or runs[-1]["created_at"] < s
    built = [(flow.build_for(r), max(r["created"], r["started"], r["updated"] if r["status"] == "completed" else ""))
             for r in flow_fetch.builds(get, repo).values()]
    built = [(n, moved) for n, moved in built if n and moved >= s]
    if built:
        # A closed idea's run is a replay, and the run's number is typed by hand: it may name nothing at all.
        rows = get(f"repos/{repo}/issues?" + urlencode({"labels": "plan:posted", "state": "open", "per_page": 100}))
        planned = {r["number"] for r in rows}
        for n, moved in built:
            if n in planned:
                add(n, moved)
    return out, complete


def started_at(run):
    return timestamp(run.get("run_started_at") or run["created_at"])


def since(runs, now, running=False):
    """Sync run reads: from the newest successful start minus SLACK. Trigger (`running`): from the newest successful or
    running start, no slack."""
    done = [started_at(r) for r in runs if r["status"] == "completed" and r.get("conclusion") == "success"
            or running and r["status"] == "in_progress"]
    return max(max(done) - (timedelta(0) if running else SLACK), now - LOOKBACK) if done else now - LOOKBACK


def anchor(now):
    today = now.replace(hour=FULL_HOUR, minute=0, second=0, microsecond=0)
    return today if now >= today else today - timedelta(days=1)


def daily_done(runs, now):
    """A full run (manual, cron or fallback) succeeded since the last anchor."""
    return any(r.get("display_title") == FULL and r["status"] == "completed" and r.get("conclusion") == "success"
               and timestamp(r["created_at"]) >= anchor(now) for r in runs)


def full_due(runs, now):
    fulls = [r for r in runs if r.get("display_title") == FULL]
    if any(r["status"] != "completed" for r in fulls) or daily_done(runs, now):
        return False
    return not any(r.get("conclusion") != "cancelled" and now - timestamp(r["created_at"]) < RETRY for r in fulls)


def sync_runs(get, repo, now):
    """Sync runs created since an hour before the last daily anchor, newest first (at most three pages)."""
    query = urlencode({"created": ">=" + stamp(min(anchor(now), now - RETRY) - RETRY), "per_page": 100})
    rows = []
    for page in range(1, 4):
        batch = get(f"repos/{repo}/actions/workflows/{WORKFLOW}/runs?{query}&page={page}")["workflow_runs"]
        rows += batch
        if len(batch) < 100:
            break
    return rows


def notify(repo, now, get, post, enabled):
    """What this wake started: 'daily', 'update', or why nothing."""
    if not enabled:
        return "off"
    if get(f"repos/{repo}/issues?labels=factory%3Ahalt&state=open&per_page=1"):
        return "halted"
    runs = sync_runs(get, repo, now)
    if full_due(runs, now):
        post(f"repos/{repo}/actions/workflows/{WORKFLOW}/dispatches", "POST", {"ref": "main", "inputs": {"mode": "daily"}})
        return "daily"
    if any(r["status"] in WAITING for r in runs):
        return "queued"
    finished = [r for r in runs if r["status"] == "completed" and r.get("conclusion") != "cancelled"]
    last = max(finished, key=started_at, default=None)
    if last and last.get("conclusion") != "success" and now - started_at(last) < BACKOFF:
        return "backing off"
    changed, _ = changes(get, repo, since(runs, now, running=True))
    if not changed:
        return "no change"
    post(f"repos/{repo}/actions/workflows/{WORKFLOW}/dispatches", "POST", {"ref": "main", "inputs": {"mode": "update"}})
    return "update"


def main():
    now = datetime.now(timezone.utc).replace(microsecond=0)
    try:
        print("Project sync:", notify(os.environ["GH_REPO"], now, api, write_json,
                                      os.environ.get("FACTORY_PROJECT_SYNC") == "on"))
    except (RuntimeError, OSError, KeyError, TypeError, ValueError):
        # The next eligible wake asks again; the controller run stays green.
        print("::warning::Project sync dispatch skipped.")


if __name__ == "__main__":
    main()
