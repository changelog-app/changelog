"""Verify a bot's parking notice against live state in the same repository."""

import re
import sys

from scripts.factory.watchdog import BOT_ID, COPILOT_ID, api, metric, run


PARKED = "factory:parked"
BOTS = {BOT_ID, COPILOT_ID}


def session_notice(reason, event_id, cycle, retry_date):
    condition = (f"retry on {retry_date} UTC" if cycle <= 2 else
                 "the owner reviews this issue; both dated retries have been used")
    return (f"Parked: {reason}\nResume when: {condition}.\n"
            f"<!-- factory-parked:v1:{event_id} -->")


def _record(repo, number, comments):
    events = api(f"repos/{repo}/issues/{number}/events?per_page=100", paginate=True)
    changes = [event for event in events if event["event"] in {"labeled", "unlabeled"}
               and event["label"]["name"] == PARKED]
    if not changes:
        return None
    latest = max(changes, key=lambda event: (event["created_at"], event["id"]))
    if latest["event"] != "labeled" or (latest.get("actor") or {}).get("id") not in BOTS:
        return None
    marker = f"<!-- factory-parked:v1:{latest['id']} -->"
    notices = [c for c in comments if (c.get("user") or {}).get("id") in BOTS and marker in c["body"]]
    if (len(notices) != 1 or notices[0]["created_at"] != notices[0]["updated_at"] or
            notices[0]["created_at"] < latest["created_at"]):
        return None
    match = re.fullmatch(
        r"Parked: [^\n]+\nResume when: (issue #([1-9][0-9]*) is completed|"
        r"the owner answers plan comment ([1-9][0-9]*))\.\n" + re.escape(marker),
        notices[0]["body"].strip(),
    )
    if match:
        kind, target = ("issue", int(match[2])) if match[2] else ("decision", int(match[3]))
        return kind, target, latest["id"]
    return None


def condition(repo, number, comments):
    record = _record(repo, number, comments)
    return record[:2] if record else None


def decision_event(repo, number, comments, plan_id):
    record = _record(repo, number, comments)
    return record[2] if record and record[:2] == ("decision", plan_id) else None


def decision_matches(repo, number, comments, plan_id, *, event_id=None):
    current = decision_event(repo, number, comments, plan_id)
    return current is not None and (event_id is None or current == event_id)


def resume(repo, issue, allowed):
    labels = {label["name"] for label in issue["labels"]}
    if ("pull_request" in issue or issue["user"]["login"].casefold() not in allowed or
            PARKED not in labels or "factory:halt" in labels):
        return
    number = issue["number"]
    path = f"repos/{repo}/issues/{number}"
    comments = api(f"{path}/comments?per_page=100", paginate=True)
    recorded = condition(repo, number, comments)
    if not recorded:
        return
    kind, target = recorded
    if kind == "decision":
        # Only the serialized decisions controller sees both inbox and source evidence.
        return "decision"
    dependency = api(f"repos/{repo}/issues/{target}")
    if (dependency["repository_url"] != f"https://api.github.com/repos/{repo}" or
            dependency["number"] != target or "pull_request" in dependency or dependency["state"] != "closed" or
            dependency.get("state_reason") != "completed"):
        return
    live = api(path)
    live_labels = {label["name"] for label in live["labels"]}
    if (live["state"] == "open" and live["updated_at"] == issue["updated_at"] and
            PARKED in live_labels and "factory:halt" not in live_labels):
        run("api", "--method", "DELETE", f"{path}/labels/factory%3Aparked")
        metric("issue_unparked", number)
        return "unparked"


def sweep(repo, allowed):
    issues = api(f"repos/{repo}/issues?state=open&labels=factory%3Aparked&per_page=100", paginate=True)
    allowed = {login.casefold() for login in allowed}
    failed = decisions_pending = False
    for issue in issues:
        try:
            if resume(repo, issue, allowed) == "decision":
                decisions_pending = True
        except (KeyError, TypeError, ValueError, RuntimeError):
            print(f"Parking check failed for issue #{issue['number']}.", file=sys.stderr)
            failed = True
    if decisions_pending:
        run("workflow", "run", "factory-decisions.yml", "--repo", repo, "--ref", "main")
    if failed:
        raise RuntimeError("parked issue reconciliation incomplete")
