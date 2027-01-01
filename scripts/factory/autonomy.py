"""Weekly missed-wake drill, red-main fix ideas, Swift scan notices, nightly dispatch (#153).

Owner 2026-12-23: daily docs canary, weekly iOS canary and the #84 autonomy gate retired (the gate never passed: the
coordinator writes as the owner). Real ideas are the proof; stall notes and red-main ideas catch regressions."""

from collections import Counter
from datetime import datetime, timedelta, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import quote

from .canary import APP_LOGIN, CODEQL, JOBS, RED, UNBLOCKER, main_red, red_body, red_title
from . import guardrail_report, parts
from .. import ci_flow, ci_paths
from .owner_identity import is_owner
from .watchdog import BOT_ID, LOG, GitHubOperationError, api, read, timestamp, write_json

# Owner 2026-12-22: #147 Factory status retired; lines go to the bot log (LOG, #84). The owner's daily heartbeat
# Automation still edits its comment on closed #147 (owner decision 2026-12-13, option A): wake only.
HEARTBEAT_ISSUE = 147
# Owner decision 2026-12-13: daily owner Copilot Automation edits this comment on #147 as the backup wake.
HEARTBEAT = "<!-- factory-heartbeat:v1 -->"
DRILL = re.compile(r"<!-- factory-drill:v1:(\d{4}-W\d\d):(armed|skipped|recovered)(?::(\d+):([a-z_]+))? -->\Z")
ERRORS = (OSError, KeyError, TypeError, ValueError, RuntimeError, IndexError, subprocess.SubprocessError)
SHA, CI = r"[a-f0-9]{40}", ".github/workflows/ci.yml"


def stamp(when):
    return when.strftime("%Y-%m-%dT%H:%M:%SZ")


def week(now):
    return "%d-W%02d" % now.isocalendar()[:2]


def bot_comments(repo, n):
    return [c for c in api(f"repos/{repo}/issues/{n}/comments?per_page=100", paginate=True)
            if c["user"]["id"] == BOT_ID and c["created_at"] == c["updated_at"]]


def post(repo, n, text):
    write_json(f"repos/{repo}/issues/{n}/comments", "POST", {"body": text})


def app_write(method, path, payload):
    env = os.environ | {"GH_TOKEN": os.environ["CANARY_TOKEN"]}
    result = subprocess.run(["gh", "api", "--method", method, path, "--input", "-"], env=env, timeout=60,
                            input=json.dumps(payload), capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError("Canary write failed")
    return json.loads(result.stdout)


FINDINGS_STEP, SCANS = "Fail on Swift findings", 7
NOTICE = re.compile(r"<!-- factory-swift-finding:v1:([a-f0-9]{16}):([1-9]\d{0,15}) -->\Z")


def flagged(root, job):
    """(file and message of each finding a red scan names, whether that is all of them). GitHub annotates ten errors of a step; the
    job's log has the rest, without the file: one that moves past the tenth may get a second line."""
    said = [(note.get("path"), note.get("message")) for note in api(f"{root}/check-runs/{job['id']}/annotations?per_page=100")
            if note.get("annotation_level") == "failure" and note.get("path") != ".github"]  # There: the exit code.
    if len(said) >= 10:
        try:
            log = Counter(re.findall(r"(?m)##\[error\](swift/.*?)\s*$", read(
                "--allow-escape-sequences", f"{root}/actions/jobs/{int(job['id'])}/logs")))
            said += [("", text) for text in sorted((log - Counter(text for _, text in said)).elements())]
        except ERRORS:
            return said, False
    return said or [("", "")], bool(said)


def scans(root):
    """[(nightly CI run, {finding}, all read)] of the last SCANS Swift scans that gave a result, oldest first: a night that
    didn't get that far says nothing, a re-run doesn't hide the attempt before it. A finding = hash of its file and message, and
    which of several alike it is; a red scan nobody can read is one too, and no proof that another is gone.
    One page of runs: about 8 days when the full suite runs every 2 h."""
    found = []
    for run in api(f"{root}/actions/workflows/ci.yml/runs?branch=main&event=workflow_dispatch&status=completed"
                   "&per_page=100")["workflow_runs"]:
        if (run["path"], run["head_branch"]) != (CI, "main"):
            raise ValueError("Unexpected CI run")
        if len(found) == SCANS:
            break
        if run.get("display_title") == FULL_TITLE:  # Green or red, it scans nothing.
            continue
        if run.get("conclusion") == "success":  # No job read: every pass comes through here.
            found.append((run["id"], set(), True))
            continue
        jobs = api(f"{root}/actions/runs/{run['id']}/jobs?filter=all&per_page=100")["jobs"]
        for job in sorted((job for job in jobs if job["name"] == CODEQL), key=lambda job: job["id"], reverse=True):
            result = {step["name"]: step["conclusion"] for step in job["steps"]}.get(FINDINGS_STEP)
            if result in ("success", "failure"):
                said, whole = flagged(root, job) if result == "failure" else ([], True)
                found.append((run["id"], {hashlib.sha256(f"{said[:i].count(one)}\n{one}".encode()).hexdigest()[:16]
                                          for i, one in enumerate(said)}, whole))
                break
    return found[::-1]


def scan_notices(repo):
    """Owner 2026-12-29 (ADR 0010): a Swift finding on `main` opens no idea. One bot-log line per finding, with the run and never
    the finding's text; again only when a scan without it came between. Reads the last SCANS results, so a lost wake, a failed post
    or a newer run on top only delays the line to the next wake."""
    nights, posted = scans(f"repos/{repo}"), []
    if not any(keys for _, keys, _ in nights):
        return posted
    told = [(m[1], int(m[2])) for c in bot_comments(repo, LOG) if (m := NOTICE.search(c["body"]))]
    for i, (run, keys, _) in enumerate(nights):
        for key in sorted(keys):
            gone = max((before for before, had, whole in nights[:i] if whole and key not in had), default=0)
            if not any(known == key and at > gone for known, at in told):
                post(repo, LOG, f"The nightly Swift scan of `main` found a problem. No idea opens for it: rule, file and line are in "
                                f"[run {run}](https://github.com/{repo}/actions/runs/{run}).\n\n"
                                f"<!-- factory-swift-finding:v1:{key}:{run} -->")
                told.append((key, run))
                posted.append(run)
    return posted


DRAIN = Path(".github/factory/drain.json")


def drain():
    """Owner drain 2026-12-19: the QA tour pauses and the full suite runs every 12 h while `DRAIN` exists. Ends when no open
    idea is left but parked ones, or the coordinator says so: delete the file."""
    return json.loads(DRAIN.read_text()) if DRAIN.exists() else None


# The nightly `build` job's compile steps (ci.yml). A finding fails a later step; it gets a line, no idea (`scan_notices`).
CODEQL_COMPILE = ("Build unsigned iPhone app", "Package device IPA", "Verify unsigned device IPA",
                  "Build unsigned simulator app")


# The app didn't build: a Swift error, or a failed archive without one (a compiler crash leaves only the banner, #735). The
# archive is unsigned, so signing or an Apple account should never fail there; if one does, or export, upload or the Mac
# fails, the code isn't it.
SWIFT_ERROR, SIGNING = re.compile(r"\.swift:\d+:\d+: error: "), re.compile(
    r"error: .*(?:\bsign(?:ing|ed)?\b|provisioning|certificate|development team|entitlement"
    r"|\bno accounts?\b|with account\b|session has expired|authentication failed)", re.I)


def unbuilt(log):
    return bool(SWIFT_ERROR.search(log)) or "** ARCHIVE FAILED **" in log and not SIGNING.search(log)


def job_log(root, job):
    """What a job printed. One whose Mac was lost never gets a log (404, run 53061715763): it says nothing."""
    try:
        return read("--allow-escape-sequences", f"{root}/actions/jobs/{int(job['id'])}/logs")
    except GitHubOperationError as error:
        if str(error) != "HTTP 404":
            raise
        return ""


def verdicts(root, run):
    """{job: red} for required jobs that finished in this attempt. Superseded (never started) jobs give none; a
    cancel with steps counts only on its timeout annotation. `build` is red only when a compile step failed, `testflight`
    only when the app didn't build."""
    found = {}
    for job in api(f"{root}/actions/runs/{run['id']}/attempts/{run['run_attempt']}/jobs?per_page=100")["jobs"]:
        if job["name"] not in JOBS:
            continue
        if job["name"] == CODEQL:
            if job["conclusion"] == "success":
                found[CODEQL] = False
            elif any(step.get("conclusion") == "failure" and step.get("name") in CODEQL_COMPILE
                     for step in job["steps"]):
                found[CODEQL] = True
            continue
        if job["name"] == "testflight":
            if job["conclusion"] == "success":
                found["testflight"] = False
            elif job["conclusion"] == "failure" and unbuilt(job_log(root, job)):
                found["testflight"] = True
            continue
        if job["conclusion"] in ("success", "failure", "timed_out"):
            found[job["name"]] = job["conclusion"] != "success"
        elif job["conclusion"] == "cancelled" and job["steps"] and any(
                guardrail_report.TIMEOUT in str(note.get("message") or "")
                for note in api(f"{root}/check-runs/{job['id']}/annotations?per_page=50")):
            found[job["name"]] = True
    return found


def red_main(repo):
    """(sha, run, red jobs, since) of the newest main CI run (push: ci-core, testflight; full-suite dispatch: the iOS shards) with
    a red required job no newer run passed; since = the newest older run where those jobs passed, else None. Failures
    that are CI infra (`guardrail_report.infra`; starved runs re-run in `rerun_main`) → None."""
    root, seen, red = f"repos/{repo}", set(), None
    for done in api(f"{root}/actions/workflows/ci.yml/runs?branch=main&status=completed&per_page=20")["workflow_runs"]:
        if (done["path"], done["head_branch"]) != (CI, "main") or not re.fullmatch(SHA, done["head_sha"]):
            raise ValueError("Unexpected CI run")
        if done["event"] not in ("push", "workflow_dispatch"):
            continue
        found = verdicts(root, done)
        if red:
            if all(found.get(job) is False for job in red[2]):
                return (*red, done["head_sha"])
            continue
        bad = sorted(job for job, failed in found.items() if failed and job not in seen)
        if bad:
            if guardrail_report.infra(lambda _, path: api(f"{root}/{path}"), done):
                return None
            red = (done["head_sha"], done["id"], bad)
            continue
        seen |= found.keys()
        if seen >= set(JOBS):
            return None
    return (*red, None) if red else None


def newest(repo, jobs):
    """{job: (its newest `main` CI run with a result, its row there, red)}. `red` is None when it failed for something `verdicts`
    doesn't blame on the code, like signing: then an older compile error is over. Pushes and dispatches are listed apart: the
    nightly build and the full suite run once or twice a day, behind dozens of pushes."""
    root, found = f"repos/{repo}", {}
    runs = [run for event in ("push", "workflow_dispatch") for run in api(
        f"{root}/actions/workflows/ci.yml/runs?branch=main&event={event}&status=completed&per_page=30")["workflow_runs"]]
    for run in sorted(runs, key=lambda run: run["id"], reverse=True):
        if set(jobs) <= found.keys():
            break
        if (run["path"], run["head_branch"]) != (CI, "main") or not re.fullmatch(SHA, run["head_sha"]):
            raise ValueError("Unexpected CI run")
        rows = {job["name"]: job for job in api(f"{root}/actions/runs/{run['id']}/attempts/{run['run_attempt']}/jobs?per_page=100")["jobs"]
                if job["name"] in jobs and job["name"] not in found and job["conclusion"] != "skipped"}
        results = verdicts(root, run) if rows else {}
        found |= {name: (run, job, results.get(name)) for name, job in rows.items() if name in results or job["conclusion"] == "failure"}
    return found


def green(found, jobs):
    """Each of these jobs passed in its `newest` result."""
    return len(found) == len(jobs) and all(red is False for *_, red in found.values())


def close_green(repo):
    """Closes a red-main idea once all its jobs have passed again, and names the run: while it is open, `open_red_main` files no
    other. Not while a pull request or a Mac build is at work on it."""
    from .assignment import BUILDER_RUNS, ahead, ideas, named
    root, closed = f"repos/{repo}", []
    if api(f"{root}/issues?labels=factory%3Ahalt&state=open&per_page=1"):
        return closed
    for issue in api(f"{root}/issues?labels={quote(UNBLOCKER)}&state=open&per_page=100"):
        n, jobs = issue["number"], main_red(issue) and RED.search(issue["body"])[3].split(",")
        if not jobs or not green(found := newest(repo, jobs), jobs):
            continue
        at_work = named(api(f"{root}/pulls?state=open&per_page=100", paginate=True), repo) | ideas(ahead(api(f"{root}/{BUILDER_RUNS}")["workflow_runs"]))
        if n in at_work:
            continue
        runs = sorted({run["id"] for run, *_ in found.values()})
        post(repo, n, f"Closed by the factory: {', '.join(f'`{job}`' for job in jobs)} passed on `main` since, in "
                      f"{', '.join(f'[run {run}](https://github.com/{repo}/actions/runs/{run})' for run in runs)}.")
        write_json(f"{root}/issues/{n}", "PATCH", {"state": "closed", "state_reason": "completed"})
        closed.append(n)
    return closed


def open_red_main(repo):
    """Owner test-time plan A (coordinator 2026-12-19): a red `main` run opens one App-opened `factory:unblocker` fix
    idea (assignment takes it first) and one bot-log line. One open at a time; never twice for a SHA."""
    root, red = f"repos/{repo}", red_main(repo)
    if not red or api(f"{root}/issues?labels=factory%3Ahalt&state=open&per_page=1"):
        return None
    sha, run_id, jobs, since = red
    rows = api(f"{root}/issues?creator={quote(APP_LOGIN)}&labels={quote(UNBLOCKER)}&state=all&per_page=100",
               paginate=True)
    known = [(row["state"], found) for row in rows if (found := main_red(row))]
    if any(state == "open" or found[0] == sha for state, found in known):
        return None
    issue = app_write("POST", f"{root}/issues", {"title": red_title(sha, jobs), "body": red_body(sha, run_id, jobs, since),
                                                 "labels": [UNBLOCKER]})
    if main_red(issue) != (sha, run_id):
        raise RuntimeError("Red main idea not verified")
    span = f"since {since[:7]}" if since else "no green run in the last 20"
    post(repo, LOG, f"`main` CI red at {sha[:7]} ({', '.join(jobs)}, run {run_id}; {span}): opened top-priority fix "
                       f"idea #{issue['number']}.\n\n<!-- factory-main-red:v1:{sha} -->")
    return issue["number"]


def main_ci(event, payload):
    """This wake is a completed `main` CI run: a push or a dispatch (full suite, nightly)."""
    done = payload.get("workflow_run") or {}
    return (event == "workflow_run" and (done.get("path"), done.get("head_branch")) == (CI, "main")
            and done.get("event") in ("push", "workflow_dispatch"))


# Owner B (#79 comment 7925401172, superseding 6 h in 7894196291): every 12 h during drain mode (about -270 Mac-min/day;
# a cross-area regression on main may go unseen up to 12 h, 18 h with FULL_YIELD).
FULL_GAP, DRAIN_FULL_GAP, FULL_TITLE = timedelta(hours=2), timedelta(hours=12), guardrail_report.FULL_TITLE
# Coordinator 2026-12-21 (Mac queue): the full suite held 0.6-0.7 of 5 Macs while PR shards queued (24 h to 12-21
# 17Z). A due run waits while a PR shard waits for a Mac, at most FULL_YIELD past its gap.
FULL_YIELD = timedelta(hours=6)


def dispatch_full(repo, now):
    """Owner 2026-12-20: the full iOS suite (every area and mode, widgets) runs on main tip every 2 h (12 h while
    `DRAIN` exists), not per merge, and only when a TRIGGERS path changed since the last
    full run. Doubt → dispatch."""
    gap = DRAIN_FULL_GAP if drain() else FULL_GAP
    root = f"repos/{repo}"
    runs = [run for run in api(f"{root}/actions/workflows/ci.yml/runs?branch=main&event=workflow_dispatch&per_page=30")[
        "workflow_runs"] if run.get("display_title") == FULL_TITLE]
    head = api(f"{root}/commits/main")["sha"]
    late = True
    if runs:
        last = runs[0]
        if last["status"] != "completed" or now - timestamp(last["created_at"]) < gap or last["head_sha"] == head:
            return None
        diff = api(f"{root}/compare/{last['head_sha']}...{head}")
        if diff.get("status") == "ahead" and len(diff["files"]) < ci_paths.COMPARE_CAP and not ci_paths.touches(
                ci_paths.names(diff["files"])):
            return None
        late = now - timestamp(last["created_at"]) >= gap + FULL_YIELD
    try:
        busy = not late and ci_flow.mac_waiting(lambda path: api(f"{root}/{path}"))
    except ERRORS:
        busy = False
    if busy:
        print("Full suite due; it waits while PR shards wait for a Mac.")
        return None
    write_json(f"{root}/actions/workflows/ci.yml/dispatches", "POST", {"ref": "main", "inputs": {"suite": "full"}})
    return head


def dispatch_models(repo, now):
    """Owner 2026-12-17: always latest. Sweep wake, once per UTC day: the model resolver (factory-models.yml)."""
    root = f"repos/{repo}"
    runs = api(f"{root}/actions/workflows/factory-models.yml/runs?branch=main&event=workflow_dispatch&per_page=1")
    if any(run["created_at"][:10] == now.date().isoformat() for run in runs["workflow_runs"]):
        return False
    write_json(f"{root}/actions/workflows/factory-models.yml/dispatches", "POST", {"ref": "main"})
    return True


NIGHTLY_SINCE, NIGHTLY_GAP = datetime(2026, 12, 18, tzinfo=timezone.utc), timedelta(hours=26)


def nightly(repo, now, sweep):
    """Owner 2026-12-18 Mac budget: Swift CodeQL `build` and `qa-tour` run nightly on main tip. A sweep wake
    dispatches ci.yml once per UTC day; any wake posts one bot-log line per UTC day unless both passed in 26 h. Passed,
    not ran (factory review 2026-12-18: run 50267891174's qa-tour hit 60 min, uploaded an unvalidated tour, counted)."""
    root = f"repos/{repo}"
    runs = api(f"{root}/actions/workflows/ci.yml/runs?branch=main&event=workflow_dispatch&per_page=10")["workflow_runs"]
    dispatched = sweep and not any(r["created_at"][:10] == now.date().isoformat() for r in runs)
    if dispatched:
        write_json(f"{root}/actions/workflows/ci.yml/dispatches", "POST", {"ref": "main"})
    last, paused = None, drain()
    need = {"build"} if paused else {"build", "qa-tour"}
    for done in (r for r in runs if r["status"] == "completed"):
        jobs = api(f"{root}/actions/runs/{done['id']}/attempts/{done['run_attempt']}/jobs?per_page=100")["jobs"]
        if need <= {job["name"] for job in jobs if job["conclusion"] == "success"}:
            last = timestamp(done["updated_at"])
            break
    marker = f"<!-- factory-nightly-missed:v1:{now.date().isoformat()} -->"
    if (now - max(last or NIGHTLY_SINCE, NIGHTLY_SINCE) > NIGHTLY_GAP
            and not any(marker in c["body"] for c in bot_comments(repo, LOG))):
        since = last.strftime("%Y-%m-%dT%H:%MZ") if last else "the switch to nightly"
        text = (f"Nightly CodeQL build has not passed since {since}. QA tour paused (owner drain)." if paused
                else f"Nightly CodeQL build and qa-tour have not both passed since {since}.")
        post(repo, LOG, f"{text}\n\n{marker}")
        return "missed"
    return "dispatched" if dispatched else "ok"


def qa_age(repo, now):
    """One bot-log line per UTC day: the last passing QA tour (factory review 2026-12-18)."""
    marker = f"<!-- factory-qa-age:v1:{now.date().isoformat()} -->"
    if any(marker in c["body"] for c in bot_comments(repo, LOG)):
        return "ok"
    root, tour = f"repos/{repo}", "none in the last 10 nightly runs"
    runs = api(f"{root}/actions/workflows/ci.yml/runs?branch=main&event=workflow_dispatch&status=completed&per_page=10")["workflow_runs"]
    for done in runs:
        jobs = api(f"{root}/actions/runs/{done['id']}/attempts/{done['run_attempt']}/jobs?per_page=100")["jobs"]
        if any(job["name"] == "qa-tour" and job["conclusion"] == "success" for job in jobs):
            tour = f"{done['updated_at'][:16]}Z (run {done['id']})"
            break
    paused = json.loads(Path(".github/factory/qa-tour.json").read_text())["paused"]
    # Coordinator 2026-12-19: nightly tour runs light and AX5 only; keep the gap visible daily.
    gap = (f" Tour modes {'/'.join(paused['modes'])} paused: {paused['why']} (#{paused['until']})." if paused["modes"] else "")
    held = drain()
    pause = f"QA paused (owner drain since {held['since']}). " if held else ""
    post(repo, LOG, f"{pause}QA evidence: last passing QA tour {tour}.{gap}\n\n{marker}")
    return "posted"


def drill_log(repo):
    log = {}
    for c in bot_comments(repo, LOG):
        if match := DRILL.search(c["body"]):
            log.setdefault(match[1], {}).setdefault(match[2], (timestamp(c["created_at"]), match[3], match[4], c["html_url"]))
    return log


def heartbeat(event, payload):
    """Owner's heartbeat comment on closed #147 (created or edited). Only the owner can author it."""
    issue, comment = payload.get("issue") or {}, payload.get("comment") or {}
    return (event == "issue_comment" and payload.get("action") in ("created", "edited")
            and issue.get("number") == HEARTBEAT_ISSUE and "pull_request" not in issue
            and (comment.get("user") or {}).get("type") == "User" and is_owner(comment.get("user") or {})
            and (comment.get("body") or "").startswith(HEARTBEAT))


def backup(event, payload):
    """Backup wake: Actions cron (unreliable) or the daily heartbeat."""
    return event == "schedule" or heartbeat(event, payload)


def wake(repo, event, run_id, now, payload=None):
    """Skip one event-triggered run per ISO week; a backup wake must recover the sweep."""
    key = week(now)
    spare = backup(event, payload or {})
    # Review and planner-retry runs wake the controller with the Actions token: automatic, not a manual restart.
    bot = event == "workflow_dispatch" and ((payload or {}).get("sender") or {}).get("id") == BOT_ID
    event = "heartbeat" if heartbeat(event, payload or {}) else "bot_dispatch" if bot else event
    log = drill_log(repo).get(key, {})

    def note(stage, text, extra=""):
        post(repo, LOG, f"{text}\n\n<!-- factory-drill:v1:{key}:{stage}{extra} -->")

    if "armed" not in log:
        if spare:
            note("armed", f"Missed-wake drill armed for {key}. The next event-triggered controller run skips its sweep.")
        return True
    if "skipped" not in log:
        if spare or event == "workflow_dispatch":
            return True
        note("skipped", "Missed-wake drill: this run skipped its sweep. Waiting for automatic recovery.", f":{run_id}:{event}")
        return False
    if "recovered" not in log:
        gap = int((now - log["skipped"][0]).total_seconds())
        note("recovered", f"Missed-wake drill: `{event}` resumed the sweep after {gap // 60} min.", f":{gap}:{event}")
    return True


def main(argv):
    repo, now = os.environ["GH_REPO"], datetime.now(timezone.utc)
    if argv == ["wake"]:
        event = os.environ["EVENT"]
        with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as source:
            payload = json.load(source)
        try:
            proceed = wake(repo, event, os.environ["RUN_ID"], now, payload)
        except ERRORS:
            proceed = True  # Never let the drill stop the controller.
        # One definition of a sweep wake for every controller job.
        sweep = proceed and (backup(event, payload) or event == "workflow_dispatch")
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
            print(f"proceed={str(proceed).lower()}\nsweep={str(sweep).lower()}", file=output)
        return
    if argv != ["daily"]:
        raise SystemExit("usage: autonomy wake|daily")
    try:
        print(f"Swift scan notices posted: {scan_notices(repo)}")
    except ERRORS:
        print("::warning::Swift scan notices skipped.")
    try:
        print(f"Ideas told what a merged part left open: {parts.tell(repo)}")
    except ERRORS:
        print("::warning::Merged parts skipped.")
    try:
        with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as source:
            payload = json.load(source)
        woke = os.environ.get("SWEEP") == "true" or main_ci(os.environ.get("EVENT"), payload)
        if woke:
            try:
                print(f"Red main ideas closed, green again: {close_green(repo)}")
            except ERRORS:
                print("::warning::Green red-main ideas skipped.")
            print(f"Red main fix idea: {open_red_main(repo)}")
    except ERRORS:
        woke = False
        print("::warning::Red main check skipped.")
    try:
        if woke:
            print(f"Full suite dispatched at: {dispatch_full(repo, now)}")
    except ERRORS:
        print("::warning::Full suite dispatch skipped.")
    try:
        if os.environ.get("SWEEP") == "true":
            print(f"Model resolver dispatched: {dispatch_models(repo, now)}")
    except ERRORS:
        print("::warning::Model resolver dispatch skipped.")
    try:
        print(f"Nightly build and QA tour: {nightly(repo, now, os.environ.get('SWEEP') == 'true')}")
    except ERRORS:
        print("::warning::Nightly dispatch or check skipped.")
    try:
        if os.environ.get("SWEEP") == "true":
            print(f"QA evidence age: {qa_age(repo, now)}")
    except ERRORS:
        print("::warning::QA evidence age skipped.")


if __name__ == "__main__":
    main(sys.argv[1:])
