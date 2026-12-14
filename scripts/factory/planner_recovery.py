"""Reserve missing-plan retries on the issue before dispatching the protected planner."""

from datetime import datetime, timedelta
import json
import re

from . import canary
from scripts.factory.planner import (
    ACTION_BOT_ID, PLAN_FAILED_MARKER, InvalidPlan, admitted, check_plan, form_requires_decision, repository,
    parse_comment, retry_context, revision, verify_comment,
)


WORKFLOW = "actions/workflows/factory-planner.lock.yml"
PREFIX = "<!-- factory-plan-retry:v1:"
RECEIPT = re.compile(re.escape(PREFIX) + r"([12]):([a-f0-9]{64}):([a-f0-9]{64}) -->")
WAIT = timedelta(minutes=30)
STOPS = {"factory:halt", "factory:parked", "factory:rejected", "factory:plan-failed", "factory:blocked",
         "blocked", "factory:major-pending", "decision:made", "needs:decision", "plan:posted"}


def eligible(issue, allowed, *, routed=False, inspecting=False):
    if "pull_request" in issue or issue["state"] != "open":
        return False
    if not isinstance(issue["labels"], list) or not isinstance(issue["assignees"], list):
        raise ValueError("incomplete planner issue state")
    labels = {label["name"] for label in issue["labels"]}
    if not all(isinstance(name, str) and name for name in labels):
        raise ValueError("invalid planner issue labels")
    stops = STOPS - ({"plan:posted"} if inspecting else set()) - ({"needs:decision"} if routed else set())
    if labels & stops or issue["assignees"]:
        return False
    actor = issue["user"]["login"]
    if not admitted(actor, actor, allowed) and not canary.trusted_issue(repository(), issue):
        return False
    if not isinstance(issue["title"], str) or not isinstance(issue["body"], (str, type(None))):
        raise ValueError("invalid planner issue revision")
    body = issue["body"] or ""
    if "<!-- factory-watchdog:report:v1 -->" in body or "<!-- factory-decisions-inbox:v1 -->" in body:
        return False
    try:
        form_requires_decision(body)
    except InvalidPlan:
        # Form hints identify malformed ideas for reporting only, never dispatch.
        return inspecting and (bool(labels & {"plan:posted", "factory:improve"}) or
                               len(set(re.findall(r"(?m)^### (Problem|Desired outcome|Acceptance criteria|Sensitive areas)\b", body))) >= 2)
    return True


def reservation(comment, number):
    verify_comment(comment, number)
    if type(comment["id"]) is not int or comment["id"] <= 0:
        raise ValueError("invalid planner retry reservation")
    # POST and paginated GET representations may differ (e.g. reactions).
    return {key: comment[key] for key in ("id", "created_at", "body")}


def history(comments, number):
    receipts = []
    for comment in comments:
        if comment["user"]["id"] != ACTION_BOT_ID:
            continue
        body = comment["body"]
        if any(marker in body for marker in ("Factory plan (v1)", PLAN_FAILED_MARKER, "<!-- factory-decision:v",
                                              "<!-- factory-inbox:v1:", "<!-- factory-input:v", "<!-- factory-grant:v")):
            return None
        if PREFIX not in body:
            continue
        match = RECEIPT.fullmatch(body)
        if not match or int(match[1]) != len(receipts) + 1:
            raise ValueError("ambiguous planner retry history")
        receipts.append(reservation(comment, number))
    return receipts


def manual(number):
    return {"fingerprint": "unverified", "text": f"- #{number}: planner evidence incomplete; repair needs manual verification."}


def verified_plan(issue, comments):
    bot = [comment for comment in comments if comment["user"]["id"] == ACTION_BOT_ID]
    plans = [comment for comment in bot if "Factory plan (v1)" in comment["body"]]
    inputs = [comment for comment in bot if "<!-- factory-input:v" in comment["body"]]
    if len(plans) != 1 or len(inputs) != 1:
        return False
    plan, receipt = plans[0], inputs[0]
    expected = "<!-- factory-input:v2:" + ":".join(revision(issue)) + " -->"
    try:
        verify_comment(plan, issue["number"])
        verify_comment(receipt, issue["number"])
        check_plan(parse_comment(plan["body"]), form_requires_decision(issue["body"]))
        return receipt["body"] == expected and receipt["id"] > plan["id"]
    except InvalidPlan:
        return False


def idle(repo, api):
    # Workflow runs do not reliably expose the triggering issue number. Treat any
    # active main planner run as a conflict, including runs queued for admission.
    for status in ("in_progress", "queued", "waiting", "pending", "requested"):
        page = api(f"repos/{repo}/{WORKFLOW}/runs?branch=main&status={status}&per_page=1")
        if type(page["total_count"]) is not int or page["total_count"] < 0:
            raise ValueError("invalid planner run inventory")
        if page["total_count"] or page["workflow_runs"] != []:
            return False
    return True


def reconcile(repo, issue, now, allowed, api, write_json, *, skipped=None):
    if repo != repository() or not eligible(issue, allowed, inspecting=True):
        return
    number = issue["number"]
    if type(number) is not int or number < 1:
        raise ValueError("invalid issue number")
    synthetic = canary.trusted_issue(repo, issue)
    if synthetic and not canary.creation_verified(repo, issue, api):
        return
    if not synthetic and now - datetime.fromisoformat(issue["created_at"]) < WAIT:
        return
    path = f"repos/{repo}/issues/{number}"
    def snapshot(*, inspecting=False):
        current = api(path)
        if (current["number"] != number or not eligible(current, allowed, inspecting=inspecting)
                or current["title"] != issue["title"] or current["body"] != issue["body"]
                or current["user"]["login"] != issue["user"]["login"]):
            return None
        return current, api(f"{path}/comments?per_page=100", paginate=True)

    def live():
        fresh = snapshot()
        return history(fresh[1], number) if fresh else None

    fresh = snapshot(inspecting=True)
    if not fresh:
        return
    current, comments = fresh
    try:
        form_requires_decision(current["body"])
    except InvalidPlan:
        return {"fingerprint": "bad_form", "text": f"- #{number}: planner form failed validation (`bad_form`); repair needs manual verification."}
    posted = any(label["name"] == "plan:posted" for label in current["labels"])
    try:
        receipts = history(comments, number)
    except ValueError:
        return manual(number)
    if skipped is not None and receipts is not None:
        skipped.retry_count(number, "planner", len(receipts))
    if posted or receipts is None:
        if not (posted and verified_plan(current, comments)) and idle(repo, api):
            return manual(number)
        return
    if receipts and now - datetime.fromisoformat(receipts[-1]["created_at"]) < WAIT:
        return
    if not idle(repo, api):
        return
    if len(receipts) == 2:
        if skipped is not None:
            skipped.reason(number, "planner_limit")
        return {"fingerprint": str(receipts[-1]["id"]), "text": f"- #{number}: two planner retries used; no verified plan."}

    if live() != receipts:
        return
    expected = revision(current)
    ordinal = len(receipts) + 1
    body = f"{PREFIX}{ordinal}:{expected[0]}:{expected[1]} -->"
    if skipped is not None:
        # A lost POST response may have spent the reservation.
        skipped.retries.pop((number, "planner"), None)
    reserved = reservation(json.loads(write_json(f"{path}/comments", "POST", {"body": body})), number)
    if reserved["body"] != body:
        raise ValueError("invalid planner retry reservation")
    if skipped is not None:
        skipped.retry_count(number, "planner", ordinal)
    # Unknown dispatch outcomes spend the reservation. Never resend it.
    if not idle(repo, api) or live() != [*receipts, reserved]:
        return
    write_json(f"repos/{repo}/{WORKFLOW}/dispatches", "POST", {"ref": "main", "inputs": {
        "issue_number": str(number), "reason": "missing_plan", "recovery_id": str(reserved["id"]),
        "title_hash": expected[0], "input_hash": expected[1],
        "aw_context": json.dumps(retry_context(number, issue["user"]["login"])),
    }})
