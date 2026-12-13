"""Reconcile stalled factory work using live GitHub state."""

from datetime import datetime, timedelta, timezone
import hashlib
import json
import os
import re
import subprocess
import sys
from urllib.parse import quote, urlsplit

from scripts.factory.planner import PLAN_FAILED_LABEL, PLAN_FAILED_MARKER, PlanReason
from scripts.factory.owner_identity import is_owner, owner_login
from scripts.factory.sweep_transport import transport


BOT_ID = 41898282
COPILOT_ID = 198982749
DEPENDABOT_ID = 49699333
OWNER_MARKER = "<!-- factory-watchdog:owner:v1 -->"
REPORT_MARKER = "<!-- factory-watchdog:report:v1 -->"
STATE_MARKER = "<!-- factory-watchdog:state:v1 "
PARKING_DAY = "<!-- factory-watchdog:parking-day:v1 "
PROBE_MARKER = "<!-- factory-watchdog:probe:v1 -->"
REQUIRED_CHECKS = {"ci-core", "ci-ios"}
STALL_STOPS = {"factory:halt", "factory:parked", "factory:rejected", "needs:decision",
               "factory:major-pending", "factory:blocked", "blocked"}
WORKFLOW_RUNS = "actions/workflows/factory-watchdog.yml/runs"
TICK_RUNS = "actions/workflows/factory-tick.yml/runs"
ITEM_ERRORS = (KeyError, OSError, TypeError, ValueError, RuntimeError, subprocess.SubprocessError)


class Skipped:
    def __init__(self):
        self.items = set()
        self.preserve = set()
        self.reasons = set()
        self.retries = {}

    def reason(self, number, code):
        if type(number) is int and number > 0:
            self.reasons.add(f"{number}:{code}")

    def retry_count(self, number, kind, count):
        if type(number) is int and number > 0 and count in (0, 1, 2):
            self.retries[number, kind] = 2 - count

    def scan(self, rows, inspect, kind):
        for row in rows:
            try:
                if inspect(row):
                    return
            except ITEM_ERRORS as error:
                number = row.get("number") if isinstance(row, dict) else None
                label = str(number) if type(number) is int and number > 0 else kind
                self.items.add(label)
                if label != kind:
                    self.reason(number, "watchdog_error")
                    self.preserve.update(f"{prefix}:{label}" for prefix in ("planner", "pr", "repair"))
                elif kind == "branches" and isinstance(row, dict) and isinstance(row.get("name"), str):
                    self.preserve.add("branch:" + row["name"])
                print(f"::warning::Watchdog skipped {kind} {label}: {error_description(error)}")

    def output(self):
        if (self.items or self.reasons or self.retries) and os.environ.get("GITHUB_OUTPUT"):
            with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
                if self.items:
                    print("skipped=" + " ".join(sorted(self.items)[:100]), file=output)
                if self.reasons:
                    print("reasons=" + " ".join(sorted(self.reasons)), file=output)
                if self.retries:
                    print("retries=" + " ".join(f"{n}:{k}:{v}" for (n, k), v in sorted(self.retries.items())), file=output)


class GitHubOperationError(RuntimeError):
    pass


def operation_error(args, stderr):
    status = re.search(r"\bHTTP ([1-5][0-9]{2})\b", stderr, re.IGNORECASE)
    http = f"HTTP {status.group(1)}" if status else "HTTP status unavailable"
    operation = "gh operation"
    repo = os.environ.get("GH_REPO", "")
    if args and args[0] == "api" and re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repo):
        prefix = f"repos/{repo}/"
        path = next((urlsplit(arg).path for arg in args[1:] if arg.startswith(prefix)), "")
        if path.startswith(prefix):
            parts = path[len(prefix):].split("/")
            if parts[0] in ("branches", "compare") and len(parts) > 1:
                parts = [parts[0], "{branch}"]
            if all(re.fullmatch(r"[A-Za-z0-9_.{}-]+", part) for part in parts):
                operation = prefix + "/".join(parts)
    return GitHubOperationError(f"{operation}: {http}")


def error_description(error):
    return str(error) if isinstance(error, GitHubOperationError) else type(error).__name__


def timestamp(value):
    return datetime.fromisoformat(value.replace("Z", "+00:00"))


def age(now, value):
    return now - timestamp(value)


def metric(action, number=None):
    event = {"version": 1, "action": action, "time": datetime.now(timezone.utc).isoformat()}
    if number is not None:
        event["number"] = number
    print("factory-metric:v1 " + json.dumps(event, sort_keys=True), flush=True)


def run(*args, allowed=(0,), input_data=None):
    # Replay only the read shapes used by these workers. Fields on gh api
    # silently select POST, so never infer GET from absence of --method.
    if args[:1] == ("api",) and input_data is None:
        paginated = len(args) == 4 and args[1:3] == ("--paginate", "--slurp")
        projected = len(args) == 4 and args[2] == "--jq"
        if paginated or projected or len(args) == 2:
            path = args[-1] if paginated else args[1]
            if not path.startswith("-"):
                try:
                    if paginated:
                        return json.dumps(list(transport.pages(path)))
                    return transport.read(path, options=args[2:] if projected else ())
                except RuntimeError as error:
                    raise operation_error(args, str(error)) from None
    result = transport.command(
        ["gh", *args], input=input_data, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True
    )
    if result.returncode not in allowed:
        raise operation_error(args, result.stderr)
    return result.stdout


def api_pages(path):
    try:
        yield from transport.pages(path)
    except RuntimeError as error:
        raise operation_error(("api", path), str(error)) from None


def api(path, *, paginate=False):
    if paginate:
        rows = []
        for page in api_pages(path):
            if not isinstance(page, list):
                raise ValueError("invalid paginated response")
            rows.extend(page)
        return rows
    return json.loads(run("api", path))


def write(path, *args):
    run("api", "--method", "POST", path, *args)


def write_json(path, method, body):
    return run("api", "--method", method, path, "--input", "-", input_data=json.dumps(body))


def safe_branch(name):
    return bool(re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._/-]*", name)) and name not in {"main", "factory-assets"}


def trusted_pull(pull, repo, allowed):
    author = pull["user"]
    return (
        pull["state"] == "open" and pull["base"]["ref"] == "main" and
        pull["head"]["repo"] is not None and pull["head"]["repo"]["full_name"] == repo and
        (author["login"] in allowed or author["id"] in {COPILOT_ID, DEPENDABOT_ID, BOT_ID})
    )


def stall_pull_eligible(pull, repo, allowed):
    return (trusted_pull(pull, repo, allowed)
            and (pull["user"]["login"] in allowed or pull["user"]["id"] in {COPILOT_ID, DEPENDABOT_ID}
                 or pull["head"]["ref"].startswith("copilot/")
                 or any(user["id"] == COPILOT_ID for user in pull.get("assignees", [])))
            and not STALL_STOPS.intersection(label["name"] for label in pull["labels"])
            and not pull.get("title", "").startswith("Blocked:"))


def check_state(number):
    result = transport.command(
        ["gh", "pr", "checks", str(number), "--repo", os.environ["GH_REPO"], "--required",
         "--json", "name,state,completedAt"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    if result.returncode == 1 and not result.stdout and "no checks reported" in result.stderr:
        return "unknown", None
    if result.returncode not in (0, 1, 8) or not result.stdout:
        status = re.search(r"\bHTTP ([1-5][0-9]{2})\b", result.stderr, re.IGNORECASE)
        http = f"HTTP {status.group(1)}" if status else "HTTP status unavailable"
        raise GitHubOperationError(f"graphql/checks: {http}")
    checks = json.loads(result.stdout)
    names = {check["name"] for check in checks}
    if not REQUIRED_CHECKS <= names:
        return "unknown", None
    required = [check for check in checks if check["name"] in REQUIRED_CHECKS]
    failures = [check for check in required if check["state"] in {"FAILURE", "ERROR", "TIMED_OUT", "ACTION_REQUIRED"}]
    if failures:
        times = [check.get("completedAt") for check in failures]
        if not all(value and not value.startswith("0001-") for value in times):
            return "unknown", None
        return "red", max(times)
    return ("green", None) if all(check["state"] == "SUCCESS" for check in required) else ("unknown", None)


def owner_ping_recent(comments, now):
    return any(comment["user"]["id"] == BOT_ID and OWNER_MARKER in comment.get("body", "") and
               age(now, comment["created_at"]) < timedelta(days=1) for comment in comments)


def stalled(pull, checks, red_since, now):
    if not pull["draft"] and checks != "red":
        return False
    if age(now, pull["updated_at"]) < timedelta(hours=2):
        return False
    if not pull["draft"] and (red_since is None or age(now, red_since) < timedelta(hours=2)):
        return False
    return True


def unchanged(repo, pull):
    current = api(f"repos/{repo}/pulls/{pull['number']}")
    return (current["state"] == "open" and current["head"]["sha"] == pull["head"]["sha"] and
            current["updated_at"] == pull["updated_at"])


def process_branches(repo, skipped=None):
    found = {}
    pulls = api(f"repos/{repo}/pulls?state=all&per_page=100", paginate=True)
    existing = {pull["head"]["ref"] for pull in pulls if pull["head"]["repo"] and
                pull["head"]["repo"]["full_name"] == repo}
    branches = api(f"repos/{repo}/branches?per_page=100", paginate=True)
    def inspect(branch):
        name, sha = branch["name"], branch["commit"]["sha"]
        if not safe_branch(name) or name in existing:
            return
        encoded = quote(name, safe="")
        comparison = api(f"repos/{repo}/compare/main...{encoded}")
        if comparison["ahead_by"] < 1:
            return
        live = api(f"repos/{repo}/branches/{encoded}")
        if live["commit"]["sha"] != sha:
            return
        found[f"branch:{name}"] = {"fingerprint": sha, "text": f"- Branch: `{name}`"}

    (skipped or Skipped()).scan(branches, inspect, "branches")
    return found


def action_pages(path, key):
    page = 1
    while True:
        items = api(f"{path}&per_page=100&page={page}")[key]
        yield from items
        if len(items) < 100:
            return
        page += 1


def queue_removal(repo, number, sha):
    if type(number) is not int or number < 1 or not re.fullmatch(r"[0-9a-f]{40}", sha):
        raise ValueError("invalid queue revision")
    owner, name = repo.split("/")
    query = """query($owner:String!,$name:String!,$number:Int!){
      repository(owner:$owner,name:$name){pullRequest(number:$number){headRefOid mergeQueueEntry{id}
        timelineItems(last:1,itemTypes:[ADDED_TO_MERGE_QUEUE_EVENT,REMOVED_FROM_MERGE_QUEUE_EVENT]){
          nodes{__typename ... on RemovedFromMergeQueueEvent{
            beforeCommit{oid parents(first:3){nodes{oid}}} reason}}
        }
      }}
    }"""
    response = json.loads(run("api", "graphql", "-f", "query=" + query, "-f", "owner=" + owner,
                              "-f", "name=" + name, "-F", f"number={number}"))
    if response.get("errors"):
        raise ValueError("incomplete merge queue history")
    pr = response["data"]["repository"]["pullRequest"]
    if pr["headRefOid"] != sha:
        raise ValueError("queue revision changed")
    events = pr["timelineItems"]["nodes"]
    if not isinstance(events, list) or len(events) > 1:
        raise ValueError("invalid queue history")
    if pr["mergeQueueEntry"] is not None or not events or events[0]["__typename"] == "AddedToMergeQueueEvent":
        return None
    event = events[0]
    if event["__typename"] != "RemovedFromMergeQueueEvent":
        raise ValueError("unverified queue removal")
    if not isinstance(event["reason"], str) or event["reason"].lower() != "failed_checks":
        return None
    # beforeCommit is the synthetic merge group, not the pull request head.
    parents = event["beforeCommit"]["parents"]["nodes"]
    if not isinstance(parents, list) or len(parents) != 2 or not all(
        re.fullmatch(r"[0-9a-f]{40}", p["oid"]) for p in parents
    ):
        raise ValueError("unverified merge group parents")
    return event["beforeCommit"]["oid"] if sha == parents[1]["oid"] else None


def group_failures(repo, group):
    if not isinstance(group, str) or not re.fullmatch(r"[a-f0-9]{40}", group):
        return
    for name in sorted(REQUIRED_CHECKS):
        try:
            page = api(f"repos/{repo}/commits/{group}/check-runs?check_name={name}"
                       "&app_id=15368&filter=latest&per_page=2")
            if page["total_count"] != 1 or len(page["check_runs"]) != 1:
                continue
            check = page["check_runs"][0]
            if (check["name"] == name and check["app"]["id"] == 15368 and check["head_sha"] == group
                    and check["status"] == "completed" and
                    check["conclusion"] in {"failure", "timed_out", "action_required"}):
                yield name
        except ITEM_ERRORS:
            continue  # Supplemental detail never overrides GitHub's verified dequeue.


def repair_limit_reached(repo, pull, allowed, checks, skipped=None, *, failed_queue=False):
    author = pull["user"]
    copilot = (author.get("type") == "Bot" and author["id"] == COPILOT_ID or
               author.get("type") == "User" and author["login"] in allowed and
               any(user["id"] == COPILOT_ID for user in pull.get("assignees", [])))
    if not copilot:
        return False
    number = pull["number"]
    template = re.compile(
        rf"@copilot Repair the (?:merge conflict or failed required checks|"
        rf"trusted factory check \(factory/(?:invariants|privacy|plan-scope|review)\)|failed merge-group checks"
        rf"(?: \((?:ci-core|ci-ios|ci-core, ci-ios)\))?) "
        rf"on PR #{number} at ([0-9a-f]{{40}})\."
        r"\n\n<!-- factory-watchdog:nudge:v1:\1 -->"
    )
    comments = api(f"repos/{repo}/issues/{number}/comments?per_page=100", paginate=True)
    heads = {match[1] for comment in comments if is_owner(comment["user"])
             and (match := template.fullmatch(comment.get("body") or ""))}
    if skipped is not None:
        skipped.retry_count(number, "repair", len(heads))
        if failed_queue:
            sha = pull["head"]["sha"]
            if sha in heads:
                skipped.reason(number, f"queue_repair_sent:{sha}")
            elif len(heads) >= 2:
                skipped.reason(number, f"queue_repair_limit:{sha}")
    if len(heads) < 2:
        return False
    live = api(f"repos/{repo}/pulls/{number}")
    if (not trusted_pull(live, repo, allowed) or live["head"]["sha"] != pull["head"]["sha"] or
            any(label["name"] == "factory:halt" for label in live["labels"])):
        return False
    if failed_queue or live["mergeable_state"] == "dirty":
        return True
    if pull["draft"]:
        checks, _ = check_state(number)
    return checks != "green"


def process_pulls(repo, allowed, now, skipped=None):
    from .guardrail_report import reconcile_red

    found = {}
    skipped = skipped or Skipped()
    pulls = api(f"repos/{repo}/pulls?state=open&base=main&per_page=100", paginate=True)
    def request(method, path, body=None):
        route = f"repos/{repo}/{path}"
        return api(route) if method == "GET" else write_json(route, method, body)

    def inspect(pull):
        from .smoke_identity import recovery_pull

        trusted = trusted_pull(pull, repo, allowed)
        if any(label["name"] == "factory:halt" for label in pull["labels"]):
            return
        if not trusted and not (recovery_pull(pull) and trusted_pull(pull, repo, {pull["user"]["login"]})):
            return
        if os.environ.get("FACTORY_TICK") == "true" and os.environ.get("GITHUB_REF") == "refs/heads/main":
            reconcile_red(request, pull, repo, allowed)
        number = pull["number"]
        sha = pull["head"]["sha"]
        failed_queue = False
        try:
            group = queue_removal(repo, number, sha)
            failed_queue = group is not None
            if failed_queue:
                skipped.reason(number, f"queue_failed:{sha}")
                for name in group_failures(repo, group):
                    skipped.reason(number, f"queue_{name}:{sha}:{group}")
        except ITEM_ERRORS as error:
            skipped.items.add(str(number))
            skipped.reason(number, "queue_unverified")
            print(f"::warning::Queue history unavailable for #{number}: {error_description(error)}")
        if not trusted:
            return
        checks, red_since = ("unknown", None) if pull["draft"] else check_state(number)
        if repair_limit_reached(repo, pull, allowed, checks, skipped, failed_queue=failed_queue):
            skipped.reason(number, "repair_limit")
            sha = pull["head"]["sha"]
            found[f"repair:{number}"] = {"fingerprint": sha,
                                         "text": f"- #{number} at `{sha}`: two repair requests used; no more nudges."}
            return
        if not stalled(pull, checks, red_since, now) or not unchanged(repo, pull):
            return
        fingerprint = hashlib.sha256(
            (pull["head"]["sha"] + pull["updated_at"]).encode()
        ).hexdigest()
        reason = "draft" if pull["draft"] else "red checks"
        found[f"pr:{number}"] = {"fingerprint": fingerprint, "text": f"- #{number}: {reason}",
                                 "inbox_alert": stall_pull_eligible(pull, repo, allowed)}

    skipped.scan(pulls, inspect, "pulls")
    return found


def report_state(body):
    match = re.search(re.escape(STATE_MARKER) + r"(\{[^\n]*\}) -->", body)
    if not match:
        raise ValueError("missing report state")
    state = json.loads(match.group(1))
    if not isinstance(state, dict):
        raise ValueError("invalid report state")
    for key, entry in state.items():
        if (not isinstance(key, str) or not isinstance(entry, dict) or
                not isinstance(entry.get("fingerprint"), str) or
                not isinstance(entry.get("since"), str)):
            raise ValueError("invalid report entry")
        timestamp(entry["since"])
    return state


def planner_failures(repo, issues, skipped, now):
    from scripts.factory.planner_recovery import manual, reconcile

    recover = (os.environ.get("FACTORY_PLANNER_ENABLED") == "true"
               and os.environ.get("GITHUB_REF") == "refs/heads/main"
               and os.environ.get("GITHUB_RUN_ATTEMPT") == "1"
               and (os.environ.get("FACTORY_TICK") == "true"
                    or os.environ.get("GITHUB_EVENT_NAME") == "workflow_dispatch"))
    allowed = frozenset(json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"])) if recover else frozenset()
    found = {}
    def inspect(issue):
        labels = {label["name"] for label in issue.get("labels", [])}
        if "pull_request" in issue:
            return
        if recover and {PLAN_FAILED_LABEL, "plan:posted"} <= labels:
            found[f"planner:{issue['number']}"] = manual(issue["number"])
            return
        if PLAN_FAILED_LABEL not in labels or "plan:posted" in labels:
            if recover and (entry := reconcile(repo, issue, now, allowed, api, write_json, skipped=skipped)):
                found[f"planner:{issue['number']}"] = entry
            return
        number = issue["number"]
        comments = api(f"repos/{repo}/issues/{number}/comments?per_page=100", paginate=True)
        for comment in reversed(comments):
            if comment["user"]["id"] != BOT_ID or comment["created_at"] != comment["updated_at"]:
                continue
            match = re.fullmatch(re.escape(PLAN_FAILED_MARKER) + r"([a-z_]+) -->", comment["body"])
            if not match:
                continue
            try:
                reason = PlanReason(match[1])
            except ValueError:
                continue
            found[f"planner:{number}"] = {"fingerprint": str(comment["id"]),
                                           "text": f"- #{number}: planner retry failed (`{reason.value}`)"}
            break
        else:
            if recover:
                found[f"planner:{number}"] = manual(number)
    skipped.scan(issues, inspect, "planner")
    return found


def assignment_slot_holders(repo, issues):
    stops = {"factory:halt", "factory:parked", "factory:rejected"}
    logins = {"copilot-swe-agent", "copilot-swe-agent[bot]"}
    def copilot_authored(pull):
        head = pull["head"]
        return (pull["user"]["id"] == COPILOT_ID or
                (head["repo"] or {}).get("full_name") == repo and head["ref"].startswith("copilot/"))

    pulls = api(f"repos/{repo}/pulls?state=open&per_page=100", paginate=True)
    managed = {pr["number"]: pr for pr in pulls if copilot_authored(pr) or
               any(a["id"] == COPILOT_ID for a in pr["assignees"])}
    holders = [f"PR #{n}" for n, pr in sorted(managed.items()) if not stops.intersection(
        label["name"] for label in pr["labels"])]
    closing = re.compile(r"^\s*(?:- )?(?:fix(?:es|ed)?|clos(?:e|es|ed)|resolv(?:e|es|ed)) +#([1-9][0-9]*)[. \t]*$",
                         re.IGNORECASE | re.MULTILINE)
    owner, name = repo.split("/")
    query = """query($owner:String!,$name:String!,$number:Int!){
      repository(owner:$owner,name:$name){issue(number:$number){
        timelineItems(last:100,itemTypes:[ASSIGNED_EVENT]){
          nodes{... on AssignedEvent{createdAt assignee{... on Bot{login} ... on User{login}}}}
        }
        closedByPullRequestsReferences(first:100,includeClosedPrs:true){
          nodes{number state createdAt author{login} headRefName repository{nameWithOwner}}
        }
      }}
    }"""
    for issue in sorted(issues, key=lambda row: row["number"]):
        if ("pull_request" in issue or issue["state"] != "open"
                or stops.intersection(label["name"] for label in issue["labels"])
                or not any(a["id"] == COPILOT_ID or a["login"] == "copilot-swe-agent[bot]"
                           for a in issue["assignees"])):
            continue
        number = issue["number"]
        if type(number) is not int or number < 1:
            raise ValueError("invalid issue number")
        result = json.loads(run("api", "graphql", "-f", "query=" + query, "-f", "owner=" + owner,
                                "-f", "name=" + name, "-F", f"number={number}"))
        if result.get("errors"):
            raise ValueError("invalid assignment links")
        linked = result["data"]["repository"]["issue"]
        assigned = max((row["createdAt"] for row in linked["timelineItems"]["nodes"]
                        if (row.get("assignee") or {}).get("login") in logins), default=None)
        if assigned and (
            any(pr["created_at"] >= assigned and str(number) in closing.findall(pr["body"] or "")
                for pr in managed.values() if copilot_authored(pr))
            or any(pr["repository"]["nameWithOwner"] == repo and pr["createdAt"] >= assigned and
                   (pr["number"] in managed if pr["state"] == "OPEN" else
                    (pr["author"] or {}).get("login") in logins or pr["headRefName"].startswith("copilot/"))
                   for pr in linked["closedByPullRequestsReferences"]["nodes"])
        ):
            continue
        holders.append(f"issue #{number}")
    return holders


def process_report(repo, found, now, skipped=None):
    issues_path = f"repos/{repo}/issues?state=open&per_page=100"
    issues = api(issues_path, paginate=True)
    skipped = skipped or Skipped()
    reports = [issue for issue in issues if "pull_request" not in issue and
               issue["user"]["id"] == BOT_ID and REPORT_MARKER in (issue.get("body") or "")]
    if len(reports) > 1:
        raise ValueError("multiple watchdog reports")
    report = reports[0] if reports else None
    recovering = (os.environ.get("FACTORY_RUNNER_RECOVERY") == "true" and
                  os.environ.get("GITHUB_REF") == "refs/heads/main" and
                  os.environ.get("GITHUB_RUN_ATTEMPT") == "1")
    if report and any(label["name"] == "factory:halt" for label in report["labels"]):
        return False
    found = found | planner_failures(repo, issues, skipped, now)
    clear = False
    if recovering:
        from scripts.factory.runner_recovery import KEY, reconcile

        try:
            health, paused = reconcile(repo, set(json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"])), now, skipped)
            found.update(health)
            clear = not paused
        except ITEM_ERRORS as error:
            print(f"::warning::Runner outage check incomplete: {error_description(error)}")
            skipped.items.add("runner")
            skipped.preserve.add(KEY)
    else:
        # A workflow rerun cannot reset the persisted outage.
        skipped.preserve.add("runner:health")
    prior = report["body"] if report else ""
    if os.environ.get("FACTORY_TICK") == "true":
        check_schedule_health(repo, os.environ["GITHUB_EVENT_NAME"], now)
    day = re.search(r"(?m)^" + re.escape(PARKING_DAY) + r"(\d{4}-\d{2}-\d{2}) -->$", prior)
    parking_day = day[1] if day else ""
    parked = [issue for issue in issues if "pull_request" not in issue and
              any(label["name"] == "factory:parked" for label in issue.get("labels", []))]
    unparked = False
    if parked and os.environ.get("FACTORY_TICK") == "true" and parking_day != now.date().isoformat():
        from scripts.factory.parking import resume

        allowed = {login.casefold() for login in json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"])}
        errors = Skipped()
        # Tick already runs decisions. Only inspect parked issues here.
        def inspect(issue):
            nonlocal unparked
            if resume(repo, issue, allowed) == "unparked":
                unparked = True
        errors.scan(parked, inspect, "parking")
        skipped.items.update(errors.items)
        skipped.reasons.update(errors.reasons)
        if not errors.items:
            parking_day = now.date().isoformat()
    slots = None
    if os.environ.get("FACTORY_ASSIGN_ENABLED") == "true":
        try:
            live_issues = api(issues_path, paginate=True) if unparked else issues
            holders = assignment_slot_holders(repo, live_issues)
            if holders or report or found or parking_day:
                slots = "Assignment slot holders: " + ("; ".join(holders) or "none") + "."
        except ITEM_ERRORS as error:
            print(f"::warning::Assignment slots not verified: {error_description(error)}")
            skipped.items.add("slots")
            slots = "Assignment slot holders: could not verify."
    if not report and not found and not parking_day and slots is None:
        return clear
    previous = report_state(report["body"]) if report else {}
    state = {}
    unverified = set(previous).intersection(skipped.preserve).difference(found)
    for key in unverified:
        found[key] = {"fingerprint": previous[key]["fingerprint"], "text": f"- `{key}`: could not verify."}
    for key, item in sorted(found.items()):
        old = previous.get(key, {})
        since = old.get("since") if old.get("fingerprint") == item["fingerprint"] else None
        state[key] = {"fingerprint": item["fingerprint"], "since": since or now.isoformat()}
    visible = {
        key for key, entry in state.items()
        if not key.startswith("branch:") or age(now, entry["since"]) >= timedelta(minutes=30)
    }
    lines = [found[key]["text"] for key in sorted(visible)] or ["No stalled work."]
    if slots is not None:
        lines += ["", slots]
    inboxes = [issue["number"] for issue in issues if "pull_request" not in issue and
               issue["user"]["id"] == BOT_ID and issue.get("title") == "Decisions" and
               issue.get("body") == "<!-- factory-decisions-inbox:v1 -->"]
    waiting = sorted(issue["number"] for issue in issues if "pull_request" not in issue and
                     any(label["name"] == "needs:decision" for label in issue.get("labels", [])))
    if waiting and len(inboxes) == 1:
        lines += ["", f"[Decisions inbox](https://github.com/{repo}/issues/{inboxes[0]})",
                  "Waiting: " + ", ".join(f"#{number}" for number in waiting)]
    markers = [REPORT_MARKER, STATE_MARKER + json.dumps(state, sort_keys=True) + " -->"]
    if parking_day:
        markers.append(PARKING_DAY + parking_day + " -->")
    body = "\n".join(markers) + "\n\n" + "\n".join(lines)

    def report_current():
        if not recovering:
            return True
        live = api(f"repos/{repo}/issues/{number}")
        return (live["state"] == "open" and live["user"]["id"] == BOT_ID
                and live["body"] == report["body"]
                and {label["name"] for label in live["labels"]} == {label["name"] for label in report["labels"]}
                and not any(label["name"] == "factory:halt" for label in live["labels"]))

    if not report:
        labels = api(f"repos/{repo}/labels?per_page=100", paginate=True)
        if not any(label["name"] == "factory:stalled" for label in labels):
            run("label", "create", "factory:stalled", "--repo", repo, "--color", "b60205")
            metric("stalled_label_created")
        output = write_json(f"repos/{repo}/issues", "POST",
                            {"title": "Factory stalled work", "body": body, "labels": ["factory:stalled"]})
        number = json.loads(output)["number"]
        report = {"body": body, "labels": [{"name": "factory:stalled"}]}
        metric("report_created", number)
    else:
        number = report["number"]
        if "factory:stalled" not in {label["name"] for label in report["labels"]}:
            if not report_current():
                return False
            write(f"repos/{repo}/issues/{number}/labels", "-f", "labels[]=factory:stalled")
            report = report | {"labels": [*report["labels"], {"name": "factory:stalled"}]}
            metric("report_labeled", number)
        if report["body"] != body:
            if not report_current():
                return False
            write_json(f"repos/{repo}/issues/{number}", "PATCH", {"body": body})
            report = report | {"body": body}
            metric("report_updated", number)
    ping_items = [found[key]["text"] for key in sorted(visible - unverified)
                  if not key.startswith(("repair:", "planner:")) and not found[key].get("inbox_alert")
                  and age(now, state[key]["since"]) >= timedelta(hours=2, minutes=30 if key.startswith("branch:") else 0)]
    if ping_items:
        since = quote((now - timedelta(days=1)).isoformat(), safe="")
        comments = api(f"repos/{repo}/issues/comments?since={since}&per_page=100", paginate=True)
        if not owner_ping_recent(comments, now) and report_current():
            write(f"repos/{repo}/issues/{number}/comments", "-f",
                  f"body=@{owner_login()} Please check this stalled work:\n" + "\n".join(ping_items) + f"\n\n{OWNER_MARKER}")
            metric("owner_notified", number)
    return clear


def label_since(repo, number, name):
    events = api(f"repos/{repo}/issues/{number}/events?per_page=100", paginate=True)
    times = [event["created_at"] for event in events if event["event"] == "labeled" and
             event.get("label") and event["label"]["name"] == name]
    if not times:
        raise ValueError("missing label event")
    return max(times)


def process_issues(repo, now, assign_enabled, skipped=None):
    skipped = skipped or Skipped()
    if assign_enabled:
        ideas = api(f"repos/{repo}/issues?state=open&labels=plan%3Aposted&per_page=100", paginate=True)
        def assign(issue):
            labels = {label["name"] for label in issue["labels"]}
            if ("pull_request" in issue or issue["assignees"] or
                    labels & {"needs:decision", "factory:halt", "factory:parked", "factory:rejected"}):
                return
            if age(now, label_since(repo, issue["number"], "plan:posted")) >= timedelta(hours=1):
                run("workflow", "run", "factory-assign.yml", "--repo", repo, "--ref", "main")
                metric("assignment_reconcile_requested", issue["number"])
                return True
        skipped.scan(ideas, assign, "assignment")
    decisions = api(f"repos/{repo}/issues?state=open&labels=needs%3Adecision&per_page=100", paginate=True)
    def remind(issue):
        if ("pull_request" not in issue and not any(label["name"] == "factory:halt" for label in issue["labels"])
                and age(now, label_since(repo, issue["number"], "needs:decision")) >= timedelta(hours=48)):
            run("workflow", "run", "factory-decisions.yml", "--repo", repo, "--ref", "main")
            metric("decision_reconcile_requested", issue["number"])
            return True
    skipped.scan(decisions, remind, "decisions")


def probe_copilot(repo, value):
    if not is_owner({"login": os.environ.get("GITHUB_ACTOR")}) or not re.fullmatch(r"[1-9][0-9]*", value):
        raise ValueError("invalid probe dispatch")
    number = int(value)
    pull = api(f"repos/{repo}/pulls/{number}")
    labels = {label["name"] for label in pull["labels"]}
    if not (pull["state"] == "open" and pull["draft"] and
            is_owner(pull["user"]) and pull["base"]["ref"] == "main" and
            pull["head"]["repo"] is not None and pull["head"]["repo"]["full_name"] == repo and
            "factory:halt" in labels and PROBE_MARKER in (pull.get("body") or "")):
        raise ValueError("invalid probe pull request")
    comments = api(f"repos/{repo}/issues/{number}/comments?per_page=100", paginate=True)
    if any(comment["user"]["id"] == BOT_ID and PROBE_MARKER in comment.get("body", "")
           for comment in comments):
        return
    body = "@copilot Synthetic trigger test: reply TEST_ACK and do not change files. " + PROBE_MARKER
    write(f"repos/{repo}/issues/{number}/comments", "-f", f"body={body}")
    metric("copilot_probe", number)


def check_schedule_health(repo, event, now):
    if event == "schedule":
        return
    since = quote((now - timedelta(days=1)).isoformat(), safe="")
    runs = api(f"repos/{repo}/{TICK_RUNS}?event=schedule&created=%3E%3D{since}&per_page=1")
    if runs["total_count"] == 0:
        print("::warning::No scheduled factory tick seen in the last 24 hours.")
        metric("schedule_missing_24h")


def reconciled_recently(repo, now):
    cooldown = timedelta(minutes=25)
    runs = f"repos/{repo}/{WORKFLOW_RUNS}?branch=main&status=completed"
    for candidate in action_pages(runs, "workflow_runs"):
        if age(now, candidate["updated_at"]) >= cooldown:
            continue
        jobs = api(f"repos/{repo}/actions/runs/{candidate['id']}/attempts/{candidate['run_attempt']}/jobs")
        # A failure in another job does not invalidate completed reconciliation.
        if any(step["name"] == "Reconcile stalled work" and step["conclusion"] == "success"
               and age(now, step["completed_at"]) < cooldown
               for job in jobs["jobs"] if job["name"] == "watchdog" for step in (job["steps"] or [])):
            return True
    return False


def check_history():
    repo = os.environ["GH_REPO"]
    now = datetime.now(timezone.utc)
    check_schedule_health(repo, os.environ["GITHUB_EVENT_NAME"], now)
    maintenance = os.environ.get("FACTORY_PROBE_PR")
    should_run = maintenance or not reconciled_recently(repo, now)
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        output.write(f"run={str(bool(should_run)).lower()}\n")


def main():
    repo = os.environ["GH_REPO"]
    probe = os.environ.get("FACTORY_PROBE_PR", "")
    if probe:
        probe_copilot(repo, probe)
        return
    allowed = json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"])
    if not isinstance(allowed, list) or not allowed or not all(isinstance(user, str) for user in allowed):
        raise ValueError("invalid author allowlist")
    now = datetime.now(timezone.utc)
    failures = []
    found = {}
    skipped = Skipped()
    for name, operation, args in (
        ("branches", process_branches, (repo, skipped)),
        ("pull requests", process_pulls, (repo, set(allowed), now, skipped)),
        ("issues", process_issues, (repo, now, os.environ.get("FACTORY_ASSIGN_ENABLED") == "true", skipped)),
    ):
        if os.environ.get("FACTORY_TICK") == "true" and name == "issues":
            continue  # Tick runs the assignment and decision controllers.
        try:
            result = operation(*args)
            if name != "issues":
                found.update(result)
        except (KeyError, OSError, TypeError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
            print(f"Watchdog {name} failed: {error_description(error)}", file=sys.stderr)
            failures.append(name)
    if not any(name in failures for name in ("branches", "pull requests")):
        try:
            clear = process_report(repo, found, now, skipped)
            if clear and not failures and os.environ.get("GITHUB_OUTPUT"):
                with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
                    print("recovery_clear=true", file=output)
        except (KeyError, OSError, TypeError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
            print(f"Watchdog report failed: {error_description(error)}", file=sys.stderr)
            failures.append("report")
    skipped.output()
    if failures:
        raise RuntimeError("watchdog reconciliation incomplete")


if __name__ == "__main__":
    try:
        args = sys.argv[1:]
        if args == ["--check-history"]:
            check_history()
        elif not args:
            main()
        else:
            raise ValueError("invalid watchdog arguments")
    except (KeyError, OSError, TypeError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        print(f"Watchdog failed: {error_description(error)}", file=sys.stderr)
        sys.exit(1)
    finally:
        transport.output()
