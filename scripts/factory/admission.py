"""Reconcile native queue entries against live, independently issued evidence."""

from datetime import datetime
import json
import os
import re
import subprocess
from urllib.parse import quote

from .trusted_reasons import CHECK_REASONS

holds = {"factory:halt", "factory:parked", "needs:decision", "factory:major-pending", "factory:rejected",
         "blocked", "factory:blocked"}
trusted = set(CHECK_REASONS)
errors = (ValueError, KeyError, TypeError, RuntimeError, AttributeError, IndexError, OSError)
store, mode, observations, candidates = None, "unverified", {}, {}

def gh(*args, issue=False, codes=(0,)):
    env = os.environ | {"GH_TOKEN": issue_token} if issue else os.environ
    result = subprocess.run(["gh", *args], env=env, capture_output=True, text=True)
    if args[:2] == ("pr", "checks") and result.returncode == 1 and not result.stdout.strip():
        if re.match(r"no (required )?checks reported on ", result.stderr):
            return "[]"
        raise RuntimeError("Cannot verify required checks")
    if result.returncode not in codes:
        raise RuntimeError("GitHub operation failed")
    return result.stdout

def api(path, *, pages=False, issue=False):
    if not pages:
        return json.loads(gh("api", f"repos/{repo}/{path}", issue=issue))
    groups = json.loads(gh("api", "--paginate", "--slurp", f"repos/{repo}/{path}", issue=issue))
    if not isinstance(groups, list) or not groups or not all(type(page) is list for page in groups):
        raise ValueError("Invalid pages")
    return [row for page in groups for row in page]

# Use a fixed merged PR for storage: only the protected writer App may author the ledger.
LEDGER_PR = 154
RECEIPT = 7681966839
CHOICE = "<!-- factory-answer:v1:7681900192:7681957931:reaction:503529326:A -->"
PREFIX = "factory:trusted-state-"
HEADER = "<!-- factory-trusted-rollout:v1 -->\n"
WRITER_BOT = 368122559

def initial():
    return {"credited": [], "failed": {}, "streak": 0}

def encode(state):
    return HEADER + json.dumps(state, separators=(",", ":"), sort_keys=True)

def decode(body):
    if not isinstance(body, str) or not body.startswith(HEADER) or len(body) > 64000:
        raise ValueError("Invalid rollout state")
    state = json.loads(body[len(HEADER):])
    if state == "block" and body == encode("block"):
        return state
    if not isinstance(state, dict) or set(state) != {"credited", "failed", "streak"}:
        raise ValueError("Invalid rollout state")
    credited, failed, streak = state["credited"], state["failed"], state["streak"]
    if (type(credited) is not list or any(type(n) is not int or n <= 0 for n in credited)
            or credited != sorted(set(credited)) or type(streak) is not int or not 0 <= streak <= min(2, len(credited))
            or type(failed) is not dict or not all(re.fullmatch(r"[1-9][0-9]*", n) and
                type(sha) is str and re.fullmatch(r"[0-9a-f]{80}", sha) for n, sha in failed.items())
            or body != encode(state)):
        raise ValueError("Invalid rollout state")
    return state

def observe(state, n, base, head, passed):
    if state == "block":
        return state
    credited, failed, streak = set(state["credited"]), state["failed"].copy(), state["streak"]
    key = str(n)
    if passed:
        failed.pop(key, None)
        if n not in credited:
            credited.add(n)
            streak += 1
            if streak == 3:
                return "block"
    elif failed.get(key) != base + head:
        failed[key] = base + head
        streak = 0
    return {"credited": sorted(credited), "failed": failed, "streak": streak}

class Store:
    def __init__(self):
        self.path = f"issues/{LEDGER_PR}"
        self.anchor = self.find_anchor()
        if self.anchor is None:
            # No prior label event: allow bootstrap only with the unedited decision receipt.
            receipt = api(f"issues/comments/{RECEIPT}", issue=True)
            if (receipt["id"] != RECEIPT or receipt["issue_url"].split("/repos/")[-1] != f"{repo}/issues/161"
                    or receipt["user"]["id"] != 41898282 or receipt["created_at"] != receipt["updated_at"]
                    or receipt["body"].splitlines()[-1:] != [CHOICE]):
                raise ValueError("Cannot verify rollout decision")
        self.state = self.read() if self.anchor else initial()

    def find_anchor(self):
        anchors = []
        for event in api(f"{self.path}/events?per_page=100", pages=True):
            if event["event"] not in {"labeled", "unlabeled"}:
                continue
            label = event["label"]["name"]
            if label.lower().startswith(PREFIX):
                node = label[len(PREFIX):]
                if (event["event"] != "labeled" or event["actor"]["id"] != WRITER_BOT
                        or not re.fullmatch(r"IC_[a-zA-Z0-9_-]{1,25}", node)):
                    raise ValueError("Invalid rollout anchor")
                anchors.append(node)
        if len(anchors) > 1:
            raise ValueError("Ambiguous rollout anchor")
        return next(iter(anchors), None)

    def read(self):
        actor = "__typename ... on Bot { databaseId }"
        query = ("query($id:ID!){node(id:$id){... on IssueComment{body lastEditedAt "
                 "repository{nameWithOwner} pullRequest{number merged} author{" + actor + "} editor{" + actor + "}}}}")
        result = json.loads(gh("api", "graphql", "-f", "query=" + query, "-f", "id=" + self.anchor))
        comment = result["data"]["node"]
        bot = {"__typename": "Bot", "databaseId": WRITER_BOT}
        if (result.get("errors") or comment["repository"]["nameWithOwner"] != repo
                or comment["pullRequest"] != {"number": LEDGER_PR, "merged": True} or comment["author"] != bot
                or (comment["lastEditedAt"] or comment["editor"]) and comment["editor"] != bot):
            raise ValueError("Unverified rollout record")
        return decode(comment["body"])

    def write(self, route, method, *fields):
        return json.loads(gh("api", "--method", method, f"repos/{repo}/{route}",
                             "-H", "X-Github-Next-Global-ID: 1", *fields))

    def initialize(self):
        row = self.write(f"{self.path}/comments", "POST", "-f", "body=" + encode(initial()))
        node = row["node_id"]
        if row["user"]["id"] != WRITER_BOT or not re.fullmatch(r"IC_[a-zA-Z0-9_-]{1,25}", node):
            raise ValueError("Cannot anchor rollout record")
        label = PREFIX + node
        self.write("labels", "POST", "-f", "name=" + label, "-f", "color=ededed")
        self.write(f"{self.path}/labels", "POST", "-f", "labels[]=" + label)
        if self.find_anchor() != node:
            raise ValueError("Rollout anchor write not verified")
        self.anchor = node

    def record(self, n, base, head, passed, real):
        if self.anchor is None:
            self.initialize()
        if self.read() != self.state:
            raise ValueError("Rollout state changed")
        if real and passed is not None:
            self.save(observe(self.state, n, base, head, passed))
        return self.mode

    def save(self, updated):
        if updated != self.state:
            body = encode(updated)
            decode(body)
            query = "mutation($id:ID!,$body:String!){updateIssueComment(input:{id:$id,body:$body}){clientMutationId}}"
            gh("api", "graphql", "-f", "query=" + query, "-f", "id=" + self.anchor, "-f", "body=" + body)
            if self.read() != updated:
                raise ValueError("Rollout state write not verified")
            self.state = updated

    @property
    def mode(self):
        return "block" if self.state == "block" else "warn"

def queue_rules():
    rules = api("rules/branches/main", pages=True)
    checks = [c for r in rules if r["type"] == "required_status_checks"
              for c in r["parameters"]["required_status_checks"]]
    names = {c["context"] for c in checks}
    # PR-bound factory checks cannot authorize a merge-group revision.
    return checks if {"ci-core", "ci-ios"} <= names and not names & trusted else []

def required(n):
    raw = gh("pr", "checks", str(n), "--repo", repo, "--required", "--json", "name,state", codes=(0, 1, 8))
    checks = json.loads(raw)
    if not isinstance(checks, list) or not all(type(c["state"]) is str and type(c["name"]) is str for c in checks):
        raise ValueError("Invalid required checks")
    return checks

def red(checks):
    pending = {"SUCCESS", "EXPECTED", "PENDING", "QUEUED", "IN_PROGRESS", "WAITING", "REQUESTED", "SKIPPED", "NEUTRAL"}
    return any(c["state"] not in pending for c in checks)

def check_runs(head):
    pages = json.loads(gh("api", "--paginate", "--slurp",
                          f"repos/{repo}/commits/{head}/check-runs?filter=latest&per_page=100"))
    if (not pages or type(pages) is not list or
            any(type(page["total_count"]) is not int or page["total_count"] != pages[0]["total_count"]
                or type(page["check_runs"]) is not list for page in pages)):
        raise ValueError("Invalid check run pages")
    runs = [c for page in pages for c in page["check_runs"]]
    if (len(runs) != pages[0]["total_count"] or any(type(c["id"]) is not int or c["id"] < 1 for c in runs)
            or len({c["id"] for c in runs}) != len(runs)):
        raise ValueError("Incomplete check run pages")
    return runs

def trusted_result(n, base, head):
    """Map each trusted check that is not a current issuer-bound pass to a fixed reason code."""
    issuer, writer = os.environ["FACTORY_CHECKS_APP_ID"], os.environ["FACTORY_APP_ID"]
    unknown = {name: "check_unverified" for name in sorted(trusted)}
    if issuer != "6187041" or not re.fullmatch("[1-9][0-9]*", writer) or issuer == writer:
        return unknown
    latest, reported = {}, set()
    try:
        for run in check_runs(head):
            name = run["name"]
            if name in trusted:
                reported.add(name)
            if name in trusted and (run.get("app") or {}).get("id") == int(issuer):
                if name not in latest or run["id"] > latest[name]["id"]:
                    latest[name] = run
    except errors:
        return unknown
    identity = f"factory:v1:{n}:{base}:{head}"
    failures = {}
    for name in sorted(trusted):
        run = latest.get(name)
        if name not in reported:
            failures[name] = "check_pending"
        elif not run or run.get("head_sha") != head or run.get("external_id") != identity:
            failures[name] = "check_unverified"
        elif run.get("status") in {"queued", "in_progress", "requested", "waiting", "pending"}:
            failures[name] = "check_pending"
        elif run.get("status") != "completed":
            failures[name] = "check_unverified"
        elif run.get("conclusion") != "success":
            output = run.get("output")
            code = output.get("summary") if type(output) is dict else None
            failures[name] = code if type(code) is str and code in CHECK_REASONS[name] else "check_unverified"
    return failures

def green(head, rules, checks):
    if {r["context"] for r in rules} - {c["name"] for c in checks} or any(c["state"] != "SUCCESS" for c in checks):
        return False
    runs = check_runs(head)
    for rule in rules:
        issuer = rule.get("integration_id")
        matches = [c for c in runs if c["name"] == rule["context"] and
                   (issuer in (None, -1) or c["app"]["id"] == issuer)]
        if (not matches and issuer not in (None, -1) or
                any(c["status"] != "completed" or c["conclusion"] != "success" for c in matches)):
            return False
    return True

def labels(p):
    return {label["name"] for label in p["labels"]}

def managed(p):
    u = p["user"]
    return (u["type"] == "Bot" and u["id"] == 198982749 or
            u["type"] == "User" and u["login"] in allowed and
            any(a["id"] == 198982749 for a in p["assignees"]))

def authorized(p):
    u, tags = p["user"], labels(p)
    if u["type"] == "Bot" and u["id"] == 49699333:
        receipt = f"<!-- factory-dependabot-ready:v2:{p['head']['sha']} -->"
        return "factory:dependabot-ready" in tags and any(
            c["user"]["id"] == 41898282 and c["created_at"] == c["updated_at"] and c["body"] == receipt
            for c in api(f"issues/{p['number']}/comments?per_page=100", pages=True))
    return (managed(p) or u["type"] == "User" and u["login"] in allowed or
            u["type"] == "Bot" and (
                u["id"] == 368122559 and u["login"] == "changelog-factory[bot]" and
                re.fullmatch(r"fix/smoke-revert-[1-9][0-9]*", p["head"]["ref"]) and
                {"factory:revert", "factory:unblocker"} <= tags))

def same(p, head):
    return (p["state"] == "open" and p["base"]["ref"] == "main" and
            (p["head"]["repo"] or {}).get("full_name") == repo and p["head"]["sha"] == head)

def pushed(p):
    ref = "refs/heads/" + p["head"]["ref"]
    [activity] = api("activity?direction=desc&per_page=1&ref=" + quote(ref, safe=""))
    if activity["ref"] != ref or activity["after"] != p["head"]["sha"]:
        raise ValueError("Cannot verify current head push")
    return datetime.fromisoformat(activity["timestamp"])

def finished(n, p):
    events = api(f"issues/{n}/timeline?per_page=100", pages=True)
    work = sorted((e for e in events if e["event"].startswith("copilot_work_")), key=lambda e: e["created_at"])
    if not work or len(work) % 2:
        return False
    times = [datetime.fromisoformat(e["created_at"]) for e in work]
    if (any(e["performed_via_github_app"]["id"] != 1143301 or
            e["event"] != ("copilot_work_finished" if i % 2 else "copilot_work_started")
            for i, e in enumerate(work)) or any(a >= b for a, b in zip(times, times[1:])) or
            pushed(p) >= times[-1]):
        return False
    inline = api(f"pulls/{n}/comments?per_page=100", pages=True)
    for e in [*events, *inline]:
        kind = e.get("event", "commented")
        if (kind == "convert_to_draft" or kind in {"commented", "reviewed"} and
                re.search(r"@copilot\b", e.get("body") or "", re.I)):
            when = e.get("updated_at") or e.get("submitted_at") or e["created_at"]
            if datetime.fromisoformat(when) >= times[-1]:
                return False
    return True

query = """query($owner:String!,$repo:String!,$n:Int!){repository(owner:$owner,name:$repo){
  pullRequest(number:$n){id headRefOid isMergeQueueEnabled autoMergeRequest{enabledBy{login}} mergeQueueEntry{id}
    closingIssuesReferences(first:100){totalCount nodes{author{login} title body}}
    timelineItems(last:1,itemTypes:[ADDED_TO_MERGE_QUEUE_EVENT,REMOVED_FROM_MERGE_QUEUE_EVENT]){
      nodes{__typename ... on RemovedFromMergeQueueEvent{reason createdAt actor{login}
        beforeCommit{oid parents(first:2){totalCount nodes{oid}}}}}}}}}"""

def queue(n):
    response = json.loads(gh("api", "graphql", "-f", "query=" + query, "-f", "owner=" + owner,
                             "-f", "repo=" + name, "-F", f"n={n}"))
    if response.get("errors"):
        raise ValueError("Incomplete queue response")
    q = response["data"]["repository"]["pullRequest"]
    if (type(q["id"]) is not str or not q["id"] or not re.fullmatch("[0-9a-f]{40}", q["headRefOid"]) or
            type(q["isMergeQueueEnabled"]) is not bool or
            not isinstance(q["timelineItems"]["nodes"], list) or len(q["timelineItems"]["nodes"]) > 1):
        raise ValueError("Invalid queue state")
    for key in ("autoMergeRequest", "mergeQueueEntry"):
        if q[key] is not None and not isinstance(q[key], dict):
            raise ValueError("Invalid queue state")
    return q


def canary_source(q):
    refs = q["closingIssuesReferences"]
    if type(refs["totalCount"]) is not int or len(refs["nodes"]) != refs["totalCount"]:
        raise ValueError("Incomplete source issues")
    return any((i["author"] or {}).get("login") in {"github-actions", "github-actions[bot]"}
               and (i["title"].startswith("Daily factory canary: ") or "<!-- factory-canary:v1:" in i["body"])
               for i in refs["nodes"])

def dequeue(pr_id):
    gh("api", "graphql", "-f", "query=mutation($id:ID!){dequeuePullRequest(input:{id:$id}){clientMutationId}}",
       "-f", "id=" + pr_id)

def withdrawn(n, q):
    if q["mergeQueueEntry"] is not None:
        dequeue(q["id"])
        q = queue(n)
        if q["mergeQueueEntry"] is not None:
            raise RuntimeError("Queue withdrawal not verified")
    if q["autoMergeRequest"] is not None:
        gh("pr", "merge", str(n), "--repo", repo, "--disable-auto")
        q = queue(n)
        if q["autoMergeRequest"] is not None or q["mergeQueueEntry"] is not None:
            raise RuntimeError("Auto-merge withdrawal not verified")

def removal_gate(p, q):
    nodes = q["timelineItems"]["nodes"]
    if not nodes:
        return None
    [event] = nodes
    if event["__typename"] == "AddedToMergeQueueEvent":
        return None
    if event["__typename"] != "RemovedFromMergeQueueEvent":
        raise ValueError("Unknown queue event")
    reason = (event["reason"] or "").lower()
    if reason == "manual" and (event["actor"] or {}).get("login") == "changelog-factory[bot]":
        return None  # Hold released after our own dequeue.
    group = event["beforeCommit"] or {}
    parents = group.get("parents") or {}
    nodes = parents.get("nodes", [])
    if (not re.fullmatch("[0-9a-f]{40}", group.get("oid") or "") or parents.get("totalCount") != 2 or len(nodes) != 2 or
            not all(re.fullmatch("[0-9a-f]{40}", c["oid"]) for c in nodes)):
        return "queue_unverified"
    if p["head"]["sha"] == nodes[1]["oid"] and reason == "failed_checks":
        return f"queue_failed:{p['head']['sha']}"
    if p["head"]["sha"] in {c["oid"] for c in nodes} or pushed(p) <= datetime.fromisoformat(event["createdAt"]):
        return "queue_unverified"
    return None

def blocked(p):
    return managed(p) and (p["title"] or "").startswith("Blocked:")

def reconcile_blocked(n, p):
    count, head, base = p["changed_files"], p["head"]["sha"], p["base"]["sha"]
    files = api(f"pulls/{n}/files?per_page=100", pages=True)
    paths = set()
    if type(count) is not int or len(files) != count or len({f["filename"] for f in files}) != count:
        raise ValueError("Incomplete diff")
    for f in files:
        if f["status"] in {"renamed", "copied"}:
            paths.add(f["previous_filename"])
        elif f["status"] not in {"added", "modified", "removed", "changed"}:
            raise ValueError("Invalid file status")
        paths.add(f["filename"])
    if not all(type(path) is str and path for path in paths):
        raise ValueError("Missing diff path")

    def live():
        row = api(f"pulls/{n}")
        return (row if same(row, head) and blocked(row) and not labels(row) & holds and
                row["base"]["sha"] == base and row["changed_files"] == count and row["auto_merge"] is None
                else None)

    def comment(path, text, *, issue=False, verify):
        comments = api(path + "/comments?per_page=100", pages=True, issue=issue)
        if not any((c["user"]["id"] == 41898282 or not issue and os.environ["FACTORY_APP_ID"] and
                    str((c.get("performed_via_github_app") or {}).get("id")) == os.environ["FACTORY_APP_ID"])
                   and c["body"] == text for c in comments) and verify():
            gh("api", "--method", "POST", f"repos/{repo}/{path}/comments", "-f", "body=" + text, "--silent", issue=issue)

    row = live()
    if not row:
        return
    real = bool(paths - {".swift-version", ".xcode-version", ".tool-versions"})
    if real and not row["draft"]:
        gh("pr", "ready", str(n), "--repo", repo, "--undo")
    elif not real and not row["draft"]:
        return
    links = json.loads(gh("pr", "view", str(n), "--repo", repo, "--json", "closingIssuesReferences"))
    issues = {i["number"] for i in links["closingIssuesReferences"] if
              (i["repository"]["owner"]["login"] + "/" + i["repository"]["name"]).lower() == repo.lower()}
    if len(issues) == 1:
        [i] = issues
        if type(i) is not int or i <= 0:
            raise ValueError("Invalid issue")
        path = f"issues/{i}"

        def target():
            issue = api(path, issue=True)
            return live() and issue["state"] == "open" and "pull_request" not in issue and "factory:halt" not in labels(issue)

        if target():
            if "factory:parked" not in labels(api(path, issue=True)):
                try:
                    gh("api", f"repos/{repo}/labels/factory%3Aparked", "--silent", issue=True)
                except RuntimeError:
                    if not target():
                        return
                    gh("label", "create", "factory:parked", "--repo", repo, issue=True)
                if not target():
                    return
                gh("api", "--method", "POST", f"repos/{repo}/{path}/labels", "-f", "labels[]=factory:parked", "--silent", issue=True)
            comment(path, f"Copilot reported blocked work in #{n}. The issue stays open for manual review.",
                    issue=True, verify=target)
    if real:
        comment(f"issues/{n}", "Keeping this draft open because it contains changes beyond toolchain pins. The blocker needs manual review.", verify=live)
    elif (live() or {}).get("draft") is True:
        gh("pr", "close", str(n), "--repo", repo, "--comment", "Closing this draft because Copilot marked the work blocked.")

def inspect_trusted(n, p):
    """Record trusted evidence for the live PR and return it, or None after a revision change."""
    global mode, store
    head, base = p["head"]["sha"], p["base"]["sha"]
    failures = trusted_result(n, base, head) if store else {}
    live = api(f"pulls/{n}")
    if (not same(live, head) or live["number"] != n or live["base"]["sha"] != base
            or not authorized(live)):
        return None
    # Daily canary PRs need not carry the source issue's label. Their complete diff is one fixed file.
    real = False
    if store and mode == "warn":
        count = live["changed_files"]
        if type(count) is not int or count < 0:
            raise ValueError("Invalid change count")
        real = (count > 0 and live["user"]["id"] != 368122559 and not blocked(live)
                and not labels(live) & {"factory:canary", "factory:smoke"})
        if real and count == 1:
            files = api(f"pulls/{n}/files?per_page=100", pages=True)
            if len(files) != 1 or type(files[0]["filename"]) is not str:
                raise ValueError("Incomplete diff")
            real = files[0]["filename"] != "docs/factory-canary.md"
            current = api(f"pulls/{n}")
            if (not same(current, head) or current["base"]["sha"] != base or
                    labels(current) != labels(live) or not authorized(current) or blocked(current) != blocked(live)):
                return None
    if store:
        try:
            passed = not failures if set(failures.values()) != {"check_pending"} else None
            mode = store.record(n, base, head, passed, real)
        except errors:
            store, mode = None, "unverified"
    if not store:
        failures = {"evidence": "state_unverified"}
    outcome = "warned" if mode == "warn" else "blocked"
    observations[n] = [f"trusted_{outcome}_{name.removeprefix('factory/')}:{code}:{head}:{base}"
                       for name, code in failures.items()]
    return live

def reconcile(n):
    q = queue(n)

    def verify(fn, *args):
        try:
            return fn(*args)
        except errors:
            withdrawn(n, q)
            raise

    p = verify(api, f"pulls/{n}")
    if p["number"] != n or p["state"] != "open" or p["base"]["ref"] != "main":
        return
    head, base = p["head"]["sha"], p["base"]["sha"]
    if not all(re.fullmatch("[a-f0-9]{40}", sha) for sha in (head, base)):
        withdrawn(n, q)
        raise ValueError("Invalid PR revision")
    if same(p, head) and q["headRefOid"] == head and authorized(p):
        candidates[n] = p

    def eligible(p):
        return same(p, head) and p["base"]["sha"] == base and not labels(p) & holds and authorized(p) and not blocked(p)

    def gate(p):
        # Warn mode reports failures without holding admission; block mode holds on the first one.
        if not inspect_trusted(n, p):
            return "stale_revision"
        if observations[n] and (mode != "warn" or canary_source(q) or "factory:canary" in labels(p)):
            return observations[n][0]

    if not verify(eligible, p):
        withdrawn(n, q)
        if same(p, head) and not labels(p) & holds and blocked(p):
            reconcile_blocked(n, p)
        return
    for draft in ([True, False] if p["draft"] else [False]):
        rules = verify(queue_rules)
        checks = verify(required, n)
        reason = verify(gate, p)
        q = verify(queue, n)
        p = verify(api, f"pulls/{n}")
        if not rules or not q["isMergeQueueEnabled"]:
            withdrawn(n, q)
            raise ValueError("Native queue not verified")
        if not verify(eligible, p) or p["draft"] != draft or q["headRefOid"] != head:
            reason = "stale_revision"
        elif not reason:
            if draft and not managed(p) or managed(p) and not verify(finished, n, p):
                reason = f"session_waiting:{head}:{base}"
            elif red(checks):
                reason = f"checks_failed:{head}:{base}"
            elif managed(p) and not verify(green, head, rules, checks):
                reason = f"checks_waiting:{head}:{base}"
            elif q["mergeQueueEntry"] is None:
                reason = verify(removal_gate, p, q)
        if not reason:
            # Recheck the independent issuer and PR after the slower session and queue reads.
            reason = verify(gate, p)
            live = verify(api, f"pulls/{n}")
            if not verify(eligible, live) or live["draft"] != draft or managed(live) != managed(p):
                reason = "stale_revision"
        if reason:
            withdrawn(n, q)
            return reason
        if q["mergeQueueEntry"] is not None:
            return
        if q["autoMergeRequest"] is not None:
            withdrawn(n, q)
            return  # Fresh reconciliation after withdrawing a pending request.
        if draft:
            gh("pr", "ready", str(n), "--repo", repo)
    # No strategy or --admin fallback; gh must observe the queue too.
    submission_failed = False
    try:
        gh("pr", "merge", str(n), "--repo", repo, "--auto", "--match-head-commit", head)
    except RuntimeError:
        # The response may be lost after GitHub accepted the request.
        submission_failed = True
    try:
        after = queue(n)
    except (RuntimeError, ValueError, TypeError, KeyError):
        # No receipt. Attempt both withdrawals; neither write can admit a PR.
        try:
            dequeue(q["id"])
        finally:
            gh("pr", "merge", str(n), "--repo", repo, "--disable-auto")
        raise
    q = after
    p = verify(api, f"pulls/{n}")
    if p["state"] == "closed":
        return
    if q["headRefOid"] != head or not verify(eligible, p) or p["draft"] or not q["isMergeQueueEnabled"]:
        withdrawn(n, q)
        return "stale_revision"
    if q["mergeQueueEntry"] is None:
        withdrawn(n, q)
        if submission_failed:
            raise RuntimeError("Admission not confirmed")
        return f"checks_waiting:{head}:{base}"

def public_reason(row, reason):
    """Only publish fixed codes and revision IDs from the PR inventory."""
    for code in ("merge_error", "stale_revision", "queue_unverified"):
        if reason == code:
            return code
    head, base = row["head"]["sha"], row["base"]["sha"]
    if not all(re.fullmatch(r"[a-f0-9]{40}", sha) for sha in (head, base)):
        return "merge_error"
    if reason == f"queue_failed:{head}":
        return f"queue_failed:{head}"
    codes = [f"{code}:{head}:{base}" for code in ("checks_failed", "checks_waiting", "session_waiting")]
    codes.append(f"trusted_blocked_evidence:state_unverified:{head}:{base}")
    for name, reasons in CHECK_REASONS.items():
        for code in reasons | {"check_pending", "check_unverified"}:
            codes.extend(f"trusted_{outcome}_{name.removeprefix('factory/')}:{code}:{head}:{base}"
                         for outcome in ("warned", "blocked"))
    return reason if reason in codes else "stale_revision"


def main():
    global repo, owner, name, allowed, issue_token, store, mode
    repo = os.environ["GH_REPO"]
    owner, name = repo.split("/")
    allowed = json.loads(os.environ["ALLOWED_AUTHORS"])
    if not os.environ["GH_TOKEN"] or not isinstance(allowed, list) or not all(type(a) is str for a in allowed):
        raise SystemExit("Invalid merge credentials or author configuration")
    issue_token = os.environ.pop("ISSUE_TOKEN")
    inventory = api("pulls?state=open&per_page=100", pages=True)
    if (any(type(p["number"]) is not int or p["number"] < 1 or p["state"] != "open" or
            type(p["base"]["ref"]) is not str for p in inventory)
            or len({p["number"] for p in inventory}) != len(inventory)):
        raise ValueError("Incomplete open pull request inventory")
    rows = {p["number"]: p for p in inventory if p["base"]["ref"] == "main"}
    store, mode = None, "unverified"
    try:
        store = Store()
        if store.state != "block":
            open_numbers = {str(n) for n in (p["number"] for p in inventory)}
            store.save(store.state | {"failed": {n: sha for n, sha in store.state["failed"].items() if n in open_numbers}})
        mode = store.mode
    except errors:
        store = None  # Keep reconciling so unknown state withdraws existing admissions.
    skipped, reasons = set(), {}

    def run(n):
        observations.pop(n, None)
        candidates.pop(n, None)
        try:
            reason = reconcile(n)
            # Independent holds still win. Report trusted diagnostics even when no admission was attempted.
            if n in candidates and n not in observations and reason != "stale_revision":
                inspect_trusted(n, candidates[n])
        except errors:
            skipped.add(n)
            reason = "merge_error"
        reasons[n] = reason

    for n in rows:
        run(n)
    # A later PR may latch blocking, or expose a bad ledger. Revisit earlier admissions under that mode.
    if mode == "block":
        for n, prior in list(observations.items()):
            if any(code.startswith("trusted_warned_") for code in prior):
                run(n)
    if mode == "unverified":
        for n, p in candidates.items():
            diagnostic = f"trusted_blocked_evidence:state_unverified:{p['head']['sha']}:{p['base']['sha']}"
            observations[n] = [diagnostic]
            if (reasons.get(n) or "").startswith("trusted_blocked_"):
                reasons[n] = diagnostic
            try:
                withdrawn(n, queue(n))
            except errors:
                skipped.add(n)
                reasons[n] = "merge_error"
    public = [f"{n}:{public_reason(rows[n], code)}" for n, reason in reasons.items()
              for code in dict.fromkeys([*observations.get(n, []), reason]) if code]
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        print("reasons=" + " ".join(public), f"trusted_mode={mode}", sep="\n", file=output)
    if skipped:
        raise SystemExit("Could not reconcile PRs: " + ", ".join(map(str, sorted(skipped))))

if __name__ == "__main__":
    main()
