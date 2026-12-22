"""Daily canary, weekly missed-wake drill, owner interventions and the #84 autonomy gate (#153)."""

from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import quote

from .canary import (APP_LOGIN, CODEQL, FILE, FINDING_LABEL, IOS_MARKER, JOBS, LABEL, MARKER, NOTE, RULE, UNBLOCKER,
                     body, canary_day, finding, finding_body, finding_title, ios_body, ios_canary_day, ios_title, main_red,
                     red_body, red_title, title)
from . import guardrail_report
from .. import ci_paths
from .health_cards import card
from . import qa_judge
from .metrics import recent_human_dispatches
from .owner_identity import is_owner
from .watchdog import BOT_ID, LOG, api, read, run, timestamp, write_json

# Owner 2026-12-22: #147 Factory status retired; lines go to the bot log (LOG, #84). The owner's daily heartbeat
# Automation still edits its comment on closed #147 (owner decision 2026-12-13, option A): wake only.
HEARTBEAT_ISSUE, GATE, INBOX = 147, 84, 79
LEAD, RECOVERY, WINDOW = timedelta(hours=2), timedelta(hours=25), timedelta(hours=72)
# Owner decision 2026-12-13: daily owner Copilot Automation edits this comment on #147 as the backup wake.
HEARTBEAT = "<!-- factory-heartbeat:v1 -->"
DRILL = re.compile(r"<!-- factory-drill:v1:(\d{4}-W\d\d):(armed|skipped|recovered)(?::(\d+):([a-z_]+))? -->\Z")
ACTIONS = {"labeled", "unlabeled", "assigned", "unassigned"}
# Owner 2026-12-22: the factory asks on the item itself (decision card, design round); answers there are intended input.
ASK = re.compile(r"<!-- factory-(?:decision:v3|design-round:v1):")
ERRORS = (OSError, KeyError, TypeError, ValueError, RuntimeError, IndexError, subprocess.SubprocessError)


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


def weekly(repo):
    """Owner decision 2026-12-14: daily canaries until #84 posts PASS, then Mondays (UTC) only. Never reverts."""
    return any(re.search(r"<!-- factory-gate:v1:[0-9-]+:PASS -->\Z", c["body"]) for c in bot_comments(repo, GATE))


def open_canary(repo, now, weekly=False):
    """Open today's canary idea with the App token so the planner wakes. Never twice a day."""
    day, root = now.date().isoformat(), f"repos/{repo}"
    if weekly and now.weekday():
        return None
    if api(f"{root}/issues?labels=factory%3Ahalt&state=open&per_page=1"):
        return None
    # Match by App creator and marker, not label: a dropped label must not cause a second idea.
    rows = api(f"{root}/issues?creator={quote(APP_LOGIN)}&state=all&since={day}T00:00:00Z&per_page=100",
               paginate=True)
    if any((m := MARKER.search(i.get("body") or "")) and m[1] == day for i in rows):
        return None
    if not any(label["name"] == LABEL for label in api(f"{root}/labels?per_page=100", paginate=True)):
        app_write("POST", f"{root}/labels", {"name": LABEL, "color": "ededed",
                                             "description": "Daily autonomy canary (#153)"})
    issue = app_write("POST", f"{root}/issues", {"title": title(day), "body": body(day), "labels": [LABEL]})
    if canary_day(issue) != day:
        raise RuntimeError("Canary idea not verified")
    return issue["number"]


IOS_WEEKDAY, IOS_WAIT = 2, timedelta(hours=6)  # Wednesdays (UTC): never beside the Monday docs canary.


def open_ios_canary(repo, now):
    """Weekly iOS canary (coordinator receipt #84 comment 7876112900): app path, outside the #84 streak."""
    day, root = now.date().isoformat(), f"repos/{repo}"
    if now.weekday() != IOS_WEEKDAY or drain() or api(f"{root}/issues?labels=factory%3Ahalt&state=open&per_page=1"):
        return None
    rows = api(f"{root}/issues?creator={quote(APP_LOGIN)}&state=all&since={day}T00:00:00Z&per_page=100",
               paginate=True)
    if any((m := IOS_MARKER.search(i.get("body") or "")) and m[1] == day for i in rows):
        return None
    issue = app_write("POST", f"{root}/issues", {"title": ios_title(day), "body": ios_body(day), "labels": [LABEL]})
    if ios_canary_day(issue) != day:
        raise RuntimeError("iOS canary idea not verified")
    return issue["number"]


def ios_row(repo, now):
    """One bot-log line per iOS canary once merged or IOS_WAIT old: lead time, no gate effect."""
    root = f"repos/{repo}"
    rows = api(f"{root}/issues?labels=factory%3Acanary&state=all&since={stamp(now - timedelta(days=8))}&per_page=100",
               paginate=True)
    posted = "\n".join(c["body"] for c in bot_comments(repo, LOG))
    for issue in sorted(rows, key=lambda i: i["number"], reverse=True):
        if not (day := ios_canary_day(issue)) or f"<!-- factory-ios-canary:v1:{day} -->" in posted:
            continue
        created = timestamp(issue["created_at"])
        done, pr = merged(repo, issue["number"])
        if done:
            text = f"merged in {int((done - created).total_seconds()) // 60} min (#{issue['number']} → #{pr})"
        elif now - created >= IOS_WAIT:
            text = f"not merged in {IOS_WAIT.seconds // 3600} h (#{issue['number']})"
        else:
            return None
        post(repo, LOG, f"iOS canary {day}: {text}. Outside the #84 gate.\n\n<!-- factory-ios-canary:v1:{day} -->")
        return day
    return None


def scan_findings(repo):
    """[(rule, path, line, note)] from Swift CodeQL annotations of `build` on the latest completed nightly CI run
    (owner 2026-12-18 Mac budget: `build` runs on the nightly main dispatch, no longer per push)."""
    root = f"repos/{repo}"
    runs = api(f"{root}/actions/workflows/ci.yml/runs?branch=main&event=workflow_dispatch&status=completed&per_page=1")
    if not runs["workflow_runs"]:
        return []
    run = runs["workflow_runs"][0]
    if (run["path"], run["head_branch"], run["event"]) != (".github/workflows/ci.yml", "main", "workflow_dispatch"):
        raise ValueError("Unexpected CI run")
    jobs = api(f"{root}/actions/runs/{run['id']}/attempts/{run['run_attempt']}/jobs?per_page=100")["jobs"]
    scan = [job for job in jobs if job["name"] == "build"]
    if len(scan) != 1 or scan[0]["conclusion"] != "failure":
        return []
    found = {}
    for note in api(f"{root}/check-runs/{scan[0]['id']}/annotations?per_page=100"):
        match = re.fullmatch(rf"({RULE}): (.+)", note.get("message") or "", re.S)
        line, path = note.get("start_line"), note.get("path") or ""
        if note.get("annotation_level") != "failure" or not match or not re.fullmatch(FILE, path) or (
                type(line) is not int or line < 1):
            continue
        text = " ".join(re.sub(r"[^A-Za-z0-9 .,:;'()/_-]", " ", match[2]).split())[:200].strip()
        found.setdefault((match[1], path), (line, text if NOTE.fullmatch(text) else "see the nightly build job"))
    return [(rule, path, line, text) for (rule, path), (line, text) in sorted(found.items())]


def open_findings(repo, limit=5):
    """One App-opened idea per Swift CodeQL rule and file on main, so the planner and Copilot fix it."""
    found = scan_findings(repo)
    if not found or api(f"repos/{repo}/issues?labels=factory%3Ahalt&state=open&per_page=1"):
        return []
    rows = api(f"repos/{repo}/issues?labels={quote(FINDING_LABEL)}&state=open&per_page=100", paginate=True)
    known, opened = {f for f in map(finding, rows) if f}, []
    if {key[:2] for key in found} - known and not any(
            label["name"] == FINDING_LABEL for label in api(f"repos/{repo}/labels?per_page=100", paginate=True)):
        app_write("POST", f"repos/{repo}/labels", {"name": FINDING_LABEL, "color": "d73a4a",
                                                    "description": "Swift CodeQL finding on main"})
    for rule, path, line, text in found:
        if (rule, path) in known or len(opened) >= limit:
            continue
        issue = app_write("POST", f"repos/{repo}/issues", {
            "title": finding_title(rule, path), "body": finding_body(rule, path, line, text), "labels": [FINDING_LABEL]})
        if finding(issue) != (rule, path):
            raise RuntimeError("CodeQL idea not verified")
        opened.append(issue["number"])
    return opened


DRAIN = Path(".github/factory/drain.json")


def drain():
    """Owner drain 2026-12-19: QA tour, Agent QA and the iOS canary pause while `DRAIN` exists. Ends when no open
    idea is left but parked ones, or the coordinator says so: delete the file."""
    return json.loads(DRAIN.read_text()) if DRAIN.exists() else None


# The nightly `build` job's compile steps (ci.yml). Its findings step fails too; findings have their own ideas.
CODEQL_COMPILE = ("Build unsigned iPhone app", "Package device IPA", "Verify unsigned device IPA",
                  "Build unsigned simulator app")


def verdicts(root, run):
    """{job: red} for required jobs that finished in this attempt. Superseded (never started) jobs give none; a
    cancel with steps counts only on its timeout annotation. `build` is red only when a compile step failed."""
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
        if job["conclusion"] in ("success", "failure", "timed_out"):
            found[job["name"]] = job["conclusion"] != "success"
        elif job["conclusion"] == "cancelled" and job["steps"] and any(
                guardrail_report.TIMEOUT in str(note.get("message") or "")
                for note in api(f"{root}/check-runs/{job['id']}/annotations?per_page=50")):
            found[job["name"]] = True
    return found


def red_main(repo):
    """(sha, run, red jobs, since) of the newest main CI run (push: ci-core; full-suite dispatch: the iOS shards) with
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
FULL_GAP, DRAIN_FULL_GAP, FULL_TITLE = timedelta(hours=2), timedelta(hours=12), "CI full suite"
# Coordinator 2026-12-21 (Mac queue): the full suite held 0.6-0.7 of 5 Macs while PR shards queued (24 h to 12-21
# 17Z). A due run waits while a PR or merge-group shard waits for a Mac, at most FULL_YIELD past its gap.
FULL_YIELD = timedelta(hours=6)


def dispatch_full(repo, now):
    """Owner 2026-12-20: the full iOS suite (every area and mode, widgets) runs on main tip every 2 h (12 h while
    `DRAIN` exists), not per merge (merge groups compile only), and only when a TRIGGERS path changed since the last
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
        busy = not late and ci_paths.mac_waiting(lambda path: api(f"{root}/{path}"), ("pull_request", "merge_group"))
    except ERRORS:
        busy = False
    if busy:
        print("Full suite due; it waits while PR or merge-group shards wait for a Mac.")
        return None
    write_json(f"{root}/actions/workflows/ci.yml/dispatches", "POST", {"ref": "main", "inputs": {"suite": "full"}})
    return head


def dispatch_agent_qa(repo, now):
    """Sweep wake, once per UTC day: run Agent QA when App/ or Packages/ changed on main since the last run.
    Event-driven one-shot (ADR 0018), not polling; its run dispatches the judge."""
    if drain():
        return "paused (owner drain)"
    root = f"repos/{repo}"
    runs = api(f"{root}/actions/workflows/agent-qa.yml/runs?branch=main&per_page=1")["workflow_runs"]
    last = runs[0] if runs else None
    if last and (last["created_at"][:10] == now.date().isoformat() or last["status"] != "completed"):
        return None
    head = api(f"{root}/commits/main")["sha"]
    if last:
        files = api(f"{root}/compare/{last['head_sha']}...{head}")["files"]
        if not any(re.match(r"(?:App|Packages)/", f["filename"]) for f in files):
            return None
    write_json(f"{root}/actions/workflows/agent-qa.yml/dispatches", "POST", {"ref": "main"})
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


# Coordinator 2026-12-19: app-switcher privacy left Agent QA (its tools cannot open the switcher). It counts only when
# both light privacy steps passed in the shipped tour; skipped, uncovered or aborted steps never count.
SWITCHER = {"privacy-today", "privacy-bottle"}


def switcher(root, runs, fetch):
    for done in runs:
        found = [x for x in api(f"{root}/actions/runs/{done['id']}/artifacts?per_page=100")["artifacts"]
                 if x["name"] == "qa-tour-shipped-manifest" and not x["expired"]]
        if found:
            with fetch(found[0]) as bundle:
                steps = json.loads(bundle.read("manifest.json"))["steps"]
            if {s["id"] for s in steps if s.get("mode") == "light" and s.get("status") == "passed"} >= SWITCHER:
                return f"{done['updated_at'][:16]}Z (run {done['id']})"
    return f"not in the last {len(runs)} nightly runs"


def qa_age(repo, now, covered=qa_judge.covered, fetch=qa_judge.archive):
    """Factory review 2026-12-18: green nightly runs overstated QA coverage (Agent QA reached 2 of 14 areas). One bot-log
    line per UTC day: the last passing QA tour and Agent QA coverage age, oldest areas first."""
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
    listed = qa_judge.areas()
    seen = covered(repo, {a["area"] for a in listed})
    oldest = [f"{a['area']} ({seen.get(a['area'], ('never',))[0]})" for a in qa_judge.order(listed, seen)[:3]]
    paused = json.loads(Path(".github/factory/qa-tour.json").read_text())["paused"]
    # Coordinator 2026-12-19: nightly tour runs light and AX5 only; keep the gap visible daily.
    gap = (f" Tour modes {'/'.join(paused['modes'])} paused: {paused['why']} (#{paused['until']})." if paused["modes"] else "")
    held = drain()
    pause = f"QA paused (owner drain since {held['since']}). " if held else ""
    post(repo, LOG, f"{pause}QA evidence: last passing QA tour {tour}.{gap} App switcher privacy (tour steps) last "
                       f"passed {switcher(root, runs, fetch)}. Agent QA covered {len(seen)} of {len(listed)} "
                       f"areas in {qa_judge.KEEP} days; oldest: {', '.join(oldest)}.\n\n{marker}")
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


# Retro 2026-12-19: the controller writes with the owner token, so its nudges looked like interventions (393 in
# 72 h). Excluded only with proof: GitHub names an App, an unedited comment is exactly a controller template, or
# Copilot's agent assigned its own PR at creation (its app logged the session right after).
SHA = r"[a-f0-9]{40}"
LINK = r"https://github\.com/[\w.-]+/[\w.-]+/pull/[1-9]\d*#issuecomment-[1-9]\d*"
DETAIL = r"(?:\n\n[^<@`]*)?"
TEMPLATES = [re.compile(p) for p in (
    rf"@copilot Repair the (?:merge conflict or failed required checks|failed required checks|failed merge-group checks"
    rf"(?: \((?:ci-core|ci-ios|ci-core, ci-ios)\))?) on PR #[1-9]\d* at {SHA}\.{DETAIL}\n\n<!-- factory-watchdog:nudge:v1:{SHA} -->",
    rf"@copilot `main` moved to {SHA} and PR #[1-9]\d* now conflicts at {SHA}\. Merge `main` into this branch, resolve "
    rf"the conflicts keeping both sides' behavior, and push\.\n\n<!-- factory-watchdog:conflict:v1:{SHA}:{SHA} -->",
    rf"@copilot Fix the must-fix items in the factory review: {LINK}(?: Also fix the failed required checks on this "
    rf"head\.{DETAIL})?\n\n<!-- factory-review-fix:v1:{SHA} -->",
    rf"@copilot Apply the root cause and fix in the factory diagnosis: {LINK}\n\n<!-- factory-diagnose-fix:v1:{SHA} -->",
    r"Batched into #[1-9]\d*'s Copilot task \(factory\)\.\n\n<!-- factory-batch:v1:[1-9]\d* -->")]
RETRY = re.compile(rf"(?s)(@copilot .*)\n\n<!-- factory-copilot-retry:v1:{SHA} -->")
COPILOT_APP = 1143301
CONTROLLER, CI = ".github/workflows/factory-controller.yml", ".github/workflows/ci.yml"


def controller_assigned(repo, n, when, logs):
    """A successful controller `assign` job, running at `when`, logged `Assigned #n` (receipt, coordinator 2026-12-19)."""
    root, window = f"repos/{repo}", f"{stamp(when - timedelta(minutes=20))}..{stamp(when)}"
    for done in api(f"{root}/actions/workflows/factory-controller.yml/runs?created={quote(window)}&per_page=100")["workflow_runs"]:
        if (done["path"], done["head_branch"]) != (CONTROLLER, "main"):
            continue
        for job in api(f"{root}/actions/runs/{done['id']}/attempts/{done['run_attempt']}/jobs?per_page=100")["jobs"]:
            if (job["name"] != "assign" or job["conclusion"] != "success"
                    or not timestamp(job["started_at"]) <= when <= timestamp(job["completed_at"])):
                continue
            if job["id"] not in logs:
                logs[job["id"]] = read("--allow-escape-sequences", f"{root}/actions/jobs/{int(job['id'])}/logs")
            if re.search(rf"Z Assigned #{int(n)}$", logs[job["id"]], re.M):
                return True
    return False


def automated(issue, row, rows, controller=lambda n, when: False):
    if row.get("performed_via_github_app"):
        return True
    when = timestamp(row["created_at"])
    if row["event"] == "commented":
        body = row.get("body") or ""
        if row.get("updated_at") != row["created_at"]:
            return False
        retry = RETRY.fullmatch(body)
        return any(p.fullmatch(body) for p in TEMPLATES) or bool(retry) and any(
            r.get("event") == "commented" and r.get("body") == retry[1] and timestamp(r["created_at"]) < when
            and is_owner(r.get("actor") or r.get("user") or {}) for r in rows)
    if row["event"] != "assigned":
        return False
    if "pull_request" not in issue:
        return controller(issue["number"], when)
    made = timestamp(issue["created_at"])
    return abs((when - made).total_seconds()) <= 60 and any(
        r.get("event") == "copilot_work_started" and (r.get("performed_via_github_app") or {}).get("id") == COPILOT_APP
        and 0 <= (timestamp(r["created_at"]) - made).total_seconds() <= 600 for r in rows)


def interventions(repo, now):
    """(owner labels, assignments, comments and human dispatches in 72h, proven controller writes excluded from them).
    None when history is incomplete."""
    since = now - WINDOW
    try:
        count = recent_human_dispatches(repo, now)
        if count is None:
            return None
        root, excluded, logs, proven = f"repos/{repo}", 0, {}, {}
        def controller(n, when):
            if (n, when) not in proven:
                proven[(n, when)] = controller_assigned(repo, n, when, logs)
            return proven[(n, when)]
        for issue in api(f"{root}/issues?state=all&since={stamp(since)}&per_page=100", paginate=True):
            rows = api(f"{root}/issues/{issue['number']}/timeline?per_page=100", paginate=True)
            asked = min((timestamp(r["created_at"]) for r in rows if r.get("event") == "commented"
                         and (r.get("actor") or r.get("user") or {}).get("id") == BOT_ID
                         and ASK.search(r.get("body") or "")), default=None)
            for row in rows:
                actor = row.get("actor") or row.get("user") or {}
                if not row.get("created_at") or timestamp(row["created_at"]) < since or not is_owner(actor):
                    continue
                # Answers to a factory ask (and, until #79's replies age out, the retired hub) and the heartbeat are
                # intended owner input, not interventions.
                if row["event"] in ACTIONS or (row["event"] == "commented" and issue["number"] != INBOX and not (
                        asked is not None and asked <= timestamp(row["created_at"])) and not (
                        issue["number"] == HEARTBEAT_ISSUE and (row.get("body") or "").startswith(HEARTBEAT))):
                    if automated(issue, row, rows, controller):
                        excluded += 1
                    else:
                        count += 1
        count += sum(is_owner(c["user"]) and timestamp(c["created_at"]) >= since
                     for c in api(f"{root}/pulls/comments?since={stamp(since)}&per_page=100", paginate=True))
        return count, excluded
    except ERRORS:
        return None


def merged(repo, n):
    owner, name = repo.split("/")
    query = ("query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){issue(number:$n){"
             "closedByPullRequestsReferences(first:5,includeClosedPrs:true){nodes{number mergedAt}}}}}")
    data = json.loads(run("api", "graphql", "-f", "query=" + query, "-f", "o=" + owner, "-f", "r=" + name, "-F", f"n={n}"))
    if data.get("errors"):
        raise ValueError("Incomplete canary history")
    nodes = [p for p in data["data"]["repository"]["issue"]["closedByPullRequestsReferences"]["nodes"] if p["mergedAt"]]
    return min(((timestamp(p["mergedAt"]), p["number"]) for p in nodes), default=(None, None))


def canaries(repo, now, weekly=False):
    """{day: (issue number, created, merged or None, PR number)} for verified canaries in the streak window."""
    rows = api(f"repos/{repo}/issues?labels=factory%3Acanary&state=all&since={stamp(now - timedelta(days=22 if weekly else 8))}"
               "&per_page=100", paginate=True)
    out = {}
    for issue in sorted(rows, key=lambda i: i["number"]):
        if (day := canary_day(issue)) and day not in out:
            out[day] = (issue["number"], timestamp(issue["created_at"]), *merged(repo, issue["number"]))
    return out


def verdict(now, runs, log, count, weekly=False, excluded=None):
    """Return (PASS|FAIL|PENDING, rows, failure key). Incomplete evidence never passes.
    Weekly mode: canaries up to 7 days apart still count as consecutive; a skipped day never fails."""
    def lead(day):
        _, created, done, _ = runs[day]
        return done - created if done else (None if now - created <= LEAD else now - created)

    rows, failure, ok = [], None, True
    resolved = sorted((d for d in runs if lead(d) is not None), reverse=True)
    for day in sorted(runs, reverse=True)[:4]:
        n, _, done, pr = runs[day]
        span = lead(day)
        result = ("open" if span is None else f"merged in {int(span.total_seconds()) // 60} min" if done and span <= LEAD
                  else "missed 2 h")
        rows.append((f"Canary {day}", result, f"#{n}" + (f" → #{pr}" if pr else "")))
    if resolved and lead(resolved[0]) > LEAD:
        failure = f"canary:{runs[resolved[0]][0]}"
    streak = resolved[:3]
    days = [datetime.fromisoformat(d).date() for d in streak]
    ok &= (len(streak) == 3 and all(lead(d) <= LEAD for d in streak)
           and all(1 <= (a - b).days <= (7 if weekly else 1) for a, b in zip(days, days[1:])))
    weeks = [w for w in sorted(log, reverse=True) if "skipped" in log[w]]
    if not weeks:
        rows.append(("Missed-wake drill", "not run", "—"))
        ok = False
    else:
        entry = log[weeks[0]]
        if "recovered" in entry:
            gap, event = int(entry["recovered"][1]), entry["recovered"][2]
            passed = gap <= RECOVERY.total_seconds() and event != "workflow_dispatch"
            rows.append((f"Missed-wake drill {weeks[0]}", f"recovered by {event} in {gap // 60} min",
                         entry["recovered"][3]))
        else:
            passed = None if now - entry["skipped"][0] <= RECOVERY else False
            rows.append((f"Missed-wake drill {weeks[0]}", "waiting" if passed is None else "not recovered",
                         entry["skipped"][3]))
        ok &= bool(passed)
        if passed is False:
            failure = failure or f"drill:{weeks[0]}"
    rows.append(("Owner interventions (72 h)", "unknown" if count is None else str(count),
                 "—" if excluded is None else f"{excluded} controller writes excluded (proven)"))
    ok &= count == 0
    return ("FAIL" if failure else "PASS" if ok else "PENDING"), rows, failure


def report(repo, now, count=None, weekly=False, excluded=None):
    day = now.date().isoformat()
    result, rows, failure = verdict(now, canaries(repo, now, weekly), drill_log(repo), count, weekly, excluded)
    lines = [f"Autonomy gate {day}: **{result}**", "", "| Check | Result | Evidence |", "| --- | --- | --- |",
             *(f"| {a} | {b} | {c} |" for a, b, c in rows)]
    text = "\n".join(lines)
    if not any(f"<!-- factory-autonomy:v1:{day} -->" in c["body"] for c in bot_comments(repo, LOG)):
        post(repo, LOG, f"{text}\n\n<!-- factory-autonomy:v1:{day} -->")
    posted = [m[1] for c in bot_comments(repo, GATE) if (m := re.search(r"<!-- factory-gate:v1:[0-9-]+:([A-Z]+) -->\Z", c["body"]))]
    if not posted or posted[-1] != result:
        post(repo, GATE, f"{text}\n\n<!-- factory-gate:v1:{day}:{result} -->")
    if failure:
        card(repo, f"autonomy:{failure}", f"Autonomy gate failed: {failure.replace(':', ' ')}.",
             "Checked canary lead times and the weekly drill.", [f"Evidence: #{GATE}"])
    return result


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
    # Any wake opens today's canary; a dead cron must not silence the daily proof.
    cadence = weekly(repo)
    open_canary(repo, now, cadence)
    try:
        print(f"iOS canary: opened {open_ios_canary(repo, now)}, reported {ios_row(repo, now)}")
    except ERRORS:
        print("::warning::iOS canary skipped.")
    try:
        print(f"CodeQL ideas opened: {open_findings(repo)}")
    except ERRORS:
        print("::warning::CodeQL finding ideas skipped.")
    try:
        with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as source:
            payload = json.load(source)
        woke = os.environ.get("SWEEP") == "true" or main_ci(os.environ.get("EVENT"), payload)
        if woke:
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
            print(f"Agent QA dispatched at: {dispatch_agent_qa(repo, now)}")
    except ERRORS:
        print("::warning::Agent QA dispatch skipped.")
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
    marker = f"<!-- factory-autonomy:v1:{now.date().isoformat()} -->"
    if os.environ.get("SWEEP") == "true" or not any(
            marker in c["body"] for c in bot_comments(repo, LOG)):
        count, excluded = interventions(repo, now) or (None, None)
        print(f"Autonomy gate: {report(repo, now, count, cadence, excluded)}")


if __name__ == "__main__":
    main(sys.argv[1:])
