"""Count original human factory dispatches. Partial evidence never means zero."""

from datetime import timedelta, timezone
from urllib.parse import urlencode

from .watchdog import BOT_ID, api


def recent_human_dispatches(repo, end):
    end = end.astimezone(timezone.utc).replace(microsecond=0)
    fmt = "%Y-%m-%dT%H:%M:%SZ"
    query = urlencode({"created": f"{end-timedelta(hours=72):{fmt}}..{end-timedelta(seconds=1):{fmt}}",
                       "event": "workflow_dispatch", "per_page": 100})
    try:
        seen, humans = set(), 0
        for page in range(1, 11):
            batch = api(f"repos/{repo}/actions/runs?{query}&page={page}")
            total = batch["total_count"]
            if type(total) is not int or not 0 <= total <= 1000:
                return None
            for row in batch["workflow_runs"]:
                if row["event"] != "workflow_dispatch" or row["id"] in seen:
                    return None
                seen.add(row["id"])
                if row["path"].startswith(".github/workflows/factory-"):
                    actor = row["actor"]
                    if actor["type"] == "User" and type(actor["id"]) is int and actor["id"] > 0:
                        humans += 1
                    elif (actor["type"], actor["id"]) != ("Bot", BOT_ID):
                        return None
            if len(seen) == total:
                return humans
            if len(batch["workflow_runs"]) != 100:
                return None
    except (OSError, KeyError, TypeError, RuntimeError, ValueError):
        return None
