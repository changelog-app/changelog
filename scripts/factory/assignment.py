"""Select one live assignment. The checkout-free writer replays the read set."""

import hashlib
import json
import os
import re
import subprocess

from scripts.factory import decision_inbox as inbox, decisions as d
from scripts.factory.owner_identity import is_owner
from scripts.factory.planner import admitted, form_requires_decision, revision


COPILOT = 198982749
STOP = {"factory:halt", "factory:parked", "factory:rejected", "factory:blocked", "blocked"}
OVERFLOW = "factory:unblocker"
QUERY = """query($org:String!,$repo:String!,$n:Int!){repository(owner:$org,name:$repo){issue(number:$n){
lastEditedAt timelineItems(last:100,itemTypes:[ASSIGNED_EVENT]){
nodes{... on AssignedEvent{createdAt assignee{... on Bot{login} ... on User{login}}}}}
closedByPullRequestsReferences(first:100,includeClosedPrs:true){totalCount nodes{
number state createdAt author{login} headRefName repository{nameWithOwner}}}}}}"""


def api(*args):
    return json.loads(subprocess.check_output(["gh", "api", *args], timeout=60))


class Reads:
    def __init__(self, repo):
        self.repo = repo
        self.checks = {}

    def __call__(self, path):
        paged = "per_page=" in path
        if path.startswith("graph:"):
            org, repo = self.repo.split("/")
            value = api("graphql", "-f", "query=" + QUERY, "-f", "org=" + org,
                        "-f", "repo=" + repo, "-F", "n=" + path.split(":")[1])
            if value.get("errors"):
                raise ValueError("incomplete assignment history")
            value = value["data"]["repository"]["issue"]
        else:
            value = api(*(["--paginate", "--slurp"] if paged else []), f"repos/{self.repo}/{path}")
        raw = json.dumps(value, sort_keys=True, separators=(",", ":")).encode()
        self.checks[path] = hashlib.sha256(raw).hexdigest()
        if paged:
            if not isinstance(value, list) or not value or not all(isinstance(p, list) for p in value):
                raise ValueError("incomplete inventory")
            return [r for page in value for r in page]
        return value

    def comments(self, number):
        comments = self(f"issues/{number}/comments?per_page=100")
        url = f"https://api.github.com/repos/{self.repo}/issues/{number}"
        if any(c["issue_url"] != url for c in comments):
            raise ValueError("misbound comments")
        return comments


def labels(issue):
    return {entry["name"] for entry in issue["labels"]}


def approved(read, issue, entries, plan, published, issues):
    number, plan_id = issue["number"], published["id"]
    legacy = d.legacy_brief(entries, plan, published)
    bindings = [c for c in entries if d.bot(c) and "<!-- factory-inbox:" in c["body"]]
    boxes = [i for i in issues if d.bot(i) and (i["title"] == "Decisions" or i["body"] == inbox.INBOX_MARKER)]
    if len(boxes) > 1:
        return
    shared = read.comments(inbox._verified_inbox(boxes[0])["number"]) if boxes else []
    card = inbox.find_card(read.repo, number, plan_id, shared)
    if bindings or card:
        if not (card and len(bindings) == 1 and "decision:made" in labels(issue)
                and "needs:decision" not in labels(issue)):
            return
        link, card_id = bindings[0], card["id"]
        if (link["body"] != inbox.source_body(read.repo, boxes[0]["number"], plan_id, card_id)
                or not d.immutable(link) or not plan_id < card_id < link["id"]
                or not published["created_at"] <= card["created_at"] <= link["created_at"] <= card["updated_at"]
                or d.immutable(card)):
            return
        if legacy and (not inbox.legacy_command_matches(legacy["body"], plan, plan_id)
                       or not legacy["id"] < card_id or any(d.owner(c) and legacy["created_at"] <=
                       c["created_at"] <= card["created_at"] for c in entries)):
            return
    elif legacy and labels(issue) & {"decision:made", "needs:decision"}:
        card, card_id = legacy, legacy["id"]
    else:
        return
    reactions = (read(f"issues/comments/{card_id}/reactions?per_page=100")
                 if bindings or d.reaction_brief_matches(card["body"], plan, plan_id) else [])
    answer = d.latest_answer(read.repo, number, entries, shared if bindings else [], reactions, plan,
                             published, card, legacy=not bindings)
    if not answer or answer.choice not in ("A", "B", "C", "recommendation"):
        return
    if bindings:
        receipts = d.receipt_history(entries, plan_id, card_id)
        pause = d.last_pause(number, plan_id, card_id, shared)
        if (not receipts or receipts[-1].body != answer.receipt(plan_id, card_id)
                or card["body"] != answer.collapsed(plan_id)
                or pause and (answer.when < pause[0] or answer.when == pause[0] and pause[1])):
            return
        return {"choice": answer.choice, "receipt": receipts[-1].comment_id}
    if answer.kind == "reaction" and not any(
        d.bot(c) and d.immutable(c) and c["body"].endswith(
            f"<!-- factory-reaction-ack:v1:{plan_id}:{answer.event_id} -->") for c in entries
    ):
        return
    return {"choice": answer.choice, "receipt": plan_id}


def eligible(read, issue, issues, allowed):
    number = issue["number"]
    author = issue["user"]["login"]
    if ("pull_request" in issue or issue["state"] != "open" or "plan:posted" not in labels(issue)
            or labels(issue) & STOP or not admitted(author, author, allowed)
            or any(not is_owner(a) for a in issue["assignees"])):
        return
    entries = read.comments(number)
    plan, posted = d.verified_plan(read.repo, number, entries)
    marker = "<!-- factory-input:v2:%s:%s -->" % revision(issue)
    if (sum(d.bot(c) and d.immutable(c) and c["body"] == marker for c in entries) != 1
            or any(d.owner(c) and d.immutable(c) and c["body"].strip() == "/reject"
                   and c["created_at"] > posted["created_at"] for c in entries)):
        return
    edit = read(f"graph:{number}")["lastEditedAt"]
    if edit and edit >= posted["created_at"]:
        return
    history = read(f"issues/{number}/timeline?per_page=100")
    if any(row["event"] in ("assigned", "unassigned") and row["assignee"]["id"] == COPILOT for row in history):
        return
    sensitive = form_requires_decision(issue["body"])
    if plan.decision_needed:
        grant = approved(read, issue, entries, plan, posted, issues)
        if grant:
            return grant | {"role": "implementer_sensitive"}
    elif not sensitive and not labels(issue) & {"needs:decision", "decision:made"}:
        return {"role": "implementer"}


def major(read, pull):
    sha = pull["head"]["sha"]
    if not (pull["user"]["id"] == 49699333 and pull["user"]["login"] == "dependabot[bot]"
            and pull["state"] == "open" and pull["draft"] is False
            and pull["base"]["ref"] == "main" and re.fullmatch("[a-f0-9]{40}", sha)
            and all(pull[k]["repo"]["full_name"] == read.repo for k in ("head", "base"))
            and not labels(pull) & (STOP | {"needs:decision", "factory:dependabot-ready"})
            and all(is_owner(a) or a["id"] == COPILOT for a in pull["assignees"])):
        return
    entries = read.comments(pull["number"])
    tag = f"<!-- factory-dependabot-launch:v1:{sha}:"
    if any(d.owner(c) and tag in c["body"] for c in entries):
        return "occupied"
    brief = [c for c in entries if d.bot(c) and
             c["body"].endswith(f"<!-- factory-dependabot-decision:v1:{sha} -->")]
    if brief:
        if len(brief) != 1 or not d.immutable(brief[0]):
            return
        replies = [c for c in entries if d.owner(c) and d.immutable(c) and c["created_at"] > brief[0]["created_at"]
                   and re.match(r"^/(?:approve|decide|reject|hold|question)(?:\s|$)", c["body"].strip())]
        latest = max((c["created_at"] for c in replies), default=None)
        if [c["body"].strip() for c in replies if c["created_at"] == latest] not in (["/approve"], ["/decide A"]):
            return
    auth = [c for c in entries if d.bot(c) and c["body"] == f"<!-- factory-dependabot-major:v1:{sha} -->"]
    if len(auth) == 1 and d.immutable(auth[0]):
        history = read(f"issues/{pull['number']}/timeline?per_page=100")
        if not any(r["event"] == "unassigned" and r["assignee"]["id"] == COPILOT for r in history):
            return sha


def occupied(issues, pulls, launches, read):
    """Count active PRs plus reservations not yet replaced by a Copilot PR."""
    seats = {}
    closing = {}
    stopped = set()
    for p in pulls:
        managed = p["user"]["id"] == COPILOT or (p["head"]["repo"] or {}).get("full_name") == read.repo and \
            p["head"]["ref"].startswith("copilot/")
        if not (managed or p["number"] in launches or any(a["id"] == COPILOT for a in p["assignees"])):
            continue
        if labels(p) & STOP:
            stopped.add(p["number"])
        else:
            seats[p["number"]] = OVERFLOW in labels(p)
        if managed:
            matches = re.findall(r"(?im)^\s*(?:- )?(?:fix(?:es|ed)?|clos(?:e|es|ed)|resolv(?:e|es|ed)) +#([1-9]\d*)[. \t]*$", p["body"] or "")
            if len(matches) == 1:
                closing.setdefault(int(matches[0]), []).append((p["number"], p["created_at"]))
    for i in issues:
        if ("pull_request" in i or labels(i) & STOP or not any(a["id"] == COPILOT for a in i["assignees"])):
            continue
        refs = read(f"graph:{i['number']}")
        bots = ("copilot-swe-agent", "copilot-swe-agent[bot]")
        since = max((a["createdAt"] for a in refs["timelineItems"]["nodes"]
                     if (a["assignee"] or {}).get("login") in bots), default=None)
        history = refs["closedByPullRequestsReferences"]
        linked, finished = set(), False
        if since and len(history["nodes"]) == history["totalCount"]:
            linked.update(n for n, when in closing.get(i["number"], []) if when >= since)
            for pr in history["nodes"]:
                if pr["repository"]["nameWithOwner"] != read.repo or pr["createdAt"] < since:
                    continue
                if pr["state"] == "OPEN":
                    if pr["number"] in seats or pr["number"] in stopped:
                        linked.add(pr["number"])
                elif pr["state"] in ("CLOSED", "MERGED") and ((pr["author"] or {}).get("login") in bots
                                                              or pr["headRefName"].startswith("copilot/")):
                    finished = True
        finished |= bool(linked & stopped)
        linked -= stopped
        if finished and not linked:
            continue
        seat = next(iter(linked)) if len(linked) == 1 else i["number"]
        seats[seat] = seats.get(seat, False) or OVERFLOW in labels(i)
    return seats


def select(repo, allowed, limit):
    if not 1 <= limit <= 999999999:
        raise ValueError("invalid assignment limit")
    read = Reads(repo)
    issues = read("issues?state=open&per_page=100")
    pulls = read("pulls?state=open&per_page=100")
    majors = {p["number"]: major(read, p) for p in pulls if "factory:major-pending" in labels(p)}
    seats = occupied(issues, pulls, {n for n, state in majors.items() if state == "occupied"}, read)
    shared = read.checks.copy()
    for issue in sorted(issues, key=lambda i: (i["created_at"], i["number"])):
        n = issue["number"]
        sha = majors.get(n)
        if n in seats:
            if not sha or sha == "occupied":
                continue
        elif len(seats) > limit or len(seats) == limit and not (any(seats.values()) or OVERFLOW in labels(issue)):
            continue
        read.checks = shared.copy()
        try:
            grant = {"head": sha} if sha and sha != "occupied" else eligible(read, issue, issues, allowed)
        except ValueError:
            continue  # Malformed plan or ambiguous owner decision cannot authorize this issue.
        if grant:
            if not (type(n) is int and n > 0):
                raise ValueError("invalid issue number")
            live = read(f"issues/{n}")
            if any(live[k] != issue[k] for k in ("number", "state", "title", "body", "labels", "assignees", "user", "updated_at")):
                continue
            if "head" in grant:
                pull = read(f"pulls/{n}")
                before = next(p for p in pulls if p["number"] == n)
                if any(pull[k] != before[k] for k in ("head", "base", "state", "draft", "labels", "assignees")):
                    continue
            if "role" in grant:
                grant["model"] = subprocess.check_output(["ruby", "scripts/factory/models.rb",
                    ".github/factory/models.yml", grant.pop("role"), "api"], text=True).strip()
            return grant | {"number": n, "checks": read.checks, "query": QUERY}


if __name__ == "__main__":
    allowed = json.loads(os.environ["ALLOWED_AUTHORS"])
    if not isinstance(allowed, list):
        raise ValueError("invalid author allowlist")
    grant = select(os.environ["GITHUB_REPOSITORY"], frozenset(allowed), int(os.environ["ASSIGN_LIMIT"]))
    if grant:
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            print("grant=" + json.dumps(grant, separators=(",", ":")), file=out)
