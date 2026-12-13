"""Measure factory queues after the sweeps. Never authorize work from this inventory."""

from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
from email.utils import parsedate_to_datetime
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlencode

from . import factory_status as status
from . import major_session
from .decision_inbox import INBOX_MARKER
from .planner_recovery import eligible as planner_eligible
from .sweep_transport import request_headers, retry_delay
from .watchdog import (BOT_ID, COPILOT_ID, DEPENDABOT_ID, REPORT_MARKER, STALL_STOPS,
                       STATE_MARKER, report_state, stall_pull_eligible)


MARKER = "<!-- factory-tick:liveness:v1 -->"
TICK_DISPATCH = "actions/workflows/factory-tick.yml/dispatches"
KINDS = ("managed PR", "plan:posted unassigned", "assigned without PR", "open decision card",
         "needs:decision", "Dependabot PR")
PR, PLAN, ASSIGNED, CARD, DECISION, DEPENDABOT = KINDS
STOPS = {"factory:halt", "factory:parked", "factory:rejected"}
DECISION_STOPS = STOPS - {"factory:parked"}
LINK = re.compile(r"(?im)^[ \t]*(?:- )?(?:fix(?:es|ed)?|clos(?:e|es|ed)|resolv(?:e|es|ed))"
                  r" +#([1-9]\d*)[. \t]*$")
AGENTS = {"copilot-swe-agent[bot]", "copilot-swe-agent"}


def parse_time(value):
    stamp = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if stamp.tzinfo is None:
        raise ValueError("missing server timezone")
    return stamp.astimezone(timezone.utc)


def iso(stamp):
    return stamp.isoformat(timespec="seconds").replace("+00:00", "Z")


def number(value):
    if type(value) is not int or value < 1:
        raise ValueError("invalid GitHub number")
    return value


@contextmanager
def request(method, path, body):
    # One page per file; neither page contents nor write payloads become argv.
    with tempfile.TemporaryFile() as page:
        args = ["gh", "api", "--include", "--method", method, path]
        if body is not None:
            args += ["--input", "-"]
        response = subprocess.run(args, input=json.dumps(body).encode() if body is not None else None,
                                  stdout=page, stderr=subprocess.DEVNULL, timeout=90)
        page.seek(0)
        code, headers = request_headers(page)
        if response.returncode and code < 400:
            raise RuntimeError("incomplete HTTP response")
        yield code, headers, page


class API:
    def __init__(self, repo):
        if not re.fullmatch(r"[\w.-]+/[\w.-]+", repo, re.ASCII) or {".", ".."} & set(repo.split("/")):
            raise ValueError("invalid repository")
        self.repo = repo
        self.calls = 0
        self.now = None
        self.rate_limited = False
        self.remaining = None
        self.wait_budget = 300

    def call(self, path, method="GET", body=None):
        if self.rate_limited:
            raise RuntimeError("rate limit not cleared")
        route = "graphql" if path == "graphql" else f"repos/{self.repo}/{path}"
        for attempt in range(4):
            self.calls += 1
            with request(method, route, body) as (status, headers, page):
                if headers.get("Date"):
                    self.now = parsedate_to_datetime(headers["Date"]).astimezone(timezone.utc)
                if 200 <= status < 300:
                    if path != "graphql":
                        value = headers.get("X-RateLimit-Remaining", "")
                        self.remaining = int(value) if re.fullmatch(r"[0-9]{1,10}", value) else None
                    return None if path == TICK_DISPATCH else json.load(page)
                throttle = status in {403, 429} or "Retry-After" in headers or headers.get("X-RateLimit-Remaining") == "0"
                try:
                    delay = retry_delay(status, headers, page, attempt, self.now or datetime.now(timezone.utc))
                except (TypeError, ValueError, KeyError, OverflowError):
                    self.rate_limited = throttle
                    raise RuntimeError("invalid GitHub retry headers") from None
            # A restart is a coalesced wake signal. Never retry ambiguous issue creates.
            if (delay is None or attempt == 3 or delay > self.wait_budget or
                    (method == "POST" and path not in {"graphql", TICK_DISPATCH} and status not in {403, 429})):
                self.rate_limited = delay is not None and throttle
                raise RuntimeError(f"GitHub HTTP {status}")
            self.wait_budget -= delay
            time.sleep(delay)

    def pages(self, path, **params):
        page = 1
        while True:
            items = self.call(path + "?" + urlencode({**params, "per_page": 100, "page": page}))
            if not isinstance(items, list):
                raise ValueError("invalid page")
            yield from items
            if len(items) < 100:
                return
            page += 1


class Queues:
    def __init__(self):
        self.oldest = {}
        self.progress = {}
        self.errors = set()
        self.stall_items = {}
        self.heads = {}
        self.prior_heads = {}
        self.items = {}
        self.bases = {}
        self.occupied = set()
        self.status_issue = None

    def advanced(self, kind, value):
        stamp = parse_time(value)
        self.progress[kind] = max(stamp, self.progress.get(kind, stamp))

    def waiting(self, kind, value):
        stamp = parse_time(value)
        self.oldest[kind] = min(stamp, self.oldest.get(kind, stamp))

    def inspect(self, item, operation):
        try:
            number(item["number"])
            operation()
        except (KeyError, ValueError, TypeError, AttributeError, RuntimeError, OSError, subprocess.SubprocessError):
            n = item.get("number") if isinstance(item, dict) else None
            self.errors.add(n if type(n) is int and n > 0 else 0)


def labels(item):
    return {entry["name"] for entry in item["labels"]}


def pull_kind(pull, repo, allowed):
    head = pull["head"]
    if (head["repo"] or {}).get("full_name") != repo or pull["base"]["ref"] != "main":
        return None
    author = pull["user"]
    if author["id"] == DEPENDABOT_ID:
        return DEPENDABOT
    if (author["id"] == COPILOT_ID or author["login"] in allowed or
            head["ref"].startswith("copilot/") or any(a["id"] == COPILOT_ID for a in pull["assignees"])):
        return PR
    return None


LINKS_QUERY = """query($owner:String!, $name:String!, $number:Int!, $cursor:String) {
  repository(owner:$owner, name:$name) { issue(number:$number) {
    closedByPullRequestsReferences(first:100, after:$cursor, includeClosedPrs:true) {
      nodes { number state createdAt author { login } headRefName repository { nameWithOwner } }
      pageInfo { hasNextPage endCursor }
    }
  } }
}"""


class PullLinks:
    def __init__(self):
        self.by_issue = {}
        self.open_managed = set()


def linked_at(api, issue, assigned, pulls):
    if issue in pulls.by_issue and pulls.by_issue[issue] >= assigned:
        return pulls.by_issue[issue]
    owner, name = api.repo.split("/")
    cursor, seen = None, set()
    while True:
        data = api.call("graphql", "POST", {"query": LINKS_QUERY, "variables": {
            "owner": owner, "name": name, "number": issue, "cursor": cursor}})
        if "errors" in data:
            raise ValueError("incomplete issue links")
        links = data["data"]["repository"]["issue"]["closedByPullRequestsReferences"]
        candidates = [parse_time(pr["createdAt"]) for pr in links["nodes"]
                      if pr["repository"]["nameWithOwner"] == api.repo and
                      (pr["state"] == "OPEN" and pr["number"] in pulls.open_managed or
                       pr["state"] != "OPEN" and ((pr["author"] or {}).get("login") in AGENTS or
                                                  pr["headRefName"].startswith("copilot/")))]
        if candidates and max(candidates) >= assigned:
            return max(candidates)
        if not links["pageInfo"]["hasNextPage"]:
            return None
        cursor = links["pageInfo"]["endCursor"]
        if not cursor or cursor in seen:
            raise ValueError("invalid issue link cursor")
        seen.add(cursor)


def inspect_issue(api, queues, issue, pulls, since, allowed):
    names = labels(issue)
    assigned = any(a["id"] == COPILOT_ID or a["login"] in AGENTS for a in issue["assignees"])
    if (not assigned and not names.intersection({"plan:posted", "needs:decision", "decision:made"})
            and parse_time(issue["updated_at"]) < since):
        return
    stamps, resumed = {}, {}
    resumed_stall = None
    for event in api.pages(f"issues/{number(issue['number'])}/events"):
        name = (event.get("label") or {}).get("name")
        if event["event"] == "unlabeled" and name in STALL_STOPS:
            stamp = parse_time(event["created_at"])
            resumed_stall = max(resumed_stall or stamp, stamp)
        kind = {"plan:posted": PLAN, "needs:decision": DECISION}.get(name)
        # A long-lived label is not a continuous wait across a halt, closure or assignment.
        eligible_again = set()
        if event["event"] == "reopened" or event["event"] == "unlabeled" and name in DECISION_STOPS:
            eligible_again.update((PLAN, DECISION, ASSIGNED))
        if event["event"] == "unlabeled" and name == "factory:parked":
            eligible_again.update((PLAN, ASSIGNED))
        if event["event"] == "unassigned" or event["event"] == "unlabeled" and name == "needs:decision":
            eligible_again.add(PLAN)
        if eligible_again:
            stamp = parse_time(event["created_at"])
            for queue in eligible_again:
                resumed[queue] = max(resumed.get(queue, stamp), stamp)
        assignee = event.get("assignee") or {}
        if (event["event"] in {"assigned", "unassigned"} and
                (assignee.get("login") in AGENTS or assignee.get("id") == COPILOT_ID)):
            kind = ASSIGNED
            if "plan:posted" in names:
                queues.advanced(PLAN, event["created_at"])
        elif not (kind and event["event"] in {"labeled", "unlabeled"}):
            continue
        queues.advanced(kind, event["created_at"])
        if event["event"] in {"assigned", "labeled"}:
            stamp = parse_time(event["created_at"])
            stamps[kind] = max(stamps.get(kind, stamp), stamp)
    if names & DECISION_STOPS:
        return
    parked = "factory:parked" in names
    for kind, eligible in ((PLAN, "plan:posted" in names and not issue["assignees"] and
                            "needs:decision" not in names and not parked),
                           (DECISION, "needs:decision" in names), (ASSIGNED, assigned and not parked)):
        if eligible:
            entered = stamps[kind]  # No fabricated age when event history is incomplete.
            start = max(entered, resumed.get(kind, entered))
            if issue["state"] == "closed":
                queues.advanced(kind, issue["closed_at"])
                continue
            queues.advanced(kind, iso(start))
            link = linked_at(api, issue["number"], entered, pulls) if kind == ASSIGNED else None
            if link:
                queues.advanced(kind, iso(link))
                if kind == ASSIGNED:
                    queues.items[issue["number"]] = ("Issue", None, "linked")
            else:
                queues.waiting(kind, iso(start))
                if kind == ASSIGNED:
                    queues.occupied.add(issue["number"])
                if (kind in {PLAN, ASSIGNED} and not names & STALL_STOPS
                        and issue["user"]["login"] in allowed):
                    queues.stall_items[number(issue["number"])] = (max(start, resumed_stall or start), kind)


def inspect_pull(api, queues, pull, allowed, pulls):
    copilot = (pull["user"]["id"] == COPILOT_ID or
               (pull["head"]["repo"] or {}).get("full_name") == api.repo and pull["head"]["ref"].startswith("copilot/"))
    managed = copilot or any(a["id"] == COPILOT_ID for a in pull["assignees"])
    if managed and pull["state"] == "open":
        pulls.open_managed.add(pull["number"])
        if not labels(pull) & STOPS:
            queues.occupied.add(pull["number"])
    kind = pull_kind(pull, api.repo, allowed)
    if copilot and (kind == PR or pull["state"] == "open"):
        for value in LINK.findall(pull.get("body") or ""):
            issue = int(value)
            stamp = parse_time(pull["created_at"])
            pulls.by_issue[issue] = max(stamp, pulls.by_issue.get(issue, stamp))
    if kind is None:
        return
    queues.advanced(kind, pull["created_at"])
    for stamp in (pull.get("merged_at"), pull.get("closed_at"), (pull.get("auto_merge") or {}).get("enabled_at")):
        if stamp:
            queues.advanced(kind, stamp)
    start = parse_time(pull["created_at"])
    last_progress = start
    armed = (pull.get("auto_merge") or {}).get("enabled_at")
    if armed:
        last_progress = max(last_progress, parse_time(armed))
    n = number(pull["number"])
    for event in api.pages(f"issues/{n}/timeline"):
        if (event["event"] == "commented" and kind == DEPENDABOT
                and queues.items.get(n, (None, None, None))[2] == "major"
                and major_session.not_started(event, pull["head"]["sha"],
                                              os.environ.get("FACTORY_OWNER_LOGIN") or "kivarsha",
                                              f"https://api.github.com/repos/{api.repo}/issues/{n}")):
            queues.items[n] = ("PR", pull["head"]["sha"], "major_not_started")
        if (event["event"] == "reopened" or event["event"] == "unlabeled" and
                (event.get("label") or {}).get("name") in STOPS):
            start = max(start, parse_time(event["created_at"]))
        if event["event"] == "unlabeled" and (event.get("label") or {}).get("name") in STALL_STOPS:
            last_progress = max(last_progress, parse_time(event["created_at"]))
        if (event["event"] in {"ready_for_review", "auto_merge_enabled", "head_ref_force_pushed", "merged"}
                or event["event"] in {"copilot_work_started", "copilot_work_finished"}
                and (event.get("performed_via_github_app") or {}).get("id") == 1143301
                or event["event"] == "labeled" and (event.get("label") or {}).get("name") == "factory:dependabot-ready"):
            queues.advanced(kind, event["created_at"])
            last_progress = max(last_progress, parse_time(event["created_at"]))
        if event["event"] == "reviewed" and pull["state"] == "open":
            reviewer = event.get("user") or {}
            if (reviewer.get("type") == "User" and reviewer.get("login") in allowed and
                    event.get("commit_id") == pull["head"]["sha"] and
                    event.get("state", "").lower() in {"approved", "changes_requested", "commented"}):
                queues.advanced(kind, event["submitted_at"])
                last_progress = max(last_progress, parse_time(event["submitted_at"]))
    if pull["state"] == "open" and not labels(pull) & STOPS:
        queues.advanced(kind, iso(start))
        queues.waiting(kind, iso(start))
        if stall_pull_eligible(pull, api.repo, allowed):
            n = number(pull["number"])
            sha = pull["head"]["sha"]
            if not re.fullmatch(r"[a-f0-9]{40}", sha):
                raise ValueError("invalid PR head")
            prior = queues.prior_heads.get(str(n))
            # Commit dates are author-controlled. Bound the first sighting by GitHub's
            # last PR update, then keep the bound across unrelated edits on the same head.
            observed = parse_time(prior[1]) if prior and prior[0] == sha else parse_time(pull["updated_at"])
            queues.heads[str(n)] = [sha, iso(observed)]
            queues.stall_items[n] = (max(start, last_progress, observed), kind)


def inspect_card(queues, repo, comment, active):
    if comment["user"]["id"] != BOT_ID:
        return
    body = comment["body"]
    if not re.search(r"\n\n<!-- factory-decision:v2:[1-9]\d* -->\s*\Z", body):
        return
    if re.fullmatch(r"✅ Decided: [ABC] \(\d{4}-\d\d-\d\d\)\n\n<!-- factory-decision:v2:[1-9]\d* -->", body):
        queues.advanced(CARD, comment["updated_at"])
        return
    match = re.search(r"^Source: https://github\.com/" + re.escape(repo) +
                      r"/issues/([1-9]\d*)#issuecomment-([1-9]\d*)\n\n<!-- factory-decision:v2:\2 -->\s*\Z", body, re.M)
    if match:
        queues.advanced(CARD, comment["updated_at"])
        if int(match[1]) in active:
            queues.waiting(CARD, comment["updated_at"])


def previous_comment(api, reports):
    if len(reports) > 1:
        raise ValueError("ambiguous watchdog report")
    if not reports:
        return None
    report_state(reports[0]["body"])
    comments = [c for c in api.pages(f"issues/{number(reports[0]['number'])}/comments")
                if c["user"]["id"] == BOT_ID and (c["body"] or "").startswith(MARKER + "\n")]
    if len(comments) > 1:
        raise ValueError("ambiguous tick report")
    return comments[0] if comments else None


def status_template(item, allowed, pull=False):
    names = labels(item)
    for label, code in (("factory:halt", "halt"), ("factory:parked", "park"),
                        ("factory:rejected", "reject"), ("blocked", "blocked"), ("factory:blocked", "blocked"),
                        ("factory:plan-failed", "plan_failed"),
                        ("needs:decision", "decision")):
        if label in names:
            return code
    if pull:
        if "factory:major-pending" in names:
            return "major"
        if item.get("auto_merge"):
            return "armed"
        return "draft" if item.get("draft") else "review"
    if any(a["id"] == COPILOT_ID or a["login"] in AGENTS for a in item["assignees"]):
        return "assign"
    if item["assignees"]:
        return "manual"
    if "factory:major-pending" in names:
        return "major"
    if "plan:posted" in names:
        return "plan"
    if planner_eligible(item, frozenset(allowed)):
        return "idea"
    return "manual"


def status_candidate(item):
    return (isinstance(item, dict) and "pull_request" not in item and (item.get("user") or {}).get("id") == BOT_ID
            and (item.get("title") == status.TITLE or (item.get("body") or "").startswith(status.MARKER)))


def inventory(api, allowed):
    queues = Queues()
    issues, reports, inboxes, active = [], [], [], set()

    def classify(i):
        n = number(i["number"])
        if "pull_request" in i:
            queues.items[n] = ("PR", None, "unknown")
            return
        queues.items[n] = ("Issue", None, "unknown")
        if i["user"]["id"] == BOT_ID:
            if REPORT_MARKER in (i["body"] or ""):
                queues.items[n] = ("Issue", None, "control")
                reports.append(i)
                return
            if i["body"] == INBOX_MARKER and i["title"] == "Decisions":
                queues.items[n] = ("Issue", None, "control")
                inboxes.append(i)
                return
        issues.append(i)
        queues.items[n] = ("Issue", None, status_template(i, allowed))
        if not labels(i) & DECISION_STOPS:
            active.add(i["number"])

    for i in api.pages("issues", state="open"):
        if status_candidate(i):
            if queues.status_issue or i.get("title") != status.TITLE:
                raise ValueError("ambiguous factory status")
            queues.status_issue = i
            continue
        queues.inspect(i, lambda: classify(i))
    if not reports and queues.errors:
        # A partial listing cannot prove the singleton writer may create a report.
        raise ValueError("incomplete watchdog report inventory")
    previous = previous_comment(api, reports)
    if previous:
        heads = re.search(r"^<!-- heads:v1 (\{[^\n]*\}) -->$", previous["body"], re.M)
        if heads:
            queues.prior_heads = json.loads(heads[1])
    if api.now is None:
        raise ValueError("missing server clock")
    since = parse_time(previous["updated_at"]) if previous else api.now - timedelta(days=7)
    since -= timedelta(minutes=5)
    pulls = PullLinks()
    for pull in api.pages("pulls", state="open"):
        def inspect_open():
            n = number(pull["number"])
            queues.items[n] = ("PR", None, "unknown")
            sha = pull["head"]["sha"]
            if not re.fullmatch(r"[a-f0-9]{40}", sha):
                raise ValueError("invalid PR head")
            code = status_template(pull, allowed, pull=True)
            if code == "review" and not pull_kind(pull, api.repo, allowed):
                code = "manual"
            queues.items[n] = ("PR", sha, code)
            queues.bases[n] = pull["base"].get("sha")
            inspect_pull(api, queues, pull, allowed, pulls)
        queues.inspect(pull, inspect_open)
    # Retain completed work even when it both entered and left a queue between ticks.
    for closed in api.pages("issues", state="closed", since=iso(since)):
        queues.inspect(closed, lambda: inspect_pull(api, queues, api.call(f"pulls/{number(closed['number'])}"),
                                                   allowed, pulls) if "pull_request" in closed
                       else inspect_issue(api, queues, closed, pulls, since, allowed))
    for i in issues:
        queues.inspect(i, lambda: inspect_issue(api, queues, i, pulls, since, allowed))
    for i in inboxes:
        def cards():
            for comment in api.pages(f"issues/{i['number']}/comments"):
                queues.inspect(i, lambda: inspect_card(queues, api.repo, comment, active))
        queues.inspect(i, cards)
    for n in queues.errors:
        if str(n) in queues.prior_heads:
            queues.heads.setdefault(str(n), queues.prior_heads[str(n)])
    return queues, reports, previous


def sweep_errors(results):
    failures = []
    for name, result in results.items():
        if not re.fullmatch(r"[a-z][a-z0-9_-]{0,40}", name):
            raise ValueError("invalid sweep name")
        if result["result"] != "success":
            failures.append(name)
        outputs = result.get("outputs", {})
        skipped = (outputs.get("skipped") or outputs.get("failures") or "").split()
        for value in skipped[:500]:
            if re.fullmatch(r"[1-9]\d{0,14}", value, re.ASCII):
                failures.append(f"{name}: #{value}")
            elif name == "retro" and (value == "proposals" or re.fullmatch(r"\d{4}-\d\d-\d\d", value, re.ASCII)):
                failures.append(f"{name}: {value}")
            elif value in {"retro", "branches", "report", "inventory", "pulls", "planner",
                           "assignment", "decisions", "parking", "nudge", "runner"}:
                failures.append(f"{name}: {value}")
            else:
                failures.append(f"{name}: unidentified item")
        if len(skipped) > 500:
            failures.append(f"{name}: additional items")
    return failures


def budget(api, results):
    def counts(field):
        readings = [item.get("outputs", {}).get(field) for item in results.values()]
        return [sum(map(int, cells)) for reading in readings if (cells := str(reading).split())
                and len(cells) <= 20 and all(re.fullmatch(r"[0-9]{1,10}", v, re.ASCII) for v in cells)]

    calls = counts("api_calls")
    uncounted = len(results) - len(calls)
    return (f"Tick API calls: {api.calls + sum(calls)} counted; "
            f"{api.calls} inventory/report (including pages and retries), "
            f"{sum(calls)} reported by sweeps; {uncounted} sweeps without counts. "
            f"Separately reported gh operations: {sum(counts('gh_operations'))} (not added to HTTP calls).")


def render(queues, previous, now, errors):
    if previous:
        match = re.search(r"^<!-- progress:v1 (\{[^\n]*\}) -->$", previous["body"], re.M)
        if not match:
            raise ValueError("missing tick report state")
        for kind, stamp in json.loads(match[1]).items():
            if kind not in KINDS:
                raise ValueError("unknown queue")
            queues.advanced(kind, stamp)
    progress = {kind: iso(value) for kind, value in queues.progress.items()}
    lines = [MARKER, "<!-- progress:v1 " + json.dumps(progress, sort_keys=True) + " -->",
             "<!-- heads:v1 " + json.dumps(queues.heads, sort_keys=True) + " -->",
             "", "### Factory tick", "", "| Work | Last observed progress (UTC) | Oldest eligible age |",
             "| --- | --- | --- |"]
    for kind in KINDS:
        age = "—"
        if kind in queues.oldest:
            minutes = max(0, int((now - queues.oldest[kind]).total_seconds() // 60))
            age = f"{minutes} min (since {iso(queues.oldest[kind])})"
        lines.append(f"| {kind} | {progress.get(kind, '—')} | {age} |")
    if errors:
        lines.extend(["", "Sweep failures: " + ", ".join(sorted(set(errors)))])
    return "\n".join(lines)


def oldest_stall(queues, now):
    if queues.errors or not queues.stall_items:
        return None
    n, (stamp, kind) = min(queues.stall_items.items(), key=lambda entry: (entry[1][0], entry[0]))
    if now - stamp >= timedelta(hours=4):
        return n, stamp, kind
    return None


def publish_stall(api, n, stamp, kind):
    from . import health_cards

    tried = {PLAN: "Checked the plan label and assignees.",
             ASSIGNED: "Checked the assignment and searched for a linked pull request.",
             PR: "Checked the pull request head and timeline.",
             DEPENDABOT: "Checked the pull request head and timeline."}
    health_cards.publish_stall(api, n, stamp, tried[kind])


def publish_status(api, queues, sweeps, errors):
    issue = queues.status_issue
    if not issue:
        if 0 in queues.errors:
            raise ValueError("incomplete factory status inventory")
        # A closed singleton is still ours. Avoid search-index lag on create.
        closed = [i for i in api.pages("issues", state="closed") if status_candidate(i)]
        if len(closed) > 1 or closed and closed[0]["title"] != status.TITLE:
            raise ValueError("ambiguous factory status")
        issue = next(iter(closed), None)
    items = dict(queues.items)
    for n in queues.errors & items.keys():
        items[n] = (*items[n][:2], "unknown")
    cap = os.environ.get("FACTORY_MAX_IN_FLIGHT", "3")
    if not re.fullmatch(r"[1-9][0-9]{0,8}", cap):
        raise ValueError("invalid factory cap")
    used = sweeps.get("assign", {}).get("outputs", {}).get("slots_used", "")
    used = int(used) if re.fullmatch(status.COUNT, used) else None if queues.errors else len(queues.occupied)
    owner, name = api.repo.split("/")

    def verified(record):
        response = api.call("graphql", "POST", {
            "query": "query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){issue(number:$n){"
                     "id isPinned body state " + status.PROVENANCE + "}}}",
            "variables": {"o": owner, "r": name, "n": number(record["number"])}})
        live = response["data"]["repository"]["issue"]
        if ("errors" in response or not status.trusted_source(live) or live["state"] != record["state"].upper()
                or live["body"] != record["body"] or type(live["isPinned"]) is not bool):
            raise ValueError("unverified factory status")
        return live

    pin = verified(issue) if issue else None
    prior = status.parse(issue["body"], api.repo) if issue else {}
    sampled = api.now
    daily = None
    if os.environ.get("TICK_DAILY_SIGNALS") == "true":
        from . import status_signals

        since = parse_time(prior["sampled"]) if prior.get("sampled") else sampled - timedelta(days=1)
        daily = status_signals.collect(api, sweeps, since, prior.get("signals", []))
    body = status.render(api.repo, items, prior, iso(sampled), not errors, api.remaining, used, int(cap), sweeps,
                         os.environ.get("GITHUB_RUN_ID", ""), os.environ.get("FACTORY_ASSIGN_ENABLED", "true") == "true",
                         daily=daily, bases=queues.bases)
    if issue is None:
        issue = api.call("issues", "POST", {"title": status.TITLE, "body": body})
        if issue["user"]["id"] != BOT_ID or issue["title"] != status.TITLE or issue["body"] != body:
            raise ValueError("unverified factory status")
        pin = verified(issue)
    n = number(issue["number"])
    if issue["state"] == "closed":
        api.call(f"issues/{n}", "PATCH", {"state": "open", "body": body})
    if not pin["isPinned"]:
        response = api.call("graphql", "POST", {
            "query": "mutation($id:ID!){pinIssue(input:{issueId:$id}){issue{id isPinned}}}",
            "variables": {"id": pin["id"]}})
        if "errors" in response or response["data"]["pinIssue"]["issue"] != {"id": pin["id"], "isPinned": True}:
            raise ValueError("factory status not pinned")
    if issue["state"] == "open" and issue["body"] != body:
        api.call(f"issues/{n}", "PATCH", {"body": body})


def reconcile(api, allowed, sweeps):
    queues, reports, previous = inventory(api, allowed)
    errors = sweep_errors(sweeps)
    errors.extend(f"inventory: #{i}" if i else "inventory: unidentified item" for i in sorted(queues.errors))
    body = render(queues, previous, api.now, errors)
    if not reports:
        initial = f"{REPORT_MARKER}\n{STATE_MARKER}{{}} -->\n\nNo stalled work."
        report = api.call("issues", "POST", {"title": "Factory stalled work", "body": initial})
        if report["user"]["id"] != BOT_ID or report["body"] != initial:
            raise ValueError("unverified watchdog report")
        reports.append(report)
        queues.items[number(report["number"])] = ("Issue", None, "control")
    if previous is None:
        api.call(f"issues/{number(reports[0]['number'])}/comments", "POST", {"body": body})
    elif body != previous["body"]:
        api.call(f"issues/comments/{number(previous['id'])}", "PATCH", {"body": body})
    if incident := oldest_stall(queues, api.now):
        publish_stall(api, *incident)
    if os.environ.get("TICK_REPORTING", "true") == "true":
        publish_status(api, queues, sweeps, errors)
    return bool(queues.oldest or errors)


def main():
    pending, api, sweeps, status = True, None, {}, 0
    try:
        if os.environ.get("GITHUB_REF") != "refs/heads/main":
            raise ValueError("main required")
        api = API(os.environ["GH_REPO"])
        allowed = json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"])
        if not isinstance(allowed, list) or not allowed or not all(isinstance(s, str) and s for s in allowed):
            raise ValueError("invalid author configuration")
        raw = json.loads(os.environ.get("TICK_SWEEPS", "{}"))
        if not isinstance(raw, dict) or not all(isinstance(s, dict) and isinstance(s.get("outputs", {}), dict)
                                                 for s in raw.values()):
            raise ValueError("invalid sweep results")
        raw.pop("budget", None)
        if os.environ.get("TICK_REPORTING") == "false" and raw.get("retro", {}).get("result") == "skipped":
            del raw["retro"]  # Deferred reporting is not pending work.
        sweeps = raw
        pending = reconcile(api, allowed, sweeps)
    except Exception as error:
        print(f"::error::Incomplete tick inventory/report ({type(error).__name__}); retry pending.")
        status = 1
    finally:
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
            output.write(f"pending={str(pending).lower()}\n")
        if api:
            line = budget(api, sweeps)
            print(line)
            if summary_path := os.environ.get("GITHUB_STEP_SUMMARY"):
                with open(summary_path, "a", encoding="utf-8") as summary:
                    summary.write(line + "\n")
    return status


if __name__ == "__main__":
    if sys.argv[1:] == ["--restart"]:
        if os.environ.get("GITHUB_REF") != "refs/heads/main":
            sys.exit("main required")
        try:
            API(os.environ["GH_REPO"]).call(TICK_DISPATCH, "POST", {"ref": "main"})
        except (RuntimeError, ValueError, OSError, subprocess.SubprocessError):
            sys.exit("Tick restart failed; backup wake remains scheduled.")
        sys.exit(0)
    sys.exit(main())
