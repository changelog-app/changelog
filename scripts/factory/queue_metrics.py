"""Numeric metrics for the Copilot merge cohort."""

import argparse
from datetime import date, datetime, time, timedelta, timezone
import json
import math
import os
import re
from statistics import mean
from urllib.parse import urlencode

from .metrics import IncompleteSweep, ITEM_ERRORS
from .watchdog import COPILOT_ID, REQUIRED_CHECKS, api, run, timestamp


def items(path, key):
    pages = json.loads(run("api", "--paginate", "--slurp", path))
    return [row for page in pages for row in page[key]]


def copilot(pull, repo):
    head = pull["head"]
    return (pull["user"]["id"] == COPILOT_ID or
            any(user["id"] == COPILOT_ID for user in pull["assignees"]) or
            (head["ref"].startswith("copilot/") and
             (head["repo"] or {}).get("full_name") == repo))


def first_green(checks, contexts, opened, merged):
    events = []
    for check in checks:
        name = check["name"]
        if name not in contexts or not any(
            app in (None, -1, check["app"]["id"]) for app in contexts[name]
        ):
            continue
        if not check["started_at"]:
            return None
        started = timestamp(check["started_at"])
        if not opened <= started <= merged:
            continue
        events.append((started, check["id"], name, False))
        if check["completed_at"] and timestamp(check["completed_at"]) <= merged:
            events.append((timestamp(check["completed_at"]), check["id"], name,
                           check["conclusion"] == "success"))
    latest, green = {}, set()
    for when, identifier, name, success in sorted(events):
        if identifier < latest.get(name, 0):
            continue
        latest[name] = identifier
        if success:
            green.add(name)
        else:
            green.discard(name)
        if green == contexts.keys():
            return when
    return None


def rechecks(path, pull, opened, merged):
    head = pull["head"]
    if head["repo"] is None:
        return None
    query = urlencode({"branch": head["ref"], "event": "pull_request", "per_page": 100,
                       "created": f"{opened.isoformat()}..{merged.isoformat()}"})
    extra = 0
    for workflow in ("ci.yml", "ci-ios.yml"):
        attempts = set()
        for row in items(f"{path}/actions/workflows/{workflow}/runs?{query}", "workflow_runs"):
            if ((row["head_repository"] or {}).get("full_name") != head["repo"]["full_name"] or
                    (row["pull_requests"] and not any(p["number"] == pull["number"] for p in row["pull_requests"]))):
                continue
            if not opened <= timestamp(row["created_at"]) <= merged:
                continue
            attempts.add((row["id"], 1))
            for attempt in range(2, row["run_attempt"] + 1):
                attempt_data = api(f"{path}/actions/runs/{row['id']}/attempts/{attempt}")
                if not attempt_data["run_started_at"]:
                    return None
                if timestamp(attempt_data["run_started_at"]) <= merged:
                    attempts.add((row["id"], attempt))
        if not attempts:
            return None
        extra += len(attempts) - 1
    return extra


def collect(repo, since, until):
    """Count merges on main in [since, until); missing samples are not zeros."""
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repo) or set(repo.split("/")) & {".", ".."}:
        raise ValueError("invalid repository")
    path = f"repos/{repo}"
    contexts = {}
    for rule in api(f"{path}/rules/branches/main", paginate=True):
        if rule["type"] == "required_status_checks":
            for check in rule["parameters"]["required_status_checks"]:
                contexts.setdefault(check["context"], set()).add(check.get("integration_id"))
    delays, repeats = [], []
    cohort = 0
    skipped = set()
    for pull in api(f"{path}/pulls?state=closed&base=main&per_page=100", paginate=True):
        try:
            if not pull["merged_at"]:
                continue
            merged = timestamp(pull["merged_at"])
            if not since <= merged < until or not copilot(pull, repo):
                continue
            cohort += 1
            opened = timestamp(pull["created_at"])
            repeat = rechecks(path, pull, opened, merged)
            if repeat is not None:
                repeats.append(repeat)
            sha = pull["head"]["sha"]
            if REQUIRED_CHECKS <= contexts.keys() and re.fullmatch(r"[0-9a-f]{40}", sha):
                checks = items(f"{path}/commits/{sha}/check-runs?filter=all&per_page=100", "check_runs")
                green = first_green(checks, contexts, opened, merged)
                if green is not None:
                    delays.append((merged - green).total_seconds() / 60)
        except ITEM_ERRORS:
            number = pull.get("number") if isinstance(pull, dict) else None
            skipped.add(str(number) if type(number) is int and 0 < number < 10**15 else "retro")
    if skipped:
        raise IncompleteSweep(skipped)
    return {
        "merged_prs": cohort,
        "rechecks_per_merge": round(mean(repeats), 2) if repeats else None,
        "recheck_samples": len(repeats),
        "green_to_merge_p95_min": round(sorted(delays)[math.ceil(0.95 * len(delays)) - 1], 2) if delays else None,
        "green_to_merge_samples": len(delays),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--days", type=int, default=7)
    parser.add_argument("--until", type=date.fromisoformat, default=datetime.now(timezone.utc).date(),
                        help="Exclusive UTC date, defaults to today")
    args = parser.parse_args()
    if args.days < 1:
        parser.error("--days must be positive")
    until = datetime.combine(args.until, time.min, timezone.utc)
    print(json.dumps(collect(os.environ["GH_REPO"], until - timedelta(days=args.days), until), sort_keys=True))


if __name__ == "__main__":
    main()
