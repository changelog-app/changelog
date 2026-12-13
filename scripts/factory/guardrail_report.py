"""Reconcile merged guardrail PRs and the previous complete week's digest."""

from datetime import datetime, timedelta, timezone
import json
import os
import re
import subprocess
import sys

from .diff_inventory import classify
from .owner_identity import LOGIN_PATTERN, owner_login
from .smoke_identity import recovery_pull


BOT = 41898282
CI = {".github/workflows/ci.yml", ".github/workflows/ci-ios.yml"}
ROUND = re.compile(r"<!-- factory-ci-round:v1:([1-9]\d*):([a-f0-9]{40}):([1-9]\d*) -->")
STALL = "<!-- factory-ci-stall:v1 -->"
ALLOWLIST = {"tests/test_assignment_isolation.py", ".github/workflows/factory-assign.yml",
             ".github/workflows/factory-canary.yml", ".github/workflows/factory-dependabot.yml"}


def api(method, path, body=None):
    cmd = ["gh", "api", "--method", method, f"repos/{os.environ['GITHUB_REPOSITORY']}/{path}"]
    if body is not None:
        cmd += ["--input", "-"]
    result = subprocess.run(cmd, input=json.dumps(body) if body is not None else None, text=True,
                            capture_output=True, timeout=60, check=False)
    if result.returncode:
        raise RuntimeError("Guardrail reporting API unavailable")
    return json.loads(result.stdout)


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
        if not classify([("M", p)])["control_plane"]:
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


def record_red(request, event, repo, allowed):
    """Record each red head/attempt once across both CI workflows."""
    run = event["workflow_run"]
    if (run["event"] != "pull_request" or run["path"] not in CI or
            run["conclusion"] not in {"failure", "timed_out", "action_required"} or
            run["head_repository"]["full_name"] != repo):
        return
    head, attempt = run["head_sha"], run["run_attempt"]
    if not re.fullmatch("[a-f0-9]{40}", head) or type(attempt) is not int or attempt < 1:
        raise ValueError("Invalid run metadata")
    pulls = [p for p in pages(request, f"commits/{head}/pulls") if p["state"] == "open" and
             p["head"]["sha"] == head and p["base"]["ref"] == "main" and
             p["head"]["repo"]["full_name"] == p["base"]["repo"]["full_name"] == repo]
    if len(pulls) != 1:
        return
    pr = pulls[0]
    if (pr["user"]["id"] not in {198982749, 49699333} and
            pr["user"]["login"] not in allowed and not recovery_pull(pr)):
        return
    n = pr["number"]
    if type(n) is not int or n < 1:
        raise ValueError("Invalid PR number")
    path = f"issues/{n}/comments"
    comments = [c["body"] for c in pages(request, path) if _owned(c)]
    seen = {m.groups()[1:] for c in comments if (m := ROUND.fullmatch(c)) and m[1] == str(n)}
    key = (head, str(attempt))
    stalled = f"{STALL}\n@{owner_login()} #{n} stopped after two red CI rounds. Please review the failed checks."
    if any((match := stalled_notice(c)) and match[1] == str(n) for c in comments):
        return
    if len(seen) < 2 and key not in seen:
        request("POST", path, {"body": f"<!-- factory-ci-round:v1:{n}:{head}:{attempt} -->"})
        seen.add(key)
    if len(seen) >= 2:
        request("POST", f"issues/{n}/labels", {"labels": ["needs:decision"]})
        request("POST", path, {"body": stalled})


def stalled_notice(body):
    return re.fullmatch(re.escape(STALL) + rf"\n@{LOGIN_PATTERN} #([1-9]\d*) stopped after two red CI rounds"
                        r"\. Please review the failed checks\.", body)


def stalled_changes(comments, start, end):
    # Read unedited, typed notices. Never quote arbitrary comment bodies in the digest.
    stalled = set()
    for c in comments:
        if not _owned(c) or not start <= _time(c["created_at"]) < end:
            continue
        match = stalled_notice(c["body"])
        if match and c["issue_url"].endswith("/issues/" + match[1]):
            stalled.add(int(match[1]))
    return stalled


def report(request, now, *, dry_run=False):
    end = now.replace(hour=0, minute=0, second=0, microsecond=0) - timedelta(days=now.weekday())
    start = end - timedelta(days=7)
    digest = []
    for listed in pages(request, "pulls?state=closed&base=main&sort=updated&direction=desc"):
        if _time(listed["updated_at"]) < start:
            break
        if not listed["merged_at"] or not start <= _time(listed["merged_at"]) <= now:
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
        if not summary:
            continue
        marker = f"<!-- factory-guardrail:merged:v1:{n} -->\n"
        suffix = f" #{n} changed {summary} on main."
        body = f"{marker}@{owner_login()}{suffix}"
        old_notice = re.escape(marker) + rf"@{LOGIN_PATTERN}" + re.escape(suffix)
        if not any(_owned(c) and re.fullmatch(old_notice, c["body"])
                   for c in pages(request, f"issues/{n}/comments")) and not dry_run:
            request("POST", f"issues/{n}/comments", {"body": body})
        if _time(pr["merged_at"]) < end:
            digest.append((n, summary))
    stalled = stalled_changes(pages(request, f"issues/comments?since={start:%Y-%m-%dT%H:%M:%SZ}"), start, end)
    if not digest and not stalled:
        return
    title = f"Guardrail changes for the week of {start.date()}"
    marker = f"<!-- factory-guardrail:weekly:v1:{start.date()} -->"
    # Issue updated_at also changes on comments. Authenticate creator and exact issue marker instead.
    recent = pages(request, f"issues?state=all&creator=github-actions%5Bbot%5D&since={end:%Y-%m-%dT%H:%M:%SZ}")
    if not any(i["user"]["id"] == BOT and "pull_request" not in i and i["title"] == title and
               (i["body"] or "").startswith(marker + "\n") for i in recent):
        rows = "\n".join(f"- #{n}: {summary}" for n, summary in sorted(digest))
        text = marker + "\n"
        if rows:
            text += f"Last week's guardrail changes:\n{rows}"
        if stalled:
            text += ("\n\n" if rows else "") + "Stopped after two red CI rounds: " + ", ".join(
                f"#{n}" for n in sorted(stalled)) + "."
        if not dry_run:
            request("POST", "issues", {"title": title, "body": text})


if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["--dry-run"]:
            report(api, datetime.now(timezone.utc), dry_run=True)
        elif sys.argv[1:]:
            raise ValueError("unknown option")
        elif os.environ["GITHUB_EVENT_NAME"] == "workflow_run":
            with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as file:
                record_red(api, json.load(file), os.environ["GITHUB_REPOSITORY"],
                           json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"]))
        else:
            report(api, datetime.now(timezone.utc))
    except Exception:
        sys.exit("Guardrail reporting incomplete.")
