"""Weekly missed-wake drill, CodeQL and red-main fix ideas, nightly and QA dispatch (#153).

Owner 2026-12-23: daily docs canary, weekly iOS canary and the #84 autonomy gate retired (the gate never passed: the
coordinator writes as the owner). Real ideas are the proof; stall notes and red-main ideas catch regressions."""

from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import quote

from .canary import (APP_LOGIN, CODEQL, FILE, FINDING_LABEL, FOLLOWUP_LABEL, JOBS, NOTE, PART_LINE, RULE, UNBLOCKER,
                     finding, finding_body, followup, followup_body, followup_title,
                     finding_title, main_red, red_body, red_title, self_fix)
from . import guardrail_report, review, selffix
from .. import ci_flow, ci_paths
from . import qa_judge
from .owner_identity import author, is_owner
from .watchdog import BOT_ID, COPILOT_ID, LOG, api, read, timestamp, write_json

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


# The app didn't build: a Swift error, or a failed archive without one (a compiler crash leaves only the banner, #735). The
# archive is unsigned, so signing or an Apple account should never fail there; if one does, or export, upload or the Mac
# fails, the code isn't it.
SWIFT_ERROR, SIGNING = re.compile(r"\.swift:\d+:\d+: error: "), re.compile(
    r"error: .*(?:\bsign(?:ing|ed)?\b|provisioning|certificate|development team|entitlement"
    r"|\bno accounts?\b|with account\b|session has expired|authentication failed)", re.I)


def unbuilt(log):
    return bool(SWIFT_ERROR.search(log)) or "** ARCHIVE FAILED **" in log and not SIGNING.search(log)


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
            elif job["conclusion"] == "failure" and unbuilt(
                    read("--allow-escape-sequences", f"{root}/actions/jobs/{int(job['id'])}/logs")):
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
    """{job: (its newest `main` CI run with a result, red)}. Pushes and dispatches are listed apart: the nightly build and the full
    suite run once or twice a day, behind dozens of pushes."""
    root, found = f"repos/{repo}", {}
    runs = [run for event in ("push", "workflow_dispatch") for run in api(
        f"{root}/actions/workflows/ci.yml/runs?branch=main&event={event}&status=completed&per_page=30")["workflow_runs"]]
    for run in sorted(runs, key=lambda run: run["id"], reverse=True):
        if set(jobs) <= found.keys():
            break
        if (run["path"], run["head_branch"]) != (CI, "main") or not re.fullmatch(SHA, run["head_sha"]):
            raise ValueError("Unexpected CI run")
        for job, red in verdicts(root, run).items():
            if job in jobs:
                found.setdefault(job, (run, red))
    return found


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


# Merges before this shipped stay as they are (coordinator 2026-12-23: no historical issue changes).
FOLLOWUP_SINCE, FOLLOWUP_MAX = "2026-12-23T09:00:00Z", 2


COPILOT_APP = 1143301  # Copilot coding agent: its session events on a PR timeline.


def copilot_built(root, pr):
    """Copilot coding agent's PR: the bot author, or (#612, #613, #605: the owner's PR) Copilot assigned and
    a Copilot session on the PR timeline. Another user's PR, or no session, never counts."""
    user = pr.get("user") or {}
    if user.get("id") == COPILOT_ID:
        return True
    user = user and author(pr)
    if (user.get("type") != "User" or not is_owner(user)
            or not any((a or {}).get("id") == COPILOT_ID for a in pr.get("assignees") or [])):
        return False
    return any(e.get("event") == "copilot_work_started" and (e.get("performed_via_github_app") or {}).get("id")
               == COPILOT_APP for e in api(f"{root}/issues/{int(pr['number'])}/timeline?per_page=100", paginate=True))


def followups(repo):
    """A Copilot PR merged with only `Part of #N` on an idea Copilot was assigned (the host; batch partners re-enter
    FIFO themselves) → one App follow-up idea per (N, PR), at most FOLLOWUP_MAX per idea, so the rest of the plan
    still ships without reassigning #N (ADR 0013). A follow-up's own `Part of` continues its original idea
    (coordinator 2026-12-23: #645 on #644, from #524): same cap, criteria and note there; the spent follow-up closes."""
    root = f"repos/{repo}"
    if api(f"{root}/issues?labels=factory%3Ahalt&state=open&per_page=1"):
        return []
    rows = api(f"{root}/issues?creator={quote(APP_LOGIN)}&labels={quote(FOLLOWUP_LABEL)}&state=all&per_page=100",
               paginate=True)
    links = {row["number"]: f for row in rows if (f := followup(row))}
    known = list(links.values())
    live = {n for row in rows if row.get("state") == "open" and (n := row["number"]) in links}

    def origin(number):
        for _ in range(len(links) + 1):
            if number not in links:
                return number
            number = links[number][0]
        return number
    opened = []
    for pr in api(f"{root}/pulls?state=closed&base=main&sort=updated&direction=desc&per_page=30"):
        parts = sorted({int(m) for m in PART_LINE.findall(pr.get("body") or "")})
        if (pr.get("merged_at") or "") < FOLLOWUP_SINCE or not parts or not copilot_built(root, pr):
            continue
        for number in sorted({origin(n) for n in parts}):
            spent = {n for n in parts if n != number and origin(n) == number}
            if (any(origin(k[0]) == number and k[1] == pr["number"] for k in known)
                    or any(origin(links[n][0]) == number for n in live - spent)
                    or sum(origin(k[0]) == number for k in known) >= FOLLOWUP_MAX):
                continue
            idea = api(f"{root}/issues/{number}")
            # A self-fix idea stays inside its pilot's file list and recheck (ADR 0024).
            if idea.get("state") != "open" or "pull_request" in idea or self_fix(idea) or not any(
                    e.get("event") == "assigned" and (e.get("assignee") or {}).get("id") == COPILOT_ID
                    for e in api(f"{root}/issues/{number}/timeline?per_page=100", paginate=True)):
                continue
            if not any(label["name"] == FOLLOWUP_LABEL for label in api(f"{root}/labels?per_page=100", paginate=True)):
                app_write("POST", f"{root}/labels", {"name": FOLLOWUP_LABEL, "color": "5319e7",
                                                      "description": "Rest of a partly delivered idea"})
            issue = app_write("POST", f"{root}/issues", {"title": followup_title(number, pr["number"]),
                                                          "body": followup_body(number, pr["number"]),
                                                          "labels": [FOLLOWUP_LABEL]})
            if followup(issue) != (number, pr["number"]):
                raise RuntimeError("Follow-up idea not verified")
            known.append((number, pr["number"]))
            links[issue["number"]] = (number, pr["number"])
            closing, live = spent & live, live - spent | {issue["number"]}
            opened.append(issue["number"])
            for n in sorted(closing):  # One open follow-up per idea: the new one carries the rest.
                write_json(f"{root}/issues/{n}/comments", "POST", {"body": (
                    f"Partly delivered in #{pr['number']}. The rest of #{number} continues in #{issue['number']}, so "
                    f"this follow-up closes.\n\n<!-- factory-followup-spent:v1:{n}:{issue['number']} -->")})
                app_write("PATCH", f"{root}/issues/{n}", {"state": "closed", "state_reason": "not_planned"})
            # The source says what happened (coordinator 2026-12-23: report missing scope on the source).
            write_json(f"{root}/issues/{number}/comments", "POST", {"body": (
                f"Partly delivered in #{pr['number']}; its factory review lists what was left. The rest continues in "
                f"#{issue['number']}.\n\n<!-- factory-followup-note:v1:{number}:{pr['number']} -->")})
    # Coordinator 2026-12-24: the original closes once its newest follow-up completed (#649 → #524, #643 → #596);
    # nothing else closes it and its blocked ideas wait. Any doubt leaves it open.
    newest = {origin(n): n for n in sorted(links)}
    rows = {row["number"]: row for row in rows}
    # Astra on #667: a merged partial without its own follow-up (past the cap, or skipped) leaves work unresolved.
    # Every closed main PR back to FOLLOWUP_SINCE, newest update first (#670: one page missed position 31).
    partials = []
    for page in range(1, 11):
        batch = api(f"{root}/pulls?state=closed&base=main&sort=updated&direction=desc&per_page=100&page={page}")
        partials += [(pr["number"], parts) for pr in batch if (pr.get("merged_at") or "") >= FOLLOWUP_SINCE
                     and (parts := sorted({int(m) for m in PART_LINE.findall(pr.get("body") or "")}))
                     and copilot_built(root, pr)]
        if len(batch) < 100 or (batch[-1].get("updated_at") or "") < FOLLOWUP_SINCE:
            break
    else:
        return opened  # Not read back to FOLLOWUP_SINCE: no original closes.
    unresolved = {origin(n) for p, parts in partials for n in parts
                  if not any(origin(k[0]) == origin(n) and k[1] == p for k in known)}
    def reopened(n, since=""):
        return any(e.get("event") == "reopened" and e.get("created_at", "") >= since
                   for e in api(f"{root}/issues/{n}/timeline?per_page=100", paginate=True))
    for number, last in newest.items():
        done = rows.get(last, {})
        # Only an untouched spent follow-up (continued by a newer one, never reopened) may stay open.
        if ((done.get("state"), done.get("state_reason")) != ("closed", "completed")
                or number in unresolved or any(origin(n) == number and (
                    n not in {k[0] for k in links.values()} or reopened(n)) for n in live)
                or not (pr := completed_by(root, last, done.get("closed_at")))):
            continue
        idea, again = api(f"{root}/issues/{number}"), api(f"{root}/issues/{last}")  # Read right before closing.
        if (idea.get("state") != "open" or "pull_request" in idea or {l["name"] for l in idea["labels"]} & ORIGIN_HOLDS
                or (again.get("state"), again.get("state_reason"), again.get("closed_at"))
                != ("closed", "completed", done["closed_at"])
                or reopened(number, done["closed_at"])):
            continue
        # Close first: a closed original is never read again, so the note needs no marker.
        app_write("PATCH", f"{root}/issues/{number}", {"state": "closed", "state_reason": "completed"})
        write_json(f"{root}/issues/{number}/comments", "POST", {"body": f"Completed in #{last} (merged in #{pr})."})
    return opened


ORIGIN_HOLDS = {"factory:halt", "factory:parked", "factory:blocked", "blocked", "needs:decision",
                "factory:stalled", "shelved"}


def completed_by(root, number, closed_at):
    """PR whose merge closed follow-up #number, if admission's reading of its merged head says complete: the newest
    verdict for that head, its Delivery section, no partial-review marker (admission.delivery_gate)."""
    shas = [e["commit_id"] for e in api(f"{root}/issues/{number}/timeline?per_page=100", paginate=True)
            if e.get("event") == "closed" and e.get("commit_id") and e.get("created_at") == closed_at]
    for pr in api(f"{root}/commits/{shas[-1]}/pulls") if shas else []:
        head = pr["head"]["sha"]
        comments = api(f"{root}/issues/{pr['number']}/comments?per_page=100", paginate=True) if pr.get("merged_at") else []
        mine = [c for c in comments if (v := review.verdict(c)) and v[0] == head]
        if (mine and not any(review.bot(c) and c["body"] == review.partial_mark(head, mine[-1]) for c in comments)
                and (review.delivery(mine[-1]["body"]) or {}).get(number) == "complete"):
            return pr["number"]
    return None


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
        print(f"CodeQL ideas opened: {open_findings(repo)}")
    except ERRORS:
        print("::warning::CodeQL finding ideas skipped.")
    try:
        print(f"Follow-up ideas opened: {followups(repo)}")
    except ERRORS:
        print("::warning::Follow-up ideas skipped.")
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
            print(f"Self-fix idea: {selffix.sweep(repo, now, api, lambda path: read('--allow-escape-sequences', path), app_write)}")
    except ERRORS:
        print("::warning::Self-fix check skipped.")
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


if __name__ == "__main__":
    main(sys.argv[1:])
