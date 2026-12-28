"""Self-fix pilot (owner-approved plan 2026-12-23, ADR 0024).

A repeated failure the factory caused itself opens one App idea per failure signature; planning, assignment, review,
required checks and the merge queue then run as for any idea. Two signatures:
- script: a code-bug traceback in a report-only factory script on 3+ failed `main` controller runs in 6 h.
- test: one UI test assertion red at the current heads of 2+ pull requests that never changed its file, factory
  diagnosis exhausted on one of them.
One open at a time. A signature that recurs after its idea closed completed reopens and parks that idea; never refiled.
Off during PAUSE. Admission holds a pull request linked to a self-fix idea that changes files outside the idea's list."""

from datetime import datetime, timedelta, timezone
import re
from urllib.parse import quote

from . import canary
from .watchdog import BOT_ID, GitHubOperationError

CONTROLLER, CI = canary.FIX_WORKFLOWS["script"], canary.FIX_WORKFLOWS["test"]
# Read and report only. Credentials, permissions, admission, review, privacy, planning, assignment, repair and this
# pilot stay with people (owner plan 2026-12-23: off-limits for the unattended pilot).
SCRIPTS = frozenset(f"scripts/factory/{m}.py" for m in (
    "retro", "flakes", "flow", "flow_dashboard", "flow_fetch", "flow_page", "health_cards", "project_sync"))
# Code bugs only. Transport errors and deliberate refusals (ValueError, RuntimeError) are infra or data.
BUGS = frozenset({"AttributeError", "IndexError", "KeyError", "NameError", "TypeError", "UnboundLocalError",
                  "ZeroDivisionError"})
TEST_DIRS = ("QuickLogUITests/", "AppTests/")
SHARDS = ("ci-ios-test", "ci-ios-screens", "ci-ios-timer")
WINDOW, RUNS, PRS = timedelta(hours=6), 3, 2
# Factory development pause (owner 2026-12-27, ADR 0024). Ends by itself; admission's `scope` check stays on.
PAUSE = datetime(2026, 12, 27, tzinfo=timezone.utc), datetime(2027, 1, 10, tzinfo=timezone.utc)
STEP = re.compile(r"Run python3 -m scripts\.factory\.[a-z_]+(?: [a-z_ -]+)?")
STAMP = re.compile(r"^\d{4}-\d\d-\d\dT[\d:.]+Z ")
FRAME = re.compile(r'\s*File "[^"]*/(scripts/factory/[a-z_]+\.py)", line \d+, in ([A-Za-z_][A-Za-z0-9_]*)')
RAISED = re.compile(r"([A-Za-z_][A-Za-z0-9_.]*)(?::.*)?")
JOB_URL = re.compile(r"https://github\.com/[\w.-]+/[\w.-]+/actions/runs/([1-9]\d{0,15})/job/\d+")
EXHAUSTED = "<!-- factory-diagnose-failed:v1:{} -->"
RECURRED = "<!-- factory-self-fix-recurred:v1:{} -->"
LINKS = re.compile(r"(?i)\b(?:fix(?:es|ed)?|clos(?:e|es|ed)|resolv(?:e|es|ed)|part of) +#([1-9]\d*)")
SCOPE = "<!-- factory-self-fix-scope:v1:{} -->"


def crash(log):
    """(script, function, exception) of the last Python traceback in a job log, else None."""
    lines = [STAMP.sub("", line, count=1) for line in log.splitlines()]
    starts = [i for i, line in enumerate(lines) if line == "Traceback (most recent call last):"]
    frames, raised = [], None
    for line in lines[starts[-1] + 1:] if starts else []:
        if frame := FRAME.fullmatch(line):
            frames.append(frame.groups())
        elif not line.startswith(" "):
            raised = RAISED.fullmatch(line)
            break
    if not frames or not raised:
        return None
    return *frames[-1], raised[1].rsplit(".", 1)[-1]


def crashes(api, text, root, now):
    """{(script, path, function, exception): [(created_at, run, head, job)]} on failed `main` controller runs."""
    since = (now - WINDOW).strftime("%Y-%m-%dT%H:%M:%SZ")
    found = {}
    for run in api(f"{root}/actions/workflows/factory-controller.yml/runs?branch=main&status=failure"
                   f"&created=%3E%3D{since}&per_page=30")["workflow_runs"]:
        if (run.get("path"), run.get("head_branch")) != (CONTROLLER, "main") or run.get("event") == "pull_request":
            continue
        for job in api(f"{root}/actions/runs/{int(run['id'])}/jobs?per_page=100")["jobs"]:
            if job.get("conclusion") != "failure" or not re.fullmatch(r"[a-z0-9-]{1,60}", job.get("name") or "") or not any(
                    s.get("conclusion") == "failure" and STEP.fullmatch(s.get("name") or "") for s in job.get("steps") or []):
                continue
            try:
                hit = crash(text(f"{root}/actions/jobs/{int(job['id'])}/logs"))
            except GitHubOperationError:
                continue  # No log (expired or cancelled early).
            if hit and hit[0] in SCRIPTS and hit[2] in BUGS:
                found.setdefault(("script", *hit), []).append((run["created_at"], run["id"], run["head_sha"], job["name"]))
    return found


def shared_tests(api, root, repo):
    """{(test, path, title, line): [(completed_at, run, head, pr)]}: one assertion red at the current heads of 2+
    same-repo pull requests that never changed its file, diagnosis exhausted on one of them."""
    hits = {}
    for p in api(f"{root}/pulls?state=open&base=main&per_page=100"):
        head = p["head"]["sha"]
        if (p["head"].get("repo") or {}).get("full_name") != repo:
            continue
        for check in api(f"{root}/commits/{head}/check-runs?filter=latest&per_page=100")["check_runs"]:
            url = JOB_URL.fullmatch(check.get("details_url") or "")
            if (check["name"] not in SHARDS or check["conclusion"] != "failure" or (check.get("app") or {}).get("id") != 15368
                    or not url or check.get("head_sha") != head):
                continue
            for a in api(f"{root}/check-runs/{int(check['id'])}/annotations?per_page=50"):
                path, title = a.get("path") or "", a.get("title") or ""
                if (a.get("annotation_level") == "failure" and path.startswith(TEST_DIRS) and ".." not in path
                        and re.fullmatch(canary.FIX_PATH, path) and re.fullmatch(canary.FIX_NAME, title)):
                    hits.setdefault((path, a["start_line"]), {})[p["number"]] = (
                        check["completed_at"], int(url[1]), head, title)
    found = {}
    for (path, line), prs in sorted(hits.items()):
        if len(prs) < PRS:
            continue
        clean = {n: hit for n, hit in prs.items() if path not in {
            name for f in api(f"{root}/pulls/{n}/files?per_page=100") for name in (f["filename"], f.get("previous_filename"))}}
        exhausted = any(any(c["user"]["id"] == BOT_ID and EXHAUSTED.format(hit[2]) in (c["body"] or "")
                            for c in api(f"{root}/issues/{n}/comments?per_page=100")) for n, hit in clean.items())
        titles = {hit[3] for hit in clean.values()}
        if len(clean) >= PRS and exhausted and len(titles) == 1:
            found[("test", path, titles.pop(), str(line))] = [(*hit[:3], n) for n, hit in sorted(clean.items())]
    return found


def file(api, write, root, key, hits):
    kind, path, name, detail = key
    newest = max(hits)
    affected = sorted({hit[3] for hit in hits})[:10]
    title = canary.fix_title(kind, path, name, detail)
    body = canary.fix_body(kind, path, name, detail, newest[1], newest[2], affected)
    if not any(label["name"] == canary.FIX_LABEL for label in api(f"{root}/labels?per_page=100", paginate=True)):
        write("POST", f"{root}/labels", {"name": canary.FIX_LABEL, "color": "d93f0b",
                                         "description": "Factory fix for its own repeated failure"})
    issue = write("POST", f"{root}/issues", {"title": title, "body": body, "labels": [canary.FIX_LABEL]})
    if canary.self_fix(issue) != (kind, path, name):
        raise RuntimeError("Self-fix idea not verified")
    return issue["number"]


def recurred(write, root, issue, hits):
    """The idea closed completed, then its failure came back: reopen and park it once for a person."""
    n = issue["number"]
    write("PATCH", f"{root}/issues/{n}", {"state": "open"})
    write("POST", f"{root}/issues/{n}/labels", {"labels": ["factory:parked"]})
    newest = max(hits)
    write("POST", f"{root}/issues/{n}/comments", {"body": (
        f"The failure came back after this fix merged (run {newest[1]} at `{newest[2][:7]}`). Parked for manual "
        f"review; the factory won't file it again.\n\n{RECURRED.format(n)}")})


def enough(sig, hits):
    """3+ distinct runs for a script crash; 2+ pull requests for a test."""
    return len({hit[1] for hit in hits}) >= RUNS if sig[0] == "script" else len({hit[3] for hit in hits}) >= PRS


def sweep(repo, now, api, text, write):
    """Recheck closed self-fix ideas, then file at most one. `write(method, path, payload)` = App-token writes."""
    root = f"repos/{repo}"
    if PAUSE[0] <= now < PAUSE[1] or api(f"{root}/issues?labels=factory%3Ahalt&state=open&per_page=1"):
        return None
    ideas = [(i, found) for i in api(f"{root}/issues?creator={quote(canary.APP_LOGIN)}&labels="
                                     f"{quote(canary.FIX_LABEL)}&state=all&per_page=100")
             if (found := canary.self_fix(i))]
    red_main = api(f"{root}/issues?labels={quote(canary.UNBLOCKER)}&state=open&per_page=1")
    found = crashes(api, text, root, now) | ({} if red_main else shared_tests(api, root, repo))
    signatures = {key[:3]: (key, hits) for key, hits in found.items()}
    for issue, sig in ideas:
        closed = issue.get("closed_at") or ""
        after = [hit for hit in signatures.get(sig, (None, []))[1] if hit[0] > closed]
        if (issue["state"], issue.get("state_reason")) == ("closed", "completed") and enough(sig, after) and not any(
                c["user"]["id"] == canary.APP_ID and RECURRED.format(issue["number"]) in (c["body"] or "")
                for c in api(f"{root}/issues/{issue['number']}/comments?per_page=100")):
            recurred(write, root, issue, after)
            return None
    if any(issue["state"] == "open" for issue, _ in ideas):
        return None
    known = {sig for _, sig in ideas}
    for sig, (key, hits) in sorted(signatures.items()):
        if sig not in known and enough(sig, hits):
            return file(api, write, root, key, hits)
    return None


def scope(read, p):
    """Admission reason for a pull request linked to a verified self-fix idea that changes, renames or deletes a file
    outside the idea's list, else None. `read` = admission's repo-relative api."""
    allowed = [f for n in sorted({int(n) for n in LINKS.findall(p.get("body") or "")})
               if (found := canary.self_fix(read(f"issues/{n}")))
               for f in canary.fix_files(found[0], found[1])]
    if not allowed:
        return None
    files = read(f"pulls/{p['number']}/files?per_page=100", pages=True)
    names = {name for f in files for name in (f["filename"], f.get("previous_filename")) if name}
    def permitted(name):
        return ".." not in name and any(name == a or a.endswith("/") and name.startswith(a) for a in allowed)
    return None if files and all(permitted(name) for name in names) else "self_fix_scope"
