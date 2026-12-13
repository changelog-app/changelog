"""Read-only capability checks. No redirects, inference, artifacts, logs or raw diagnostics."""

import http.client
import json
import os
import sys
from datetime import datetime, timedelta, timezone
from urllib.parse import urlencode


def get(host, path, token):
    if not token:
        raise ValueError()
    connection = http.client.HTTPSConnection(host, timeout=15)
    try:
        scheme = "token " if host == "api.business.githubcopilot.com" else "Bearer "
        connection.request("GET", path, headers={"Authorization": scheme + token,
                                                 "User-Agent": "factory-capability", "Accept": "application/json"})
        response = connection.getresponse()
        if response.status != 200:
            raise ValueError()
        raw = response.read(2**20 + 1)
        if len(raw) > 2**20:
            raise ValueError()
        return json.loads(raw)
    finally:
        connection.close()


def copilot():
    models = get("api.business.githubcopilot.com", "/models", os.environ["COPILOT_GITHUB_TOKEN"])
    return "healthy" if isinstance(models.get("data"), list) and any(
        isinstance(m, dict) and isinstance(m.get("id"), str) and m["id"] for m in models["data"]
    ) else "failed"


def credit_result(rows):
    """Inspect GitHub-owned step conclusions, never the planner's log or artifact."""
    jobs = {j["name"]: j for j in rows}
    if len(jobs) != len(rows):
        return "unknown"
    activation = jobs["activation"]
    if activation["conclusion"] == "skipped":
        return None  # An issue label event rejected before admission is not a guardrail observation.
    markers = {"Confirm under-budget planner admission": "healthy",
               "Confirm blocked planner admission": "blocked",
               "Confirm unavailable planner credit guardrail": "failed"}
    results = [markers[s["name"]] for s in activation.get("steps", [])
               if s["name"] in markers and s["conclusion"] == "success"]
    return results[0] if len(results) == 1 else "unknown"


def credits(now):
    repo = os.environ["GITHUB_REPOSITORY"]
    root = f"/repos/{repo}/actions/"
    path = ".github/workflows/factory-planner.lock.yml"
    params = urlencode({"event": "issues", "branch": "main", "created": ">=" + (now - timedelta(days=1)).isoformat(),
                        "per_page": 20})
    token = os.environ["GH_TOKEN"]
    runs = get("api.github.com", root + "workflows/factory-planner.lock.yml/runs?" + params, token)
    for run in runs["workflow_runs"]:
        if (run["path"] != path or run["head_repository"]["full_name"] != repo or run["head_branch"] != "main" or
                run["event"] != "issues" or type(run["id"]) is not int or type(run["run_attempt"]) is not int or
                min(run["id"], run["run_attempt"]) < 1):
            return "unknown"
        data = get("api.github.com", root + f"runs/{run['id']}/attempts/{run['run_attempt']}/jobs?per_page=100", token)
        if data["total_count"] != len(data["jobs"]):
            return "unknown"
        result = credit_result(data["jobs"])
        if result is not None:
            return result
    return "unknown"  # No recent admitted run. Do not start a billable planner as a health check.


def check_credentials(api):
    """Read only named steps from the protected daily credential probe's current attempt."""
    from .control_failures import trusted
    from .tick import number, parse_time

    names = {"Request checks token": "Checks App", "Check Copilot authentication without inference": "Copilot token"}
    results = dict.fromkeys(names.values(), "unknown")
    runs = api.call("actions/workflows/factory-trusted-checks.yml/runs?"
                    "event=schedule&branch=main&status=completed&per_page=1")["workflow_runs"]
    if not runs:
        return results
    run = runs[0]
    if (not trusted(run, api.repo, "trusted-checks") or run["event"] != "schedule" or run["status"] != "completed"
            or not timedelta(0) <= api.now - parse_time(run["created_at"]) <= timedelta(hours=36)):
        return results
    run_id, attempt = number(run["id"]), number(run["run_attempt"])
    data = api.call(f"actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100")
    jobs = [job for job in data["jobs"] if job["name"] == "publish" and job["run_id"] == run_id
            and job["head_sha"] == run["head_sha"] and job["status"] == "completed"]
    if data["total_count"] == len(data["jobs"]) and len(jobs) == 1:
        for name, title in names.items():
            observed = [s["conclusion"] for s in jobs[0]["steps"] if s["name"] == name]
            if observed in (["success"], ["failure"]):
                results[title] = "healthy" if observed == ["success"] else "failed"
    return results


def main(args):
    if args not in (["copilot"], ["credits"]):
        return 2
    try:
        result = copilot() if args == ["copilot"] else credits(datetime.now(timezone.utc))
    except (OSError, http.client.HTTPException, ValueError, KeyError, TypeError, AttributeError):
        result = "failed" if args == ["copilot"] else "unknown"
    print("status=" + result)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
