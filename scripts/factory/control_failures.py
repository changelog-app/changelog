"""File unblockers for consecutive matching failures in protected factory runs."""

from datetime import timedelta
import os
import sys

from .tick import API, number, parse_time
from .watchdog import BOT_ID


WATCHDOG = ("watchdog", "prepare / enable", "elect", "arm / enable", "record",
            "update_behind", "release_unused", "nudge")
JOBS = {
    "assign": ("models", "assign"),
    "auto-merge": ("relay", "enable"),
    "canary": ("hashes", "probe"),
    "command-acks": ("acknowledge",),
    "dashboard": ("build", "deploy"),
    "decisions": ("remind",),
    "dependabot": ("triage",),
    "guardrail-report": ("report",),
    "owner-setup": ("update",),
    "planner.lock": ("activation", "agent", "conclusion", "deduplicate", "detection",
                     "pre_activation", "route", "safe_outputs"),
    "retro": ("metrics",),
    "slot-signal": ("signal",),
    "trusted-checks": ("evaluate", "publish"),
    "watchdog": WATCHDOG,
    "tick": ("inventory", "restart", "assign / models", "assign / assign", "decisions / remind",
             "dependabot / triage", "retro / metrics", *("watchdog / " + j for j in WATCHDOG)),
}
EVENTS = {"push", "workflow_dispatch", "workflow_run", "schedule", "issues", "issue_comment"}
TERMINAL_ERRORS = {"timed_out", "action_required", "startup_failure"}
# Exact runner diagnostics only. Never copy or hash log lines, annotations, or headers.
EXIT_CODES = {f"Process completed with exit code {n}.": f"exit-{n}" for n in range(1, 256)}


def trusted(run, repo, workflow):
    return (run["path"] == f".github/workflows/factory-{workflow}.yml"
            and run["head_branch"] == "main" and run["event"] in EVENTS
            and (run["head_repository"] or {}).get("full_name") == repo)


def history(api, workflow, since):
    """Include the run before the last daily poll, even for rarely executed jobs."""
    seen = set()
    page = 1
    result = []
    while True:
        # Without search filters the Actions API can page past 1,000 results.
        path = f"actions/workflows/factory-{workflow}.yml/runs?per_page=100&page={page}"
        runs = api.call(path)["workflow_runs"]
        for run in runs:
            if not trusted(run, api.repo, workflow) or number(run["id"]) in seen:
                continue
            seen.add(run["id"])
            result.append(run)
            if (parse_time(run["created_at"]) < since and run["status"] == "completed"
                    and parse_time(run["updated_at"]) < since):
                return result[::-1]
        if len(runs) < 100:
            return result[::-1]
        page += 1


def failures(api, workflow, run):
    failed = {}
    run_id = number(run["id"])
    attempt = number(run["run_attempt"])
    path = f"actions/runs/{run_id}/attempts/{attempt}/jobs"
    page = 1
    while True:
        jobs = api.call(f"{path}?per_page=100&page={page}")["jobs"]
        for job in jobs:
            name, code = job["name"], job["conclusion"]
            if (name not in JOBS[workflow] or job["run_id"] != run_id or job["status"] != "completed"
                    or job["head_sha"] != run["head_sha"]):
                continue
            if code in TERMINAL_ERRORS:
                failed[name] = code
            elif code == "failure":
                steps = [number(s["number"]) for s in job["steps"] if s["conclusion"] == "failure"]
                if len(steps) != 1:
                    continue
                codes = {EXIT_CODES[a["message"]] for a in api.pages(
                    f"check-runs/{number(job['id'])}/annotations")
                    if a["annotation_level"] == "failure" and a["message"] in EXIT_CODES}
                if len(codes) == 1:
                    failed[name] = f"step-{steps[0]}-{codes.pop()}"
        if len(jobs) < 100:
            return failed
        page += 1


def incidents(api, workflow, runs):
    """Compare adjacent distinct runs, never count two attempts of one run."""
    previous, previous_failures = None, None
    for run in runs:
        if run["status"] != "completed" or run["conclusion"] not in TERMINAL_ERRORS | {"failure", "cancelled"}:
            previous, previous_failures = None, None
            continue
        if previous is not None:
            if previous_failures is None:
                previous_failures = failures(api, workflow, previous)
            current = failures(api, workflow, run)
            for name, code in current.items():
                if previous_failures.get(name) == code:
                    yield name, code, previous, run
            previous_failures = current
        previous = run


def reconcile(api):
    path = "actions/workflows/factory-watchdog.yml/runs?event=schedule&branch=main&status=success&per_page=1"
    prior = api.call(path)["workflow_runs"]
    # First deployment: inspect the preceding day. After a missed/failed poll, catch up.
    since = api.now - timedelta(days=1)
    if prior and trusted(prior[0], api.repo, "watchdog"):
        since = min(since, parse_time(prior[0]["created_at"]))

    known = None
    for workflow in JOBS:
        for name, code, older, newer in incidents(api, workflow, history(api, workflow, since)):
            if known is None:
                known = {(issue["body"] or "").split("\n", 1)[0] for issue in api.pages(
                    "issues", state="all", creator="github-actions[bot]")
                    if "pull_request" not in issue and issue["user"]["id"] == BOT_ID}
            marker = f"<!-- factory-control-failure:v1:{workflow}:{name}:{code} -->"
            if marker in known:
                continue
            title = f"Factory {workflow}: {name} failed twice ({code})"
            links = [f"https://github.com/{api.repo}/actions/runs/{number(r['id'])}/attempts/{number(r['run_attempt'])}"
                     for r in (older, newer)]
            api.call("issues", "POST", {"title": title, "labels": ["bug", "factory:unblocker"],
                     "body": f"{marker}\nTwo consecutive main runs reported `{code}` for `{name}`.\n\n"
                             f"- {links[0]}\n- {links[1]}"})
            known.add(marker)


if __name__ == "__main__":
    try:
        if os.environ["GITHUB_REF"] != "refs/heads/main":
            raise ValueError("untrusted ref")
        reconcile(API(os.environ["GH_REPO"]))
    except Exception:
        sys.exit("Control-plane failure inventory incomplete.")
