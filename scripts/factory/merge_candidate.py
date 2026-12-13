"""Elect one merge candidate. The serialized watchdog records intent before any App write."""

from datetime import datetime, timedelta, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import sys

from scripts.factory import watchdog as wd


MARKER = "<!-- factory-merge-candidate:v1 "
WINDOW = timedelta(hours=1)
NONE = {"candidate": "", "head": "", "base": "", "update": "false"}
RED = {"FAILURE", "ERROR", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE", "CANCELLED", "STALE"}


def sha(value):
    return isinstance(value, str) and re.fullmatch(r"[a-f0-9]{40}", value) is not None


def number(value):
    return isinstance(value, str) and re.fullmatch(r"[1-9][0-9]*", value) is not None


def main_sha(repo):
    value = wd.api(f"repos/{repo}/git/ref/heads/main")["object"]["sha"]
    if not sha(value):
        raise ValueError("invalid main SHA")
    return value


def wake(repo, name, event, base):
    if name in {"schedule", "workflow_dispatch"}:
        return True
    run = event.get("workflow_run") or {}
    if (name != "workflow_run" or event.get("action") != "completed" or
            run.get("name") not in {"CI", "CI iOS"} or run.get("status") != "completed" or
            (run.get("head_repository") or {}).get("full_name") != repo or not sha(run.get("head_sha"))):
        return False
    if run.get("event") == "push":
        return run.get("head_branch") == "main" and run["head_sha"] == base
    # A closed PR or superseded head may wake the live queue; its CI result grants no authority.
    return run.get("event") == "pull_request"


def checks(repo, n):
    # --required includes legacy commit statuses and rules beyond ci-core / ci-ios.
    result = wd.transport.command(
        ["gh", "pr", "checks", n, "--repo", repo, "--required", "--json", "name,state"],
        capture_output=True, text=True,
    )
    if (result.returncode == 1 and not result.stdout.strip() and
            re.match(r"no (required )?checks reported on ", result.stderr)):
        return False, 0
    if result.returncode not in (0, 1, 8) or not result.stdout.strip():
        raise wd.GitHubOperationError("could not read required checks")
    rows = json.loads(result.stdout)
    if not isinstance(rows, list) or not all(isinstance(row["state"], str) for row in rows):
        raise ValueError("invalid required checks")
    return any(row["state"] in RED for row in rows), sum(row["state"] == "SUCCESS" for row in rows)


def journal(repo):
    issues = wd.api(f"repos/{repo}/issues?state=open&per_page=100", paginate=True)
    reports = [issue for issue in issues if "pull_request" not in issue and issue["user"]["id"] == wd.BOT_ID
               and wd.REPORT_MARKER in (issue.get("body") or "")]
    if not reports:
        return None, {}
    if len(reports) != 1:
        raise ValueError("ambiguous watchdog report")
    report = reports[0]
    wd.report_state(report["body"])
    path = f"repos/{repo}/issues/{report['number']}/comments"
    comments = wd.api(f"{path}?per_page=100", paginate=True)
    matches = [c for c in comments if c["user"]["id"] == wd.BOT_ID and (c.get("body") or "").startswith(MARKER)]
    if not matches:
        return path, {}
    if len(matches) != 1:
        raise ValueError("ambiguous candidate journal")
    comment = matches[0]
    line = comment["body"].splitlines()[0]
    if not line.endswith(" -->"):
        raise ValueError("invalid candidate journal")
    state = json.loads(line[len(MARKER):-4])
    if (not sha(state["base"]) or state["candidate"] and
            not (number(state["candidate"]) and sha(state["head"])) or
            not all(number(n) and sha(head) for n, head in state["reserved"].items())):
        raise ValueError("invalid candidate journal")
    return f"repos/{repo}/issues/comments/{comment['id']}", state


def save(repo, path, record, *, verify_main=False):
    if verify_main and main_sha(repo) != record["base"]:
        return False
    if path is None:
        body = f"{wd.REPORT_MARKER}\n{wd.STATE_MARKER}{{}} -->\n\nNo stalled work."
        issue = json.loads(wd.write_json(f"repos/{repo}/issues", "POST", {"title": "Factory stalled work", "body": body}))
        if issue["user"]["id"] != wd.BOT_ID or issue["body"] != body:
            raise ValueError("unverified watchdog report")
        path = f"repos/{repo}/issues/{issue['number']}/comments"
        if verify_main and main_sha(repo) != record["base"]:
            return False
    text = "Merge candidate: " + ("#" + record["candidate"] if record["candidate"] else "none") + "."
    if record["candidate"] in record["reserved"]:
        text += " Branch update reserved."
    if record["timeouts"]:
        text += " Timed out: " + ", ".join("#" + n for n in sorted(record["timeouts"], key=int)) + "."
    body = MARKER + json.dumps(record, sort_keys=True, separators=(",", ":")) + " -->\n\n" + text
    comment = json.loads(wd.write_json(path, "POST" if path.endswith("/comments") else "PATCH", {"body": body}))
    if comment["user"]["id"] != wd.BOT_ID or comment["body"] != body:
        raise ValueError("unverified watchdog receipt")
    return True


def identity(pull, repo, allowed, head):
    return wd.update_candidate(pull, repo, allowed, require_armed=False) and pull["head"]["sha"] == head


def run_id():
    return [os.environ.get("GITHUB_RUN_ID", ""), os.environ.get("GITHUB_RUN_ATTEMPT", "")]


def journal_revision(repo, path, state):
    data = json.dumps([repo, path, state], sort_keys=True, separators=(",", ":")).encode()
    return hashlib.sha256(data).hexdigest()


def record(repo, proposal):
    path, old = journal(repo)
    if proposal["before"] != journal_revision(repo, path, old) or proposal["run"] != run_id():
        return False
    state = proposal["state"]
    n = state["candidate"]
    if n:
        if not number(n) or not sha(state["head"]):
            raise ValueError("invalid proposed candidate")
        live = wd.api(f"repos/{repo}/pulls/{n}")
        allowed = {proposal["login"]} if proposal["login"] else set()
        if not identity(live, repo, allowed, state["head"]):
            return False
    return save(repo, path, state, verify_main=True)


def release(repo, n, head, base):
    if not number(n) or not sha(head) or not sha(base):
        raise ValueError("invalid reservation identity")
    path, state = journal(repo)
    if (state and (state["candidate"], state["head"], state["base"]) == (n, head, base) and
            state["reserved"].get(n) == head and state["lease"] == run_id()):
        del state["reserved"][n]
        state["lease"] = None
        save(repo, path, state)


def elect(repo, allowed, nominees, name, event, now, *, tick=False, skipped=None, prepare_skipped=()):
    base = main_sha(repo)
    if not tick and not wake(repo, name, event, base):
        return NONE
    path, old = journal(repo)
    pulls = wd.api(f"repos/{repo}/pulls?state=open&base=main&per_page=100", paginate=True)
    opened = {str(p["number"]): p["head"]["sha"] for p in pulls}
    same_base = old.get("base") == base
    reserved = {n: head for n, head in old.get("reserved", {}).items() if same_base and opened.get(n) == head}
    timeouts = {n: item for n, item in old.get("timeouts", {}).items() if
                same_base and opened.get(n) == item[0] and wd.age(now, item[1]) < WINDOW}
    previous = old.get("candidate")
    if previous in prepare_skipped:
        return NONE  # Missing evidence must not evict the incumbent.
    choices = {}
    stale = False
    incumbent_stale = False
    skipped = skipped or wd.Skipped()

    def inspect(row):
        nonlocal stale, incumbent_stale
        n, head = str(row["number"]), row["head"]
        pull = wd.api(f"repos/{repo}/pulls/{n}")
        if not wd.update_candidate(pull, repo, allowed, require_armed=False):
            return
        if opened.get(n) != head or pull["head"]["sha"] != head:
            skipped.reason(row["number"], "stale_revision")
            if n == previous:
                incumbent_stale = True
            stale = True
            return
        red, passed = checks(repo, n)
        if red:
            skipped.reason(row["number"], "checks_failed")
            if not identity(wd.api(f"repos/{repo}/pulls/{n}"), repo, allowed, head):
                if n == previous:
                    incumbent_stale = True
                stale = True
            return
        comparison = wd.api(f"repos/{repo}/compare/{base}...{head}")
        behind = comparison["behind_by"] > 0
        wd.timestamp(pull["created_at"])
        choices[n] = (pull, behind, passed)

    skipped.scan(({"number": int(n), "head": head} for n, head in nominees.items()), inspect, "elect")
    if incumbent_stale or previous in skipped.items:
        return NONE
    if previous in choices:
        pull, _, passed = choices[previous]
        if (same_base and old["head"] == pull["head"]["sha"] and passed <= old["passed"] and
                wd.age(now, old["since"]) >= WINDOW):
            timeouts[previous] = [old["head"], now.isoformat()]

    def rank(n):
        pull, behind, _ = choices[n]
        armed = pull.get("auto_merge") is not None
        return (n != previous, not (armed and not behind), not armed, wd.timestamp(pull["created_at"]), int(n))

    eligible = (n for n in choices if n not in timeouts)
    selected = min(eligible, key=rank, default="")
    for n in choices:
        if n != selected:
            skipped.reason(int(n), "merge_timeout" if n in timeouts else "merge_waiting")
    if not selected and not previous and (stale or skipped.items):
        return NONE
    result = dict(NONE, valid="true")
    since = None
    passed = 0
    lease = None
    if selected:
        head = nominees[selected]
        pull, behind, passed = choices[selected]
        live = wd.api(f"repos/{repo}/pulls/{selected}")
        if not identity(live, repo, allowed, head):
            skipped.reason(int(selected), "stale_revision")
            return NONE
        since = now.isoformat()
        if same_base and selected == previous and head == old["head"] and passed <= old["passed"]:
            since, passed = old["since"], old["passed"]
        result.update(candidate=selected, head=head, base=base)
        if same_base and selected == previous and head == old["head"]:
            lease = old["lease"]
        if (behind and live["mergeable"] is True and live["mergeable_state"] == "behind" and
                reserved.get(selected) != head):
            reserved[selected] = head
            lease = run_id()
            result["update"] = "true"

    if main_sha(repo) != base:
        if selected:
            skipped.reason(int(selected), "stale_revision")
        return NONE
    state = dict(candidate=selected, head=result["head"], base=base, since=since, passed=passed,
                 reserved=reserved, lease=lease, timeouts=timeouts)
    if (old or selected) and state != old:
        login = live["user"]["login"] if selected and live["user"]["login"] in allowed else None
        proposal = {"state": state, "login": login, "before": journal_revision(repo, path, old), "run": run_id()}
        result["record"] = json.dumps(proposal, sort_keys=True, separators=(",", ":"))
    return result


def main():
    repo = os.environ["GH_REPO"]
    if sys.argv[1:] == ["--record"]:
        if record(repo, json.loads(os.environ["QUEUE_RECORD"])):
            with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
                print("recorded=true", file=output)
        return
    if sys.argv[1:] == ["--release"]:
        release(repo, os.environ["CANDIDATE"], os.environ["CANDIDATE_HEAD"], os.environ["CANDIDATE_BASE"])
        return
    if sys.argv[1:]:
        raise ValueError("unexpected election arguments")
    allowed = json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"])
    nominees = json.loads(os.environ["NOMINEES"])
    if not isinstance(allowed, list) or not allowed or not all(isinstance(login, str) for login in allowed):
        raise ValueError("invalid allowed authors")
    if not isinstance(nominees, dict) or not all(number(n) and sha(head) for n, head in nominees.items()):
        raise ValueError("invalid nominations")
    name = os.environ["GITHUB_EVENT_NAME"]
    tick = os.environ.get("FACTORY_TICK") == "true"
    event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text()) if not tick and name == "workflow_run" else {}
    skipped = wd.Skipped()
    result = elect(repo, set(allowed), nominees, name, event, datetime.now(timezone.utc),
                   tick=tick, skipped=skipped, prepare_skipped=os.environ.get("PREPARE_SKIPPED", "").split())
    skipped.output()
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        for key, value in result.items():
            print(f"{key}={value}", file=output)


if __name__ == "__main__":
    try:
        main()
    except (OSError, KeyError, TypeError, ValueError, wd.GitHubOperationError) as error:
        sys.exit(f"Candidate election failed: {wd.error_description(error)}")
    finally:
        wd.transport.output()
