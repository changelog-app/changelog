"""Serialized controller observations. Only GitHub-authored timestamps measure recovery."""

from datetime import datetime, timedelta, timezone
import os
import re
import sys

from . import health_cards
from .watchdog import BOT_ID, api, timestamp, write_json


EVENTS = {"issues", "issue_comment", "pull_request", "workflow_run"}
DRILL = re.compile(r"<!-- factory-drill:v1:(\d{4}-W\d\d):(armed|skipped|automatic|manual):([1-9]\d*) -->")
RESULT = "<!-- factory-autonomy:v1 -->"


def comments(repo, n, since=None):
    source = f"repos/{repo}/issues/{n}"
    window = since.strftime("&since=%Y-%m-%dT00:00:00Z") if since else ""
    return [c for c in api(f"{source}/comments?per_page=100{window}", paginate=True)
            if c["user"]["id"] == BOT_ID and c["issue_url"] == f"https://api.github.com/{source}"
            and c["created_at"] == c["updated_at"]]


def post(repo, n, body):
    write_json(f"repos/{repo}/issues/{n}/comments", "POST", {"body": body})


def history(repo, rows, week):
    states = []
    for c in rows:
        body = c["body"]
        if f"<!-- factory-drill:v1:{week}:" not in body:
            continue
        marker = body.splitlines()[-1]
        m = DRILL.fullmatch(marker)
        if not m or body != drill_body(repo, *m.groups()) or m[1] != week:
            raise ValueError("Invalid drill receipt")
        states.append((m[2], m[3], timestamp(c["created_at"])))
    phases = [s[0] for s in states]
    if (phases not in ([], ["armed"], ["armed", "skipped"],
                       ["armed", "skipped", "automatic"], ["armed", "skipped", "manual"])
            or len({s[1] for s in states}) != len(states)
            or [s[2] for s in states] != sorted(s[2] for s in states)):
        raise ValueError("Ambiguous drill history")
    return states


def drill_body(repo, week, phase, run):
    return (f"Missed-wake drill {week}: {phase}. [Controller run](https://github.com/{repo}/actions/runs/{run})."
            f"\n\n<!-- factory-drill:v1:{week}:{phase}:{run} -->")


def drill(repo, now, run, event, *, resumed=False):
    week = now.strftime("%G-W%V")
    try:
        rows = comments(repo, 84, now - timedelta(weeks=2))
        states = history(repo, rows, week)
        if not states:
            previous = (now - timedelta(weeks=1)).strftime("%G-W%V")
            pending = history(repo, rows, previous)
            if len(pending) == 2:
                week, states = previous, pending
    except (OSError, KeyError, TypeError, ValueError, RuntimeError):
        # Unreadable observations must not suppress a live reconciliation.
        print("::warning::Weekly drill history unavailable.")
        return ""
    if not re.fullmatch(r"[1-9]\d*", run):
        raise ValueError("Invalid run ID")
    if not resumed and not states and event == "schedule":
        phase = "armed"
    elif not resumed and len(states) == 1 and event in EVENTS:
        phase = "skipped"
    elif len(states) == 2 and run != states[-1][1]:
        if not resumed and event == "workflow_dispatch":
            phase = "manual"
        elif resumed and event == "schedule":
            phase = "automatic"
        else:
            return "recover" if event == "schedule" else ""
    else:
        return ""
    try:
        post(repo, 84, drill_body(repo, week, phase, run))
    except (OSError, RuntimeError):
        # A lost POST response is ambiguous. Never retry it or suppress this run.
        # Historical verification also requires the wake job to have been skipped.
        print("::warning::Could not confirm weekly drill receipt.")
        return ""
    return phase


def drill_result(repo, now, rows):
    states = history(repo, rows, now.strftime("%G-W%V"))
    if len(states) == 2 and now - states[-1][2] > timedelta(minutes=30):
        run = states[-1][1]
        return False, f"no recovery within 30 minutes of [skipped run](https://github.com/{repo}/actions/runs/{run})"
    if len(states) < 3:
        previous = history(repo, rows, (now - timedelta(weeks=1)).strftime("%G-W%V"))
        if len(previous) == 3 and now - previous[-1][2] <= timedelta(weeks=1):
            states = previous
    if len(states) != 3:
        return False, "awaiting weekly recovery evidence"
    phase, run, end = states[-1]
    _, skipped, start = states[-2]
    seconds = int((end - start).total_seconds())
    eligible = phase == "automatic" and 0 <= seconds <= 1800 and end <= now
    verified = eligible and all(observed(repo, *state) for state in states)
    return verified, (
        f"[skipped run](https://github.com/{repo}/actions/runs/{skipped}), "
        f"[{phase} recovery](https://github.com/{repo}/actions/runs/{run}), {seconds}s"
        + (" (unverified)" if eligible and not verified else ""))


def observed(repo, phase, run, when):
    root = f"repos/{repo}/actions/runs/{run}"
    r = api(root)
    events = EVENTS if phase == "skipped" else {"schedule"}
    if not (r["id"] == int(run) and r["head_branch"] == "main" and r["head_repository"]["full_name"] == repo
            and r["run_attempt"] == 1 and r["event"] in events and r["path"] == ".github/workflows/factory-controller.yml"):
        return False
    response = api(root + "/attempts/1/jobs?per_page=100")
    jobs = {j["name"]: j for j in response["jobs"]}
    if len(jobs) != response["total_count"] or (phase == "skipped" and jobs["wake"]["conclusion"] != "skipped"):
        return False
    job = jobs["stop" if phase == "automatic" else "signal"]
    step = "Record missed-wake recovery" if phase == "automatic" else "Observe missed-wake signal"
    return any(s["name"] == step and s["conclusion"] == "success"
               and timestamp(s["started_at"]) <= when <= timestamp(s["completed_at"]) for s in job["steps"])


def report(repo, now):
    from .canary_evidence import daily_results
    from .metrics import recent_interventions
    from .retro import controls, live_status

    live_status(repo)
    if not controls(repo, 147):
        return
    rows = comments(repo, 84)
    errors = (OSError, KeyError, TypeError, ValueError, RuntimeError)
    try:
        days_ok, days = daily_results(repo, now)
    except errors:
        days_ok, days = False, "unverified"
    try:
        drill_ok, recovery = drill_result(repo, now, rows)
    except errors:
        drill_ok, recovery = False, "unverified"
    try:
        count = recent_interventions(repo, now)
    except errors:
        count = None
    publish(repo, now, rows, days_ok, days, drill_ok, recovery, count)


def publish(repo, now, rows, days_ok, days, drill_ok, recovery, count):
    passed = days_ok and drill_ok and type(count) is int and count == 0
    verdict = "PASS" if passed else "FAIL"
    body = (f"{RESULT}\nAutonomy gate: {verdict} ({now.date()} UTC).\n\n{days}\n\nWeekly drill: {recovery}."
            f"\n\nInterventions in the preceding 72 hours: {count if type(count) is int else 'unknown'}.")
    for n, receipts in ((84, rows), (147, comments(repo, 147))):
        results = [c for c in receipts if c["body"].startswith(RESULT + "\n")]
        if not results or results[-1]["body"] != body:
            post(repo, n, body)
    if not passed:
        last_pass = max((c["id"] for c in rows if c["body"].startswith(RESULT + "\nAutonomy gate: PASS (")), default=0)
        health_cards.autonomy_failure(repo, last_pass)


def main(mode):
    if os.environ["GITHUB_REF"] != "refs/heads/main" or os.environ["GITHUB_RUN_ATTEMPT"] != "1":
        raise ValueError("Untrusted controller invocation")
    repo, now = os.environ["GITHUB_REPOSITORY"], datetime.now(timezone.utc)
    if mode == "report":
        report(repo, now)
    elif mode == "canary":
        from .canary import ensure_canary
        ensure_canary(repo, now.date())
    elif mode in {"signal", "resumed"}:
        action = drill(repo, now, os.environ["GITHUB_RUN_ID"], os.environ["GITHUB_EVENT_NAME"],
                       resumed=mode == "resumed")
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
            print(f"drill={action}", file=output)
    else:
        raise ValueError("Unknown observation")


if __name__ == "__main__":
    main(sys.argv[1])
