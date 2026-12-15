"""Collect guardrail changes and enforce the two-red-round stop."""

from datetime import datetime
import fnmatch
import re
from urllib.parse import urlencode

from .owner_identity import LOGIN_PATTERN, owner_login


BOT = 41898282
CI = ".github/workflows/ci.yml"
ROUND = re.compile(r"<!-- factory-ci-round:v1:([1-9]\d*):([a-f0-9]{40}):([1-9]\d*) -->")
STALL = "<!-- factory-ci-stall:v1 -->"
STALLED = "factory:stalled"
STATUS = 147
ALLOWLIST = {"tests/test_assignment_isolation.py", ".github/workflows/factory-controller.yml"}
# Paths whose change alters factory guardrails. Lowercased fnmatch patterns.
CONTROL = (".github/*", "config/factory/*", "factory.json", "*/factory.json", "factory.y*ml", "*/factory.y*ml",
           ".gitleaks*", ".swiftlint*", "codeowners", "scripts/*", "tests/*")
CATEGORIES = {"assignment-secret isolation or its reviewed job allowlist", "workflow configuration",
              "guardrail tests", "repository settings controls", "factory policy code",
              "repository guardrail configuration"}


def pages(request, path):
    sep = "&" if "?" in path else "?"
    for i in range(1, 32):
        page = request("GET", f"{path}{sep}page={i}&per_page=100")
        if not isinstance(page, list) or len(page) > 100:
            raise ValueError("Invalid reporting page")
        yield from page
        if len(page) < 100:
            return
    raise ValueError("Reporting inventory too large")


def categories(paths):
    labels = set()
    for p in paths:
        if not any(fnmatch.fnmatchcase(p.lower(), pattern) for pattern in CONTROL):
            continue
        if p in ALLOWLIST:
            labels.add("assignment-secret isolation or its reviewed job allowlist")
        elif p.startswith(".github/workflows/"):
            labels.add("workflow configuration")
        elif p.startswith("tests/"):
            labels.add("guardrail tests")
        elif p.startswith("scripts/repo-settings/"):
            labels.add("repository settings controls")
        elif p.startswith("scripts/factory/"):
            labels.add("factory policy code")
        else:
            labels.add("repository guardrail configuration")
    return ", ".join(sorted(labels))


def _time(value):
    return datetime.fromisoformat(value.replace("Z", "+00:00"))


def _owned(item):
    return item["user"]["id"] == BOT and item["created_at"] == item["updated_at"]


def eligible(pr, repo, allowed):
    return (pr["state"] == "open" and pr["base"]["ref"] == "main" and
            (pr["head"]["repo"] or {}).get("full_name") == pr["base"]["repo"]["full_name"] == repo and
            not any(label["name"] in {"factory:halt", "factory:parked"} for label in pr["labels"]) and
            (pr["user"]["id"] in {198982749, 49699333} or pr["user"]["login"] in allowed))


def starved(request, run):
    """Red only because jobs never got a runner: each non-success job cancelled with no runner and no steps (#241)."""
    page = request("GET", f"actions/runs/{run['id']}/attempts/{run['run_attempt']}/jobs?per_page=100")
    jobs = page["jobs"]
    if page["total_count"] != len(jobs):
        raise ValueError("Incomplete CI jobs")
    bad = [j for j in jobs if j["conclusion"] not in {"success", "skipped", "neutral"}]
    return bool(bad) and all(j["conclusion"] == "cancelled" and not j["runner_name"] and not j["steps"] for j in bad)


def rerun_main(request):
    """Newest main push CI run starved on attempt 1 → re-run failed jobs once, log on #147. A later push carries
    a second starve."""
    runs = request("GET", "actions/workflows/ci.yml/runs?branch=main&event=push&per_page=1")["workflow_runs"]
    run = runs[0] if runs else None
    if (not run or (run["path"], run["head_branch"], run["event"]) != (CI, "main", "push")
            or run["status"] != "completed" or run["conclusion"] != "failure" or run["run_attempt"] != 1
            or not re.fullmatch("[a-f0-9]{40}", run["head_sha"]) or not starved(request, run)):
        return None
    request("POST", f"actions/runs/{run['id']}/rerun-failed-jobs", {})
    request("POST", f"issues/{STATUS}/comments", {"body": (
        f"Re-ran main CI once at {run['head_sha'][:7]}: a job was cancelled before any runner picked it up.\n\n"
        f"<!-- factory-ci-rerun:v1:main:{run['head_sha']} -->")})
    return run["id"]


def red_history(request, pr, repo):
    """Return (red rounds, run id to re-run once). Runner-starved attempts never count as red."""
    # One branch page, newest runs first. Look behind reruns only until two rounds are proven.
    head, branch = pr["head"]["sha"], pr["head"]["ref"]
    query = urlencode({"event": "pull_request", "branch": branch, "per_page": 100})
    runs = request("GET", "actions/runs?" + query)["workflow_runs"]
    red, reruns, hungry = set(), [], set()
    unique = newest = None

    def observe(run):
        if run["status"] != "completed" or run["conclusion"] not in {"failure", "timed_out", "action_required"}:
            return
        if run["conclusion"] == "failure" and starved(request, run):
            hungry.add((run["id"], run["run_attempt"]))
        else:
            red.add((run["head_sha"], str(run["run_attempt"])))

    for run in runs:
        if (run["event"] != "pull_request" or run["path"] != CI or run["head_branch"] != branch or
                (run["head_repository"] or {}).get("full_name") != repo):
            continue
        if (not re.fullmatch("[a-f0-9]{40}", run["head_sha"]) or type(run["id"]) is not int or run["id"] < 1
                or type(run["run_attempt"]) is not int or run["run_attempt"] < 1):
            raise ValueError("Invalid CI history")
        if run["pull_requests"]:
            if not any(p["number"] == pr["number"] and p["base"]["repo"]["id"] == pr["base"]["repo"]["id"]
                       and p["base"]["ref"] == "main" for p in run["pull_requests"]):
                continue
        else:
            if run["head_sha"] != head or _time(run["created_at"]) < _time(pr["created_at"]):
                continue
            if unique is None:
                # Do not infer prior heads from branch names. Resolve only the live head.
                linked = request("GET", f"commits/{head}/pulls?per_page=100")
                unique = len(linked) < 100 and [p["number"] for p in linked if p["state"] == "open" and
                          p["head"]["sha"] == head and p["base"]["ref"] == "main" and
                          (p["head"]["repo"] or {}).get("full_name") == p["base"]["repo"]["full_name"] == repo
                          ] == [pr["number"]]
            if not unique:
                continue
        observe(run)
        if run["head_sha"] == head and (newest is None or run["id"] > newest["id"]):
            newest = run
        if run["run_attempt"] > 1:
            reruns.append(run)

    # One automatic re-run per head: only a first attempt can qualify.
    rerun = newest["id"] if newest and newest["run_attempt"] == 1 and (newest["id"], 1) in hungry else None
    budget = 6
    for run in sorted(reruns, key=lambda r: r["head_sha"] != head):
        for attempt in range(run["run_attempt"] - 1, 0, -1):
            if not budget or (len(red) >= 2 and any(sha == head for sha, _ in red)):
                return red, rerun
            old = request("GET", f"actions/runs/{run['id']}/attempts/{attempt}")
            budget -= 1
            if (old["id"], old["head_sha"], old["run_attempt"]) != (run["id"], run["head_sha"], attempt):
                raise ValueError("Inconsistent CI attempt")
            observe(old)
    return red, rerun


def reconcile_red(request, pr, repo, allowed):
    """Recover coalesced completions. Never stop work from an old head alone."""
    if not eligible(pr, repo, allowed):
        return
    n = pr["number"]
    if type(n) is not int or n < 1:
        raise ValueError("Invalid PR number")
    head = pr["head"]["sha"]
    red, rerun = red_history(request, pr, repo)
    if rerun is not None:
        live = request("GET", f"pulls/{n}")
        if eligible(live, repo, allowed) and live["head"]["sha"] == head:
            request("POST", f"actions/runs/{rerun}/rerun-failed-jobs", {})
            request("POST", f"issues/{STATUS}/comments", {"body": (
                f"Re-ran CI once on #{n}: a required job was cancelled before any runner picked it up.\n\n"
                f"<!-- factory-ci-rerun:v1:{n}:{head} -->")})
    keys = sorted(red, key=lambda key: (key[0] != head, key))
    if not keys or keys[0][0] != head:
        return
    path = f"issues/{n}/comments"
    comments = [c["body"] for c in pages(request, path) if _owned(c)]
    seen = {m.groups()[1:] for c in comments if (m := ROUND.fullmatch(c)) and m[1] == str(n)}
    stalled = f"{STALL}\n@{owner_login()} #{n} stopped after two red CI rounds. Please review the failed checks."
    if any((match := stalled_notice(c)) and match[1] == str(n) for c in comments):
        return
    if len(seen) < 2 and seen.issuperset(keys):
        return
    def current(*, finish=False):
        live = request("GET", f"pulls/{n}")
        return (eligible(live, repo, allowed) and live["head"]["sha"] == head and
                live["head"]["ref"] == pr["head"]["ref"] and
                (finish or not any(label["name"] == STALLED for label in live["labels"])))

    for sha, attempt in keys:
        if len(seen) < 2 and (sha, attempt) not in seen:
            if not current():
                return
            request("POST", path, {"body": f"<!-- factory-ci-round:v1:{n}:{sha}:{attempt} -->"})
            seen.add((sha, attempt))
    if len(seen) >= 2:
        if not current(finish=True):
            return
        # Not needs:decision: that label means a #79 card.
        if not any(label["name"] == STALLED for label in pr["labels"]):
            request("POST", f"issues/{n}/labels", {"labels": [STALLED]})
        if not current(finish=True):
            return
        request("POST", path, {"body": stalled})


def stalled_notice(body):
    return re.fullmatch(re.escape(STALL) + rf"\n@{LOGIN_PATTERN} #([1-9]\d*) stopped after two red CI rounds"
                        r"\. Please review the failed checks\.", body)


def stalled_changes(repo, comments, start, end):
    # Read unedited, typed notices. Never quote arbitrary comment bodies in the digest.
    stalled = set()
    for c in comments:
        if not _owned(c) or not start <= _time(c["created_at"]) < end:
            continue
        match = stalled_notice(c["body"])
        if match and c["issue_url"] == f"https://api.github.com/repos/{repo}/issues/{match[1]}":
            stalled.add(int(match[1]))
    return stalled


def merged_changes(request, start, end):
    digest = []
    for listed in pages(request, "pulls?state=closed&base=main&sort=updated&direction=desc"):
        if _time(listed["updated_at"]) < start:
            break
        if not listed["merged_at"] or not start <= _time(listed["merged_at"]) < end:
            continue
        n = listed["number"]
        if type(n) is not int or n < 1:
            raise ValueError("Invalid PR number")
        pr = request("GET", f"pulls/{n}")
        if not pr["merged"] or pr["base"]["ref"] != "main" or pr["merged_at"] != listed["merged_at"]:
            raise ValueError("Inconsistent merge evidence")
        files = list(pages(request, f"pulls/{n}/files"))
        if len(files) != pr["changed_files"]:
            raise ValueError("Incomplete merged file inventory")
        paths = {f["filename"] for f in files}
        paths.update(f["previous_filename"] for f in files if f["status"] == "renamed")
        summary = categories(paths)
        if summary:
            digest.append((n, summary))
    return sorted(digest)
