"""Hourly fallback for the Project sync (ADR 0021): Actions cron for `factory-project.yml` rarely fires, so an
eligible controller wake (autonomy job, never a push) dispatches it when it is overdue.

Bounded on every wake: only when the sync is enabled, no `factory:halt` is open, no sync run is queued or running,
and the newest sync run of any trigger and outcome started at least GAP ago. A failed sync is therefore retried at
most once per GAP. At most one dispatch per wake; no state of its own."""

from datetime import timedelta

from .watchdog import timestamp

WORKFLOW = "factory-project.yml"
GAP = timedelta(minutes=55)


def due(runs, now):
    """Pure check over the newest sync runs (any event): nothing in flight and the latest one GAP old."""
    if any(run["status"] != "completed" for run in runs):
        return False
    latest = max((timestamp(run["created_at"]) for run in runs), default=None)
    return latest is None or now - latest >= GAP


def dispatch(repo, now, api, write_json, enabled):
    """Dispatch the sync on main when due; returns the dispatch time or None."""
    if not enabled:
        return None
    root = f"repos/{repo}"
    if api(f"{root}/issues?labels=factory%3Ahalt&state=open&per_page=1"):
        return None
    if not due(api(f"{root}/actions/workflows/{WORKFLOW}/runs?per_page=20")["workflow_runs"], now):
        return None
    write_json(f"{root}/actions/workflows/{WORKFLOW}/dispatches", "POST", {"ref": "main"})
    return now
