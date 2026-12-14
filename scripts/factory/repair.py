"""Reconcile live PR state. Bot handles stops; owner credential only posts repair requests."""

from datetime import datetime, timedelta, timezone
import json
import os
import re
import sys
from urllib.parse import urlencode

from . import guardrail_report, parking
from .watchdog import api, api_pages, timestamp, write_json

SHA = re.compile(r"[a-f0-9]{40}")
FAILED = {"failure", "timed_out", "action_required"}


def positive(n):
    if type(n) is not int or n <= 0:
        raise ValueError("Invalid GitHub number")
    return n


def runner_clear(root):
    # Require a measured protected-main simulator pass. Three possibly failed PRs since
    # that pass pause nudges, even across reruns and moved heads. No log downloads or reruns.
    recent = api(root + "/actions/workflows/ci.yml/runs?branch=main&event=push&status=completed&per_page=5")
    for r in recent["workflow_runs"]:
        if (r["event"] != "push" or r["head_branch"] != "main" or r["head_repository"]["full_name"] != root[6:]
                or r["path"] != ".github/workflows/ci.yml" or not SHA.fullmatch(r["head_sha"])):
            continue
        jobs = api(f"{root}/actions/runs/{positive(r['id'])}/attempts/{positive(r['run_attempt'])}/jobs?per_page=100")
        if jobs["total_count"] != len(jobs["jobs"]):
            return False
        ios = [j for j in jobs["jobs"] if j["name"] == "ci-ios"]
        if (len(ios) == 1 and ios[0]["head_sha"] == r["head_sha"] and ios[0]["run_id"] == r["id"]
                and ios[0]["conclusion"] == "success" and any(
                    s["name"] == "Build and test simulator" and s["conclusion"] == "success" for s in ios[0]["steps"])):
            passed = timestamp(ios[0]["completed_at"])
            break
    else:
        return False
    # GitHub allows reruns for 30 days. Include older starts whose attempts could
    # have overlapped the checkpoint. Oversized or incomplete histories never authorize a nudge.
    params = urlencode({"event": "pull_request", "created": ">=" + (passed - timedelta(days=32)).date().isoformat(),
                        "per_page": 100})
    suspects = set()
    count = 0
    for page in api_pages(f"{root}/actions/workflows/ci.yml/runs?{params}"):
        for r in page["workflow_runs"]:
            count += 1
            if (r["head_repository"] or {}).get("full_name") != root[6:] or timestamp(r["updated_at"]) < passed:
                continue
            if r["conclusion"] in FAILED or r["run_attempt"] > 1:
                links = r["pull_requests"]
                suspects.update([positive(p["number"]) for p in links] or [-positive(r["id"])])
                if len(suspects) >= 3:
                    return False
    return count == page["total_count"]


def inspect(rows, operation):
    for row in rows:
        try:
            operation(row)
        except (KeyError, ValueError, TypeError, RuntimeError, OSError):
            number = row.get("number") if isinstance(row, dict) else None
            item = f"#{number}" if type(number) is int and number > 0 else "item"
            print(f"::warning::Skipping unverifiable {item}.")


def main(mode):
    if os.environ.get("GITHUB_REF") != "refs/heads/main" or os.environ.get("GITHUB_RUN_ATTEMPT") != "1":
        raise ValueError("Untrusted controller invocation")
    repo = os.environ["GITHUB_REPOSITORY"]
    root = f"repos/{repo}"
    allowed = json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"])
    if not isinstance(allowed, list) or not all(isinstance(s, str) and s for s in allowed):
        raise ValueError("Invalid factory author allowlist")
    if mode == "plan":
        from . import planner_recovery
        def replan(issue):
            entry = planner_recovery.reconcile(repo, issue, datetime.now(timezone.utc), frozenset(allowed), api, write_json)
            if entry:
                print(f"::warning::Planner requires review on #{positive(issue['number'])}.")
        inspect(api(root + "/issues?state=open&per_page=100", paginate=True), replan)
        return
    if mode != "stop":
        raise ValueError("Invalid controller mode")
    def request(method, path, body=None):
        return api(f"{root}/{path}") if method == "GET" else write_json(f"{root}/{path}", method, body)
    if os.environ.get("GITHUB_EVENT_NAME") in {"schedule", "workflow_dispatch", "issues"}:
        inspect(api(root + "/issues?state=open&labels=factory%3Aparked&per_page=100", paginate=True),
                lambda issue: parking.resume(repo, issue, {s.casefold() for s in allowed}))
    checked = []
    def stop(pr):
        if guardrail_report.eligible(pr, repo, allowed):
            guardrail_report.reconcile_red(request, pr, repo, allowed)
            n, head = positive(pr["number"]), pr["head"]["sha"]
            if SHA.fullmatch(head):
                checked.append([n, head])
    inspect(api(root + "/pulls?state=open&base=main&per_page=100", paginate=True), stop)
    if checked and os.environ.get("CHECK_REPAIR_HEALTH") == "true" and runner_clear(root):
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
            print("checked=" + json.dumps(checked, separators=(",", ":")), file=output)


if __name__ == "__main__":
    main(sys.argv[1])
