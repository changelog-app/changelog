"""Release stuck reservations; only the isolated assignment controller may assign."""

from datetime import datetime, timedelta
from email.utils import parsedate_to_datetime
import hashlib
import io
import json
import os
import re
import time
from urllib.parse import quote

from scripts.factory import major_session
from scripts.factory.owner_identity import is_owner
from scripts.factory.parking import PARKED, session_notice
from scripts.factory.planner import parse_comment, revision
from scripts.factory.sweep_transport import request_headers, transport
from scripts.factory.watchdog import BOT_ID, COPILOT_ID, ITEM_ERRORS, api, api_pages, run, write_json


MARKER = "<!-- factory-session:v1:"
REASONS = {
    "waiting": "Copilot did not start within 30 minutes.",
    "running": "Copilot ran for more than 60 minutes without finishing.",
    "finished": "Copilot finished without a pull request or push.",
    "stale": "No Copilot session, pull request or push activity for more than 24 hours.",
}
STOPS = {"factory:halt", "factory:rejected", "needs:decision", "factory:blocked", "blocked"}
LINKS = """query($owner:String!,$name:String!,$number:Int!){repository(owner:$owner,name:$name){
ref(qualifiedName:"refs/heads/main"){target{oid}}
issue(number:$number){closedByPullRequestsReferences(first:100,includeClosedPrs:true){totalCount nodes{number state closedAt}}}}}"""
RECENT_PULL = "pulls?state=all&sort=updated&direction=desc&per_page=1"


class Unverifiable(ValueError):
    """Fixed diagnostic only; never expose remote text."""


def stamp(value):
    if not re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", value):
        raise ValueError("invalid server timestamp")
    return datetime.fromisoformat(value.replace("Z", "+00:00"))


def positive(value):
    if type(value) is not int or value <= 0:
        raise ValueError("invalid identifier")
    return value


def order(event):
    return stamp(event["created_at"]), positive(event["id"])


def ordered(rows):
    # Pagination can repeat a row when the live timeline moves between pages.
    by_id = {}
    for row in rows:
        if by_id.setdefault(positive(row["id"]), row) != row:
            raise ValueError("conflicting timeline entries")
    return sorted(by_id.values(), key=order)


def intent(mode, event, reason):
    return f"{REASONS[reason]}\n{MARKER}{mode}:{event}:{reason} -->"


def history(timeline, issue_url):
    records = {}
    for row in timeline:
        if (row["event"] != "commented" or row["user"]["id"] != BOT_ID or
                MARKER not in row["body"]):
            continue
        match = re.search(re.escape(MARKER) + r"(retry|park):([1-9]\d*):(waiting|running|finished|stale) -->$", row["body"])
        if (not match or row["issue_url"] != issue_url or row["created_at"] != row["updated_at"] or
                row["body"] != intent(match[1], int(match[2]), match[3])):
            raise ValueError("invalid recovery record")
        key = (match[1], int(match[2]))
        if key in records:
            raise ValueError("duplicate recovery record")
        records[key] = (match[3], row)
    return records


def current_plan(issue, timeline):
    entries = [r for r in timeline if r["event"] == "commented" and r["user"]["id"] == BOT_ID]
    plans = [r for r in entries if "Factory plan (v1)" in r["body"]]
    title, body = revision(issue)
    receipts = [r for r in entries if r["body"] == f"<!-- factory-input:v2:{title}:{body} -->"]
    if (len(plans) != 1 or len(receipts) != 1 or any(r["issue_url"] != issue["url"] or
            r["created_at"] != r["updated_at"] for r in [plans[0], receipts[0]])):
        raise Unverifiable("no immutable plan bound to the current issue")
    parse_comment(plans[0]["body"])
    return not any(r["event"] == "commented" and is_owner(r["user"])
                   and r["body"].strip() == "/reject" and stamp(r["created_at"]) >= stamp(plans[0]["created_at"])
                   for r in timeline)


def classify(assignment, timeline, now, observation=None, *, stale=False):
    states = ordered(row for row in timeline if row["event"] in {"copilot_work_started", "copilot_work_finished"})
    after = []
    for row in states:
        if order(row) <= order(assignment):
            continue
        if (row.get("performed_via_github_app") or {}).get("id") != 1143301 or order(row)[0] > now:
            raise Unverifiable("unverified Copilot session event")
        after.append(row)
    since = observation or order(assignment)[0]
    if not after:
        if stale and now - since > timedelta(hours=24):
            return "stale"
        return "waiting" if now - since >= timedelta(minutes=30) else None
    sequence = [r["event"] for r in after]
    if sequence not in (["copilot_work_started"], ["copilot_work_started", "copilot_work_finished"]):
        raise Unverifiable("ambiguous Copilot session timeline")
    latest = after[-1]
    if stale and now - max(since, order(latest)[0]) > timedelta(hours=24):
        return "stale"
    if latest["event"] == "copilot_work_finished":
        if observation and order(latest)[0] <= since:
            return "waiting" if now - since >= timedelta(minutes=30) else None
        return "finished"
    return "running" if now - max(since, order(latest)[0]) > timedelta(minutes=60) else None


def fence(repo, number, issue, timeline):
    """Same digest read independently by the isolated job immediately before assignment."""
    if "pull_request" in issue:
        pull = major_session.load(api, repo, number, issue, timeline)
        return major_session.fence(api, repo, pull, timeline) if pull else None
    owner, name = repo.split("/")
    response = json.loads(run("api", "graphql", "-f", "query=" + LINKS, "-f", "owner=" + owner,
                              "-f", "name=" + name, "-F", f"number={number}"))
    if response.get("errors"):
        raise ValueError("incomplete linked pull request evidence")
    source = response["data"]["repository"]
    sha = source["ref"]["target"]["oid"]
    refs = source["issue"]["closedByPullRequestsReferences"]
    count = refs["totalCount"]
    if not re.fullmatch(r"[a-f0-9]{40}", sha) or type(count) is not int or count != len(refs["nodes"]):
        raise ValueError("invalid repository evidence")
    assigned = max(stamp(r["created_at"]) for r in timeline if r["event"] == "assigned" and
                   r["assignee"]["id"] == COPILOT_ID)
    if any(pr["state"] not in {"CLOSED", "MERGED"} or not pr["closedAt"] or stamp(pr["closedAt"]) >= assigned
           for pr in refs["nodes"]):
        return None
    watermarks = []
    for path in ("activity?per_page=1", RECENT_PULL):
        rows = api(f"repos/{repo}/{path}")
        if not isinstance(rows, list) or len(rows) > 1:
            raise ValueError("invalid repository watermark")
        # Pull responses include viewer-specific fields. Bind only server facts.
        watermarks.append([(positive(row["id"]), row.get("updated_at"), (row.get("head") or {}).get("sha"))
                           for row in rows])
    facts = [sha, issue["state"], issue["user"]["login"], issue["updated_at"], sorted(l["name"] for l in issue["labels"]),
             sorted(a["id"] for a in issue["assignees"]), watermarks,
             sorted((pr["number"], pr["state"], pr["closedAt"]) for pr in refs["nodes"]),
             [(r["event"], r.get("id"), r.get("created_at"), r.get("updated_at"),
               r.get("commit_id"), r.get("sha")) for r in timeline]]
    return hashlib.sha256(json.dumps(facts, separators=(",", ":")).encode()).hexdigest()


def closing_issues(repo, number, sha):
    owner, name = repo.split("/")
    query = """query($owner:String!,$name:String!,$number:Int!){repository(owner:$owner,name:$name){
    pullRequest(number:$number){headRefOid closingIssuesReferences(first:100){
    totalCount nodes{number repository{nameWithOwner}}}}}}"""
    data = json.loads(run("api", "graphql", "-f", "query=" + query, "-f", "owner=" + owner, "-f", "name=" + name,
                          "-F", f"number={positive(number)}"))
    source = data["data"]["repository"]["pullRequest"]
    links = source["closingIssuesReferences"]
    if (data.get("errors") or source["headRefOid"] != sha or type(links["totalCount"]) is not int
            or links["totalCount"] != len(links["nodes"])):
        return None
    return {(n["repository"]["nameWithOwner"], positive(n["number"])) for n in links["nodes"]}


def unrelated_branch(repo, ref, number, pushed):
    if not ref.startswith("refs/heads/"):
        return False
    owner = repo.split("/")[0]
    branch = ref.removeprefix("refs/heads/")
    prs = api(f"repos/{repo}/pulls?state=all&head={quote(owner + ':' + branch, safe='')}&per_page=100", paginate=True)
    if len(prs) != 1:
        return False
    pr = prs[0]
    if pr["head"]["repo"]["full_name"] != repo or pr["head"]["ref"] != branch:
        return False
    sha = pr["head"]["sha"]
    if not re.fullmatch(r"[a-f0-9]{40}", sha) or not re.fullmatch(r"[a-f0-9]{40}", pushed):
        return False
    if pushed != sha:
        comparison = api(f"repos/{repo}/compare/{pushed}...{sha}?per_page=1")
        if comparison["status"] != "ahead" or comparison["merge_base_commit"]["sha"] != pushed:
            return False
    links = closing_issues(repo, pr["number"], sha)
    return bool(links) and all(repository == repo and n != number for repository, n in links)


def closing_clause(repo, number):
    return re.compile(rf"(?i)\b(?:fix(?:es|ed)?|clos(?:e|es|ed)|resolv(?:e|es|ed))\s+"
                      rf"(?:(?:{re.escape(repo)})?#|https://github\.com/{re.escape(repo)}/(?:issues|pull)/){number}\b")


def unrelated_mention(repo, number, source):
    n = source.get("number")
    if type(n) is not int or n <= 0 or source["pull_request"].get("url") != f"https://api.github.com/repos/{repo}/pulls/{n}":
        raise Unverifiable("unknown source of a pull request reference")
    pr = api(f"repos/{repo}/pulls/{n}")
    head = pr["head"]
    if (pr["number"] != n or pr["base"]["repo"]["full_name"] != repo or not head["repo"] or
            not isinstance(head["ref"], str) or not head["ref"] or not re.fullmatch(r"[a-f0-9]{40}", head["sha"])):
        raise Unverifiable("unverified head of a referencing pull request")
    if closing_clause(repo, number).search(pr["body"] or ""):
        return False
    links = closing_issues(repo, n, head["sha"])
    if links is None:
        raise Unverifiable("incomplete closing links on a referencing pull request")
    if (repo, number) in links:
        return False
    agent = (positive(pr["user"]["id"]) == COPILOT_ID or head["ref"].startswith("copilot/") or
             any(positive(a["id"]) == COPILOT_ID for a in pr["assignees"]))
    if not agent and pr["user"]["type"] == "User" or links and all(r == repo for r, _ in links):
        return True
    raise Unverifiable("cannot attribute a referencing pull request")


def no_output(repo, number, timeline, assignment, now, *, head_ref=None, replacement=None):
    since = order(assignment)[0]
    if now - since > timedelta(days=364):
        raise Unverifiable("assignment exceeds activity retention")
    # REST timeline is chronological. Some commit/cross-reference rows lack
    # server timestamps; use the exact assignment event as the boundary.
    forces = []
    for row in timeline[timeline.index(assignment) + 1:]:
        if row["event"] == "cross-referenced" and "pull_request" in row["source"]["issue"]:
            if not unrelated_mention(repo, number, row["source"]["issue"]):
                return False
        if row["event"] == "head_ref_force_pushed" and replacement:
            forces.append(row)
            continue
        if (row["event"] == "committed" and head_ref is None or
                row["event"] in {"referenced", "head_ref_force_pushed", "connected"}):
            return False
    links = closing_clause(repo, number)
    pulls = api(f"repos/{repo}/pulls?state=open&per_page=100", paginate=True)
    if any(links.search(pr["body"] or "") for pr in pulls if head_ref is None or pr["number"] != number):
        return False
    # Session timeline need not contain a push. An unattributed Copilot branch
    # update might belong to this issue, even before a PR exists.
    unrelated = set()
    pushes = []
    for page in api_pages(f"repos/{repo}/activity?direction=desc&time_period=year&per_page=100"):
        if not isinstance(page, list):
            raise ValueError("incomplete push history")
        for row in page:
            if stamp(row["timestamp"]) < since:
                return not replacement or major_session.only_replacements(pushes, forces, *replacement)
            if head_ref and row["ref"] == head_ref:
                if not replacement:
                    return False
                pushes.append(row)
                continue
            if (row["activity_type"] in {"push", "force_push", "branch_creation"}
                    and (row["actor"]["id"] == COPILOT_ID or row["ref"].startswith("refs/heads/copilot/"))
                    and (row["ref"], row["after"]) not in unrelated):
                if not unrelated_branch(repo, row["ref"], number, row["after"]):
                    raise Unverifiable("cannot attribute a Copilot push")
                unrelated.add((row["ref"], row["after"]))
    return not replacement or major_session.only_replacements(pushes, forces, *replacement)


def notices_for(timeline, event):
    marker = f"<!-- factory-parked:v1:{event['id']} -->"
    return [r for r in timeline if r["event"] == "commented" and marker in r["body"] and
            r["user"]["id"] in {BOT_ID, COPILOT_ID}]


def valid_notice(notices, body, label, url):
    return (len(notices) == 1 and notices[0]["body"] == body and notices[0]["user"]["id"] == BOT_ID
            and notices[0]["issue_url"] == url and notices[0]["updated_at"] == notices[0]["created_at"]
            and stamp(notices[0]["created_at"]) >= order(label)[0])


def prior_cycles(changes, records, timeline, parks, current_id, url):
    retries = cycles = 0
    for assigned, removed in zip(changes, changes[1:]):
        if (assigned["event"] != "assigned" or removed["event"] != "unassigned" or
                removed["actor"]["id"] != BOT_ID or assigned["id"] == current_id):
            continue
        stale_park = records.get(("park", assigned["id"]), (None,))[0] == "stale"
        mode = "park" if retries or stale_park else "retry"
        record = records.get((mode, assigned["id"]))
        if not record or not (order(assigned)[0] <= order(record[1])[0] <= order(removed)[0]):
            raise Unverifiable("unverified prior release")
        retries = 1
        if mode == "retry":
            continue
        labels = [r for r in parks if r["event"] == "labeled" and r["actor"]["id"] == BOT_ID and
                  order(record[1])[0] <= order(r)[0] <= order(removed)[0]]
        if len(labels) != 1:
            raise Unverifiable("ambiguous prior session park")
        label = labels[0]
        cycles += 1
        due = (order(label)[0] + timedelta(days=1)).date().isoformat()
        if not valid_notice(notices_for(timeline, label), session_notice(REASONS[record[0]], label["id"], cycles, due),
                            label, url):
            raise Unverifiable("unverified prior session park")
    return retries, cycles


def inspect(repo, number, allowed, now, budgets=None):
    if budgets is not None:
        budgets.pop(number, None)
    path = f"repos/{repo}/issues/{number}"
    issue = api(path)
    labels = {row["name"] for row in issue["labels"]}
    major = "pull_request" in issue
    if (issue["url"] != f"https://api.github.com/{path}" or issue["number"] != number
            or issue["state"] != "open"
            or (major and (major_session.PENDING not in labels or not major_session.trusted(issue["user"])))
            or (not major and (issue["user"]["login"].casefold() not in allowed or "plan:posted" not in labels))
            or labels & STOPS or any(a["id"] != COPILOT_ID and not is_owner(a)
                                     for a in issue["assignees"])):
        return None
    timeline = api(path + "/timeline?per_page=100", paginate=True)
    records = history(timeline, issue["url"])
    changes = ordered(row for row in timeline if row["event"] in {"assigned", "unassigned"}
                      and row["assignee"]["id"] == COPILOT_ID)
    assigned = any(a["id"] == COPILOT_ID for a in issue["assignees"])
    if not changes or (changes[-1]["event"] == "assigned") != assigned:
        return None
    assignments = [e for e in changes if e["event"] == "assigned"]
    if not assignments:
        return None
    assignment = assignments[-1]
    event = assignment["id"]
    pull = major_session.load(api, repo, number, issue, timeline) if major else None
    if major and not pull:
        return None
    if major and any(r["event"] == "commented" and is_owner(r["user"])
                     and r["issue_url"] == issue["url"] and r["created_at"] == r["updated_at"]
                     and re.search(r"\n\n<!-- factory-dependabot-launch:v1:" + pull["head"]["sha"]
                                   + r":[12] -->\Z", r["body"]) for r in timeline):
        return None
    replacement = ((pull["head"]["sha"], pull["approved_at"])
                   if major and stamp(pull["approved_at"]) > order(assignment)[0] else None)
    reason = classify(assignment, timeline, now, stamp(replacement[1]) if replacement else None, stale=not major)
    if not major and not current_plan(issue, timeline):
        return None
    parks = ordered(row for row in timeline if row["event"] in {"labeled", "unlabeled"} and row["label"]["name"] == PARKED)
    retries, used_cycles = prior_cycles(changes, records, timeline, parks, event, issue["url"])
    if not reason:
        if budgets is not None and assigned:
            budgets[number] = max(0, 2 - used_cycles)
        return None
    recorded_modes = [mode for mode in ("retry", "park") if (mode, event) in records]
    if len(recorded_modes) > 1:
        return None
    mode = recorded_modes[0] if recorded_modes else ("park" if retries or reason == "stale" else "retry")
    record = records.get((mode, event))
    if record and (order(record[1])[0] < order(assignment)[0]
                   or mode != ("park" if retries or record[0] == "stale" else "retry")
                   or (record[0] == "stale" and reason != "stale")):
        return None
    parked = PARKED in labels
    if parked != bool(parks and parks[-1]["event"] == "labeled"):
        return None
    if mode == "park" and record:
        labels_after_intent = [r for r in parks if r["event"] == "labeled"
                               and order(r)[0] >= order(record[1])[0]]
        if labels_after_intent and (not parked and assigned or len(labels_after_intent) != 1):
            return None
    if parked:
        if not record or mode != "park" or parks[-1]["actor"]["id"] != BOT_ID or order(parks[-1])[0] < order(record[1])[0]:
            return None
        cycle = used_cycles + 1
        retry = (order(parks[-1])[0] + timedelta(days=1)).date()
        notice = session_notice(REASONS[record[0]], parks[-1]["id"], cycle, retry.isoformat())
        notices = notices_for(timeline, parks[-1])
        if not notices and assigned:
            action = ("notice", notice)
        elif not valid_notice(notices, notice, parks[-1], issue["url"]):
            return None
        else:
            if budgets is not None:
                budgets[number] = max(0, 2 - used_cycles)
            if assigned:
                action = ("release", None)
            elif cycle <= 2 and changes[-1]["actor"]["id"] == BOT_ID and now.date() >= retry:
                action = ("unpark", None)
            else:
                return None
    elif not assigned:
        if not record or changes[-1]["actor"]["id"] != BOT_ID:
            return None
        action = ("permit", None)
    elif not record:
        action = ("notice", intent(mode, event, reason))
    elif mode == "retry":
        action = ("release", None)
    else:
        action = ("park", None)
    token = major_session.fence(api, repo, pull, timeline) if major else fence(repo, number, issue, timeline)
    if not token or not no_output(repo, number, timeline, assignment, now,
                                  head_ref="refs/heads/" + pull["head"]["ref"] if major else None,
                                  replacement=replacement):
        return None
    if budgets is not None:
        budgets[number] = max(0, 2 - used_cycles - int(mode == "park" and action[0] == "permit"))
    return (*action, token)


def reconcile(repo, number, allowed, clock, clear, budgets=None):
    path = f"repos/{repo}/issues/{number}"
    previous = None
    for _ in range(6):
        state = inspect(repo, number, allowed, clock(), budgets)
        # An eventually consistent read cannot authorize replay in this pass.
        if not state or state == previous:
            return None
        action, body, token = state
        if not clear(repo, allowed, clock()):
            return None
        timeline = api(path + "/timeline?per_page=100", paginate=True)
        issue = api(path)
        if fence(repo, number, issue, timeline) != token or api(path) != issue:
            return None
        if action == "permit":
            return token
        if action == "notice":
            write_json(path + "/comments", "POST", {"body": body})
        elif action == "release":
            login, = [a["login"] for a in issue["assignees"] if a["id"] == COPILOT_ID]
            write_json(path + "/assignees", "DELETE", {"assignees": [login]})
        elif action == "unpark":
            run("api", "--method", "DELETE", path + "/labels/factory%3Aparked")
        elif action == "park":
            write_json(path + "/labels", "POST", {"labels": [PARKED]})
        previous = state
    return None


def server_clock(repo):
    status, headers = request_headers(io.BytesIO(run("api", "--include", f"repos/{repo}").encode()))
    if status != 200 or not headers.get("Date"):
        raise ValueError("server clock unavailable")
    now = parsedate_to_datetime(headers["Date"])
    if now.tzinfo is None:
        raise ValueError("missing server timezone")
    start = time.monotonic()
    return lambda: now + timedelta(seconds=time.monotonic() - start)


def main():
    from scripts.factory.runner_recovery import recovery_clear
    repo = os.environ["GH_REPO"]
    authors = json.loads(os.environ["ALLOWED_AUTHORS"])
    if not isinstance(authors, list) or not authors or not all(isinstance(s, str) and s for s in authors):
        raise ValueError("invalid author allowlist")
    allowed = {s.casefold() for s in authors}
    permits = {}
    budgets = {}
    skipped = []
    try:
        clock = server_clock(repo)
        issues = api(f"repos/{repo}/issues?state=open&labels=plan%3Aposted&per_page=100", paginate=True)
        majors = api(f"repos/{repo}/issues?state=open&labels=factory%3Amajor-pending&per_page=100", paginate=True)
        candidates = [i for i in issues if "pull_request" not in i and i["user"]["login"].casefold() in allowed]
        candidates.extend(i for i in majors if "pull_request" in i and major_session.trusted(i["user"]))
        for item in candidates:
            n = positive(item["number"])
            try:
                token = reconcile(repo, n, allowed, clock, recovery_clear, budgets)
                if token:
                    permits[n] = token
            except Unverifiable as error:
                print(f"::warning::Session recovery skipped #{n}: {error}.")
                skipped.append(str(n))
            except ITEM_ERRORS:
                print(f"::warning::Could not verify session recovery for issue #{n}.")
                skipped.append(str(n))
    except ITEM_ERRORS:
        permits.clear()
        budgets.clear()
        skipped.append("inventory")
        raise
    finally:
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="ascii") as output:
            print("permits=" + json.dumps(permits, separators=(",", ":")), file=output)
            print("skipped=" + " ".join(skipped[:100]), file=output)
            print("reasons=" + " ".join(f"{n}:assign_recovery" for n in skipped if n.isdecimal()), file=output)
            print("retries=" + " ".join(f"{n}:session:{count}" for n, count in budgets.items()), file=output)
        transport.output()


if __name__ == "__main__":
    main()
