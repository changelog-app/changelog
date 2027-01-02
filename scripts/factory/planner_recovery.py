"""One retry budget per issue revision; controller resumes partial publish or retries a missing plan."""

from datetime import datetime, timedelta
import json
import re

from scripts.factory.planner import (
    ACTION_BOT_ID, check_design, PLAN_FAILED_LABEL, PLAN_FAILED_MARKER, InvalidPlan, PlanReason, admitted_issue, check_files, check_plan,
    parse_comment, retry_context, revision, sensitive_areas, verify_comment,
)


WORKFLOW = "actions/workflows/factory-planner.lock.yml"
PREFIX = "<!-- factory-plan-retry:v1:"
RETRY = re.compile(re.escape(PREFIX) + r"([12]):([a-f0-9]{64}):([a-f0-9]{64}) -->")
LIMIT = 2
WAIT = timedelta(minutes=30)  # Without a sign of planning. A run at work can take longer: `working`.
STOPS = {"factory:halt", "factory:parked", "factory:rejected", PLAN_FAILED_LABEL, "factory:blocked",
         "blocked", "factory:major-pending", "plan:posted", "design:needed", "design:iterating", "shelved"}


def bot(comment):
    return (comment.get("user") or {}).get("id") == ACTION_BOT_ID


def eligible(issue, allowed):
    """Open, unassigned, unstopped idea from an allowlisted author (or the exact factory one)."""
    labels = {label["name"] for label in issue["labels"]}
    if "pull_request" in issue or issue["state"] != "open" or labels & STOPS or issue["assignees"]:
        return False
    if not admitted_issue(issue["user"]["login"], issue, allowed):
        return False
    try:
        sensitive_areas(issue["body"])
    except InvalidPlan:
        return False
    return True


def retries(comments, issue):
    """Retry markers spent on the current revision."""
    current = revision(issue)
    return [c for c in comments if bot(c) and (m := RETRY.fullmatch(c["body"])) and (m[2], m[3]) == current]


def retry(repo, issue, comments, reason, write_json):
    """Spend one marker and dispatch, or mark the issue failed once the budget is gone."""
    number, spent = issue["number"], len(retries(comments, issue))
    path = f"repos/{repo}/issues/{number}"
    if spent >= LIMIT:
        write_json(f"{path}/comments", "POST", {"body": (
            f"{PLAN_FAILED_MARKER}{reason} -->\nPlanning stopped: {LIMIT + 1} attempts gave no usable plan (`{reason}`). "
            "Edit the idea's title or text and the factory plans it again.")})
        write_json(f"{path}/labels", "POST", {"labels": [PLAN_FAILED_LABEL]})
        return False
    title, body = revision(issue)
    # Marker first: a lost dispatch response still spends the retry.
    write_json(f"{path}/comments", "POST", {"body": f"{PREFIX}{spent + 1}:{title}:{body} -->"})
    write_json(f"repos/{repo}/{WORKFLOW}/dispatches", "POST", {"ref": "main", "inputs": {
        "issue_number": str(number), "reason": reason, "title_hash": title, "input_hash": body,
        "aw_context": json.dumps(retry_context(number, issue["user"]["login"])),
    }})
    return True


DESIGN_FIRST = "<!-- factory-design-first:v1 -->"


def verify_design(repo, issue, plan):
    """Coordinator 2026-12-21 (#541 drifted from #528's mockups): `design:approved` → map every approved mockup."""
    from scripts.factory.design import approved_mockups

    labelled = "design:approved" in {label["name"] for label in issue.get("labels", [])}
    try:
        required = approved_mockups(repo, issue["number"]) if labelled else ()
    except (KeyError, IndexError, TypeError, ValueError):  # Unreadable approval: bounded retries, then plan-failed.
        raise InvalidPlan(PlanReason.DESIGN_SHOTS) from None
    check_design(plan, labelled, required)


def verified(repo, issue, comment):
    """The plan in a comment of the bot, if it may be published. The same for the route and for a publish it left unfinished."""
    from scripts.factory import decided

    plan = parse_comment(comment.get("body"))
    check_plan(plan, issue["body"])
    decided.check(repo, issue["number"], comment, plan)
    check_files(issue, comment["body"])
    verify_design(repo, issue, plan)
    return plan


def deferred(issue, plan):
    """Owner 2026-12-21 (ADR 0020): UI change no merged design covers → designer rounds before any build plan."""
    return plan.needs_design and "design:approved" not in {label["name"] for label in issue.get("labels", [])}


def defer_to_design(comment_path, labels_path, plan, write_json):
    """Strip the plan marker (planning runs again after the design merges) and start the designer."""
    notes = " ".join(plan.design.split())
    write_json(comment_path, "PATCH", {"body": (
        "Design first. This idea changes what people see, and no merged design covers it yet. The designer will post "
        "rounds here; planning starts after the design merges.\n\n"
        f"Planner's design notes: {notes}\n\n{DESIGN_FIRST}")})
    write_json(labels_path, "POST", {"labels": ["design:needed"]})


def resume(repo, issue, comments, plan_comment, write_json):
    """Finish a publish the planner route started: input marker, decision label, plan:posted."""
    number = issue["number"]
    path = f"repos/{repo}/issues/{number}"
    try:
        verify_comment(plan_comment, number)
        plan = verified(repo, issue, plan_comment)
    except InvalidPlan as error:
        # It would fail every wake without a trace: drop it and spend the bounded retry. #690 (2026-12-24): the security
        # scan's warning above the plan made it unreadable, and the idea sat wedged for 2 h 46 min.
        write_json(f"repos/{repo}/issues/comments/{int(plan_comment['id'])}", "DELETE", {})
        return retry(repo, issue, comments, error.reason.value, write_json)
    if deferred(issue, plan):  # Route died before its deferral: never publish a plan that needs a design first.
        return defer_to_design(f"repos/{repo}/issues/comments/{int(plan_comment['id'])}", f"{path}/labels", plan,
                               write_json)
    marker = "<!-- factory-input:v2:%s:%s -->" % revision(issue)
    if not any(bot(c) and c["body"] == marker for c in comments):
        write_json(f"{path}/comments", "POST", {"body": marker})
    labels = {label["name"] for label in issue["labels"]}
    if plan.decision_needed and not labels & {"needs:decision", "decision:made"}:
        write_json(f"{path}/labels", "POST", {"labels": ["needs:decision"]})
    write_json(f"{path}/labels", "POST", {"labels": ["plan:posted"]})


def corrected(repo, issue, api, write_json):
    """A bot `factory:plan-failed` clears once the idea's title or body changed: retries count per revision, so the
    corrected idea gets its own two (coordinator 2026-12-23, stale holds). Owner labels, halts and other stops stay."""
    labels = {label["name"] for label in issue["labels"]}
    if PLAN_FAILED_LABEL not in labels or labels & (STOPS - {PLAN_FAILED_LABEL}) or issue["state"] != "open":
        return False
    path = f"repos/{repo}/issues/{issue['number']}"
    comments = api(f"{path}/comments?per_page=100", paginate=True)
    if not any(bot(c) and c["body"].startswith(PLAN_FAILED_MARKER) for c in comments) or retries(comments, issue):
        return False
    events = [e for e in api(f"{path}/events?per_page=100", paginate=True)
              if e["event"] in {"labeled", "unlabeled"} and e["label"]["name"] == PLAN_FAILED_LABEL]
    latest = max(events, key=lambda e: (e["created_at"], e["id"]), default=None)
    if not latest or latest["event"] != "labeled" or (latest.get("actor") or {}).get("id") != ACTION_BOT_ID:
        return False
    write_json(f"{path}/labels/{PLAN_FAILED_LABEL.replace(':', '%3A')}", "DELETE", {})
    write_json(f"{path}/comments", "POST", {"body": "Planning again: the idea changed after the plan failed."})
    return True


def working(repo, number, api):
    """A planner run for this idea hasn't ended: queued, planning or publishing. Never lost, however long it takes (#938 got a second one)."""
    titles = (f"Factory planner, idea {number}", f"Factory Planner, idea {number}")  # Its `run-name`, and until 2027-01-02: can go on 2027-02-01.
    return any(r["status"] != "completed" and r["display_title"] in titles
               for r in api(f"repos/{repo}/{WORKFLOW}/runs?per_page=100")["workflow_runs"])  # Newest first, several days.


def reconcile(repo, issue, now, allowed, api, write_json):
    """No run at work and 30 minutes since the last planner activity → resume or retry. Overlap is safe:
    the planner's per-issue concurrency queues runs and its dedupe refuses a second plan."""
    if corrected(repo, issue, api, write_json):
        return
    if not eligible(issue, allowed):
        return
    number = issue["number"]
    if working(repo, number, api):  # Before the comments: a run that ends in between has its plan among them.
        return
    comments = api(f"repos/{repo}/issues/{number}/comments?per_page=100", paginate=True)
    plans = [c for c in comments if bot(c) and "Factory plan (v1)" in c["body"]]
    if len(plans) > 1:
        raise ValueError("ambiguous plan")
    activity = [issue["created_at"], *(c["created_at"] for c in plans + retries(comments, issue))]
    if now - max(datetime.fromisoformat(stamp.replace("Z", "+00:00")) for stamp in activity) < WAIT:
        return
    if plans:
        return resume(repo, issue, comments, plans[0], write_json)
    # The picked design isn't merged yet: its task still blocks the idea. No other open blocker holds a plan (owner 2026-12-28).
    if any(b["state"] == "open" and "factory:design" in {label["name"] for label in b["labels"]}
           for b in api(f"repos/{repo}/issues/{number}/dependencies/blocked_by?per_page=100", paginate=True)):
        return
    retry(repo, issue, comments, "missing_plan", write_json)
