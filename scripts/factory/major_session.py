"""Adapt approved Dependabot pull requests to the issue reservation controller."""

import hashlib
import json
import re
from urllib.parse import quote

from scripts.factory.watchdog import BOT_ID, COPILOT_ID, DEPENDABOT_ID


PENDING = "factory:major-pending"
READY = "factory:dependabot-ready"
RECENT_PULL = "pulls?state=all&sort=updated&direction=desc&per_page=1"


def trusted(author):
    return author.get("id") == DEPENDABOT_ID and author.get("login") == "dependabot[bot]"


def not_started(comment, sha, owner, issue_url):
    author = comment.get("user") or {}
    return (author.get("type") == "User" and (author.get("login") or "").lower() == owner.lower()
            and comment.get("issue_url") == issue_url and comment.get("created_at")
            and comment["created_at"] == comment.get("updated_at")
            and comment.get("body") == (
                f"Dependabot review not started for head `{sha}` after two launch attempts."
                f"\n\n<!-- factory-dependabot-not-started:v1:{sha} -->"))


def completed(comment, since):
    if (comment["user"]["id"] != COPILOT_ID or comment["created_at"] <= since
            or comment["created_at"] != comment["updated_at"]):
        return False
    lines = [line for line in comment["body"].splitlines() if not re.match(r"^\s*(>|$)", line)]
    return bool(lines and lines[-1] == "Factory major review complete.")


def load(api, repo, number, issue, timeline):
    pull = api(f"repos/{repo}/pulls/{number}")
    head, base = pull["head"], pull["base"]
    labels = sorted(label["name"] for label in pull["labels"])
    if (pull["number"] != number or not trusted(pull["user"]) or not trusted(issue["user"])
            or pull["state"] != "open" or pull["draft"] is not False
            or base["ref"] != "main" or base["repo"]["full_name"] != repo or head["repo"]["full_name"] != repo
            or not head["ref"] or not all(re.fullmatch(r"[a-f0-9]{40}", ref["sha"]) for ref in (head, base))
            or PENDING not in labels or READY in labels or labels != sorted(l["name"] for l in issue["labels"])
            or sorted(a["id"] for a in pull["assignees"]) != sorted(a["id"] for a in issue["assignees"])):
        return None
    comments = [r for r in timeline if r["event"] == "commented"]
    marker = f"<!-- factory-dependabot-major:v1:{head['sha']} -->"
    receipts = [c for c in comments if c["user"]["id"] == BOT_ID and c["body"] == marker]
    if (len(receipts) != 1 or receipts[0]["issue_url"] != issue["url"]
            or not re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", receipts[0]["created_at"])
            or receipts[0]["created_at"] != receipts[0]["updated_at"]
            or any(completed(c, receipts[0]["created_at"]) for c in comments)):
        return None
    return pull | {"approved_at": receipts[0]["created_at"]}


def only_replacements(pushes, forces, head, approval):
    """Prove the entire head transition, newest push first, through the approved SHA."""
    expected = head
    witnessed = set()
    for row in pushes:
        if (row["activity_type"] not in {"push", "force_push"} or not trusted(row.get("actor") or {})
                or row["timestamp"] >= approval or row["after"] != expected
                or not re.fullmatch(r"[a-f0-9]{40}", row["before"]) or row["before"] == row["after"]):
            return False
        expected = row["before"]
        if row["activity_type"] == "force_push":
            witnessed.add((row["after"], row["timestamp"]))
    for event in forces:
        if not trusted(event.get("actor") or {}) or event["created_at"] >= approval:
            return False
        if not any(event.get("commit_id") == sha or (not event.get("commit_id") and event["created_at"] == when)
                   for sha, when in witnessed):
            return False
    return bool(pushes)


def fence(api, repo, pull, timeline):
    # The checkout-free assignment job computes the same digest from live API fields.
    ref = pull["head"]["ref"]
    child = api(f"repos/{repo}/pulls?state=all&base={quote(ref, safe='')}&per_page=1")
    if not isinstance(child, list) or child:
        return None
    marks = []
    for path in ("activity?per_page=1", RECENT_PULL):
        rows = api(f"repos/{repo}/{path}")
        if not isinstance(rows, list) or len(rows) > 1:
            raise ValueError("invalid repository watermark")
        marks.append([(r["id"], r.get("updated_at"), (r.get("head") or {}).get("sha")) for r in rows])
    facts = [pull["number"], pull["base"]["sha"], ref, pull["head"]["sha"], pull["updated_at"],
             sorted(l["name"] for l in pull["labels"]), sorted(a["id"] for a in pull["assignees"]), marks,
             [(r["event"], r.get("id"), r.get("created_at"), r.get("updated_at"),
               r.get("commit_id"), r.get("sha")) for r in timeline]]
    return hashlib.sha256(json.dumps(facts, separators=(",", ":")).encode()).hexdigest()
