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
