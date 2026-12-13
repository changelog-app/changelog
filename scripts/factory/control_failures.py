"""Read consecutive matching failures in protected factory runs. Never file issues."""

from .tick import number, parse_time


WATCHDOG = ("watchdog", "merge / enable", "nudge")
JOBS = {
    "assign": ("models", "assign"),
    "auto-merge": ("relay", "enable"),
    "canary": ("hashes", "probe"),
    "dashboard": ("budget", "build", "deploy", "wake"),
    "decisions": ("remind",),
    "dependabot": ("triage",),
    "planner.lock": ("activation", "agent", "conclusion", "deduplicate", "detection",
                     "pre_activation", "route", "safe_outputs"),
    "retro": ("weekly",),
    "trusted-checks": ("evaluate", "publish"),
    "watchdog": WATCHDOG,
    "tick": ("inventory", "restart", "budget", "assign / models", "assign / assign", "decisions / remind",
             "dependabot / triage", "retro / weekly", *("watchdog / " + j for j in WATCHDOG)),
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
    """Bound polling even when many coalesced ticks were cancelled before starting."""
    path = f"actions/workflows/factory-{workflow}.yml/runs?branch=main&status=completed&per_page=50"
    latest = {}
    for run in api.call(path)["workflow_runs"]:
        if (trusted(run, api.repo, workflow) and run["status"] == "completed"
                and run["conclusion"] not in {"cancelled", "skipped"}):
            latest.setdefault(number(run["id"]), run)
        if len(latest) == 2:
            newer, older = latest.values()
            if parse_time(newer["updated_at"]) >= since:
                return older, newer
            break
    return ()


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


def signals(api, since):
    observed = {}
    for workflow in JOBS:
        runs = history(api, workflow, since)
        if runs and all(r["conclusion"] in TERMINAL_ERRORS | {"failure"} for r in runs):
            older, newer = runs
            previous = failures(api, workflow, older)
            for name, code in failures(api, workflow, newer).items():
                if previous.get(name) == code:
                    observed[workflow, name, code] = number(newer["id"])
    return observed
