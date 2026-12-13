"""Reconcile native queue entries against live, independently issued evidence."""

from datetime import datetime
import json
import os
import re
import subprocess
from urllib.parse import quote

holds = {"factory:halt", "factory:parked", "needs:decision", "factory:major-pending", "factory:rejected",
         "blocked", "factory:blocked"}
trusted = {"factory/invariants", "factory/privacy", "factory/plan-scope", "factory/review"}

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
    return [c for page in pages for c in page["check_runs"]]

def trusted_result(n, base, head):
    issuer, writer = os.environ["FACTORY_CHECKS_APP_ID"], os.environ["FACTORY_APP_ID"]
    unknown = f"trusted_unverified:{head}:{base}"
    if issuer != "6187041" or not re.fullmatch("[1-9][0-9]*", writer) or issuer == writer:
        return unknown
    latest = {}
    for run in check_runs(head):
        name = run["name"]
        if name in trusted and (run.get("app") or {}).get("id") == int(issuer):
            if name not in latest or run["id"] > latest[name]["id"]:
                latest[name] = run
    identity = f"factory:v1:{n}:{base}:{head}"
    for name in sorted(trusted):
        run = latest.get(name)
        suffix = name.removeprefix("factory/")
        if (not run or run["head_sha"] != head or run.get("external_id") != identity
                or run["status"] != "completed"):
            return f"trusted_unverified_{suffix}:{head}:{base}"
        if run["conclusion"] != "success":
            return f"trusted_failed_{suffix}:{head}:{base}"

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

def reconcile(n):
    q = queue(n)

    def verify(fn, *args):
        try:
            return fn(*args)
        except (ValueError, KeyError, TypeError, RuntimeError):
            withdrawn(n, q)
            raise

    p = verify(api, f"pulls/{n}")
    if p["state"] != "open" or p["base"]["ref"] != "main":
        return
    head, base = p["head"]["sha"], p["base"]["sha"]
    if not all(re.fullmatch("[a-f0-9]{40}", sha) for sha in (head, base)):
        withdrawn(n, q)
        raise ValueError("Invalid PR revision")
    def eligible(p):
        return same(p, head) and p["base"]["sha"] == base and not labels(p) & holds and authorized(p) and not blocked(p)

    if not verify(eligible, p):
        withdrawn(n, q)
        if same(p, head) and not labels(p) & holds and blocked(p):
            reconcile_blocked(n, p)
        return
    for draft in ([True, False] if p["draft"] else [False]):
        rules = verify(queue_rules)
        checks = verify(required, n)
        reason = verify(trusted_result, n, base, head)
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
            reason = verify(trusted_result, n, base, head)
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
    codes = ["trusted_unverified", "checks_failed", "checks_waiting", "session_waiting"]
    for name in trusted:
        codes.extend(f"trusted_{status}_{name.split('/')[1]}" for status in ("failed", "unverified"))
    for code in codes:
        public = f"{code}:{head}:{base}"
        if reason == public:
            return public
    return "stale_revision"


def main():
    global repo, owner, name, allowed, issue_token
    repo = os.environ["GH_REPO"]
    owner, name = repo.split("/")
    allowed = json.loads(os.environ["ALLOWED_AUTHORS"])
    if not os.environ["GH_TOKEN"] or not isinstance(allowed, list) or not all(type(a) is str for a in allowed):
        raise SystemExit("Invalid merge credentials or author configuration")
    issue_token = os.environ.pop("ISSUE_TOKEN")
    skipped, reasons = [], []
    for row in api("pulls?state=open&base=main&per_page=100", pages=True):
        n = row["number"]
        if type(n) is not int or n <= 0:
            raise ValueError("Invalid PR number")
        try:
            reason = reconcile(n)
        except (RuntimeError, ValueError, KeyError, TypeError):
            skipped.append(str(n))
            reason = "merge_error"
        if reason:
            reasons.append(f"{n}:{public_reason(row, reason)}")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        print("reasons=" + " ".join(reasons), file=output)
    if skipped:
        raise SystemExit("Could not reconcile PRs: " + ", ".join(skipped))

if __name__ == "__main__":
    main()
