"""Count human activity from GitHub records. Partial evidence never means zero."""

from datetime import timedelta, timezone
from functools import cache
import json
import os
import re
from urllib.parse import urlencode

from . import decision_inbox, decisions, owner_identity
from .canary_evidence import assigned
from .watchdog import BOT_ID, COPILOT_ID, api, run


def _dispatch_runs(repo, end):
    fmt = "%Y-%m-%dT%H:%M:%SZ"
    query = urlencode({"created": f"{end-timedelta(hours=72):{fmt}}..{end-timedelta(seconds=1):{fmt}}",
                       "event": "workflow_dispatch", "per_page": 100})
    seen, total = set(), None
    for page in range(1, 11):
        batch = api(f"repos/{repo}/actions/runs?{query}&page={page}")
        count, rows = batch["total_count"], batch["workflow_runs"]
        if (type(count) is not int or not 0 <= count <= 1000 or total not in (None, count)
                or not isinstance(rows, list) or len(rows) != min(100, count - len(seen))):
            raise ValueError("incomplete dispatch history")
        total = count
        for row in rows:
            key = decisions.identifier(row)
            if row["event"] != "workflow_dispatch" or key in seen:
                raise ValueError("ambiguous dispatch history")
            seen.add(key)
            yield row
        if len(seen) == total:
            return
    raise ValueError("truncated dispatch history")


def recent_human_dispatches(repo, end):
    try:
        humans = 0
        for row in _dispatch_runs(repo, end.astimezone(timezone.utc).replace(microsecond=0)):
            if row["path"].startswith(".github/workflows/factory-"):
                actor = row["actor"]
                if actor["type"] == "User" and decisions.identifier(actor):
                    humans += 1
                elif (actor["type"], actor["id"]) != ("Bot", BOT_ID):
                    return None
        return humans
    except (OSError, KeyError, TypeError, AttributeError, RuntimeError, ValueError):
        return None


def _people():
    owner = owner_identity.owner_login()
    allowed = json.loads(os.environ.get("FACTORY_ALLOWED_AUTHORS", json.dumps([owner])))
    if not isinstance(allowed, list) or not allowed or not all(
        isinstance(login, str) and re.fullmatch(owner_identity.LOGIN_PATTERN, login) for login in allowed
    ):
        raise ValueError("invalid actor configuration")
    people = {owner: owner_identity.owner_id(lambda login: api(f"users/{login}"))}
    for login in {name.lower() for name in allowed} - {owner}:
        actor = api(f"users/{login}")
        if actor["login"].lower() != login or actor["type"] != "User":
            raise ValueError("unverified coordinator")
        people[login] = decisions.identifier(actor)
    if len(set(people.values())) != len(people):
        raise ValueError("ambiguous coordinator")
    return people


def _human(actor, people):
    key = decisions.identifier(actor)
    name = actor["login"].lower()
    if not name or actor["type"] not in ("User", "Bot"):
        raise ValueError("unattributed event")
    if key in people.values() or name in people:
        if people.get(name) != key or actor["type"] != "User":
            raise ValueError("actor identity changed")
        return True
    return False


def _answers(repo):
    inbox = cache(lambda: decision_inbox.find_inbox(repo))
    comments = cache(lambda number: decisions.comments(repo, number))

    def verified(row):
        if not decisions.immutable(row) or not decisions.owner(row):
            return False
        command = re.fullmatch(rf"/(?:decide|approve|reject|hold|question)(?: (?:{re.escape(repo)})?#([1-9]\d*))?"
                               r"(?: [ABC])?", row["body"].strip())
        if not command:
            return False
        source = re.fullmatch(rf"https://api.github.com/repos/{re.escape(repo)}/issues/([1-9]\d*)", row["issue_url"])
        if not source:
            raise ValueError("misbound issue comment")
        box = inbox()
        in_box = box and box["number"] == int(source[1])
        if bool(in_box) != bool(command[1]):
            return False
        number = int(command[1] or source[1])
        entries = comments(number)
        if not any(decisions.bot(e) and "Factory plan (v1)" in e["body"] for e in entries):
            return False
        plan, published = decisions.verified_plan(repo, number, entries)
        if not plan.decision_needed:
            return False
        cards = comments(box["number"]) if box else []
        live = [e for e in (cards if in_box else entries) if e["id"] == row["id"]]
        if len(live) != 1 or any(live[0][k] != row[k] for k in ("body", "created_at", "updated_at", "user", "issue_url")):
            raise ValueError("answer changed during verification")
        brief = decision_inbox.find_card(repo, number, published["id"], cards)
        legacy = brief is None
        if brief:
            # With both records present, ensure_card only validates; it cannot publish.
            if not any(decisions.bot(e) and "<!-- factory-inbox:v1:" in e["body"] for e in entries):
                return False
            decision_inbox.ensure_card(repo, box, {"number": number}, plan, published["id"], entries, cards)
        elif in_box or not (brief := decisions.legacy_brief(entries, plan, published)):
            return False
        answer = decisions.latest_answer(repo, number, [] if in_box else [row], [row] if in_box else [],
                                         [], plan, published, brief, legacy=legacy)
        return answer is not None and answer.choice in ("A", "B", "C", "hold", "question", "reject", "recommendation")
    return verified


def _edited_by_human(row, start, end, people, kind):
    # REST identifies the original author, not the editor. Older comments can
    # be edited inside the window, including by someone other than their author.
    query = "query($id:ID!,$cursor:String){node(id:$id){... on " + kind + """ {
      updatedAt userContentEdits(first:100,after:$cursor){totalCount pageInfo{endCursor hasNextPage}
      nodes{id editedAt editor{__typename login ... on User{databaseId} ... on Bot{databaseId}}}}}}}"""
    seen, cursors, total, latest, human = set(), set(), None, None, False
    cursor = []
    while True:
        response = json.loads(run("api", "graphql", "-f", "query=" + query, "-f", "id=" + row["node_id"], *cursor))
        node = response["data"]["node"]
        if response.get("errors") or decisions.timestamp(node["updatedAt"]) != decisions.timestamp(row["updated_at"]):
            raise ValueError("comment changed during verification")
        page = node["userContentEdits"]
        count = page["totalCount"]
        if type(count) is not int or count < 1 or total not in (None, count):
            raise ValueError("incomplete edit history")
        total = count
        for edit in page["nodes"]:
            key, when = edit["id"], decisions.timestamp(edit["editedAt"])
            if not isinstance(key, str) or not key or key in seen:
                raise ValueError("ambiguous edit history")
            seen.add(key)
            latest = max(latest or when, when)
            if start <= when < end:
                actor = edit["editor"]
                human |= _human(dict(type=actor["__typename"], login=actor["login"], id=actor["databaseId"]), people)
        info = page["pageInfo"]
        if info["hasNextPage"] is False:
            if len(seen) != total or latest != decisions.timestamp(row["updated_at"]):
                raise ValueError("incomplete edit history")
            return human
        next_cursor = info["endCursor"]
        if info["hasNextPage"] is not True or not next_cursor or next_cursor in cursors:
            raise ValueError("incomplete edit history")
        cursors.add(next_cursor)
        cursor = ["-f", "cursor=" + next_cursor]


def _rows(path, field="id"):
    rows = api(path, paginate=True)
    if not isinstance(rows, list):
        raise ValueError("invalid inventory")
    seen = set()
    for row in rows:
        key = row[field]
        if type(key) is not int or key <= 0 or key in seen:
            raise ValueError("ambiguous inventory")
        seen.add(key)
        yield row


def recent_interventions(repo, end):
    """Distinct original owner/coordinator actions in [end - 72h, end), at GitHub's second resolution."""
    try:
        if end.utcoffset() is None:
            return None
        end = end.astimezone(timezone.utc)
        if end.microsecond:
            end = end.replace(microsecond=0) + timedelta(seconds=1)
        start = end - timedelta(hours=72)
        people, verified = _people(), _answers(repo)
        total = 0
        for row in _dispatch_runs(repo, end):
            if not start <= decisions.timestamp(row["created_at"]) < end:
                return None
            total += _human(row["actor"], people)
        # "since" is strictly after the last update, not inclusive of creation.
        since = urlencode({"since": (start - timedelta(seconds=1)).isoformat()})
        base = f"repos/{repo}"
        for issue in _rows(f"{base}/issues?state=all&{since}&per_page=100", "number"):
            number = issue["number"]
            events = list(_rows(f"{base}/issues/{number}/events?per_page=100"))
            copilot = [row for row in events if row["event"] in ("assigned", "unassigned")
                       and decisions.identifier(row["assignee"]) == COPILOT_ID]
            for row in events:
                event = row["event"]
                if not isinstance(event, str) or not event:
                    return None
                when = decisions.timestamp(row["created_at"])
                if not start <= when < end:
                    continue
                if event == "comment_deleted":
                    return None  # The deleted content and author may no longer be readable.
                if event in {"assigned", "unassigned", "labeled", "unlabeled"} and _human(row["actor"], people):
                    if (event == "assigned" and copilot == [row] and "pull_request" not in issue
                            and row["actor"]["id"] == people[owner_identity.owner_login()]
                            and assigned(repo, number, when)):
                        continue
                    total += 1
        for path, kind in (("issues", "IssueComment"), ("pulls", "PullRequestReviewComment")):
            for row in _rows(f"{base}/{path}/comments?{since}&per_page=100"):
                created, updated = (decisions.timestamp(row[k]) for k in ("created_at", "updated_at"))
                if updated < created:
                    return None
                if start <= created < end and _human(row["user"], people) and not (path == "issues" and verified(row)):
                    total += 1
                elif updated > created and updated >= start and _edited_by_human(row, start, end, people, kind):
                    total += 1
        return total
    except (OSError, KeyError, TypeError, AttributeError, OverflowError, RuntimeError, ValueError):
        return None
