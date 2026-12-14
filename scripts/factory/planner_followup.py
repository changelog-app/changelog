#!/usr/bin/env python3
"""Verify a published planner comment before any assignment."""

import json
import os
import re
import subprocess
import sys

from scripts.factory import canary
from scripts.factory.planner import (
    ACTION_BOT_ID, PLAN_FAILED_LABEL, PLAN_FAILED_MARKER, InvalidPlan, PlanReason, admitted,
    check_plan, form_requires_decision, parse_comment, repository, retry_context, revision, verify_comment,
)
from scripts.factory.planner_recovery import RECEIPT, eligible, history
from scripts.factory.owner_identity import owner_login


def decision_brief(plan, comment_id, *, mention=None):
    """Reconstruct a legacy source brief for read-only verification."""
    if not plan.decision_needed or type(comment_id) is not int or comment_id <= 0:
        raise InvalidPlan(PlanReason.BAD_DECISION)
    options = "\n".join(
        f"{emoji} {letter}. {text}"
        for emoji, letter, text in zip(
            ("🚀", "🎉", "❤️"), "ABC",
            (re.sub(r"^[ABC][.:)]\s+", "", option) for option in plan.options),
        )
    )
    return (
        f"{plan.question}\n\n{options}\n👎 Hold\n😕 Question\n\n"
        f"👍 Recommendation: {plan.recommendation} @{mention or owner_login()}\n\n"
        "React to answer. Comment if you need more.\n\n"
        f"<!-- factory-decision:v2:{comment_id} -->\n"
    )


def published_plan(comment, issue_number):
    verify_comment(comment, issue_number)
    return parse_comment(comment.get("body"))


def gh(*args, payload=None):
    return subprocess.run(
        ["gh", *args], input=json.dumps(payload) if payload is not None else None,
        check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    ).stdout


def output(**fields):
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as file:
        for key, value in fields.items():
            file.write(f"{key}={value}\n")


def event_payload():
    with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as event:
        return json.load(event)


def retry_input(event, issue_number):
    inputs = event["inputs"]
    context = json.loads(inputs["aw_context"])
    if (event["sender"]["id"] != ACTION_BOT_ID or inputs["issue_number"] != str(issue_number)
            or context != retry_context(issue_number, context["actor"])):
        raise ValueError("Invalid retry context.")
    return inputs, context["actor"]


def live_issue(issue_number):
    return json.loads(gh("api", f"repos/{repository()}/issues/{issue_number}"))


def verify_revision(issue, expected):
    if issue.get("state") != "open" or "pull_request" in issue or revision(issue) != expected:
        raise InvalidPlan(PlanReason.ISSUE_CHANGED)


def check_recovery(issue_number, inputs, actor, issue, *, preflight=False, routed=False):
    receipt_id = inputs["recovery_id"]
    allowed = json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"])
    if (not re.fullmatch(r"[1-9][0-9]*", receipt_id) or inputs["reason"] != "missing_plan"
            or not isinstance(allowed, list) or not eligible(issue, frozenset(allowed), routed=routed)
            or actor != issue["user"]["login"]):
        raise ValueError("Invalid planner recovery admission.")
    verify_revision(issue, (inputs["title_hash"], inputs["input_hash"]))
    receipt = json.loads(gh("api", f"repos/{repository()}/issues/comments/{receipt_id}"))
    verify_comment(receipt, issue_number)
    match = RECEIPT.fullmatch(receipt["body"])
    if (not match or match.groups()[1:] != revision(issue) or receipt["id"] != int(receipt_id)):
        raise ValueError("Invalid planner recovery reservation.")
    if preflight:
        pages = json.loads(gh("api", "--paginate", "--slurp",
                              f"repos/{repository()}/issues/{issue_number}/comments?per_page=100"))
        receipts = history([comment for page in pages for comment in page], issue_number)
        if not receipts or receipts[-1]["id"] != receipt["id"]:
            raise ValueError("Superseded planner recovery.")
    return match[1]


def check_publication(routed=False, *, cleanup=False):
    number = int(os.environ["ISSUE_NUMBER"])
    inputs, actor = retry_input(event_payload(), number)
    issue = live_issue(number)
    check_recovery(number, inputs, actor, issue, routed=routed)
    if not cleanup:
        comment_id = os.environ["COMMENT_ID"]
        if not re.fullmatch(r"[1-9][0-9]*", comment_id):
            raise InvalidPlan(PlanReason.UNVERIFIED_COMMENT)
        comment = json.loads(gh("api", f"repos/{repository()}/issues/comments/{comment_id}"))
        plan = published_plan(comment, number)
        check_plan(plan, form_requires_decision(issue["body"]))
        check_canary_plan(issue, plan, comment)


def check_canary_plan(issue, plan, comment):
    if canary.trusted_issue(repository(), issue) and not plan.decision_needed and not canary.exact_plan(repository(), issue, comment):
        raise InvalidPlan(PlanReason.CANARY_SCOPE)


def check_admission():
    number = int(os.environ["ISSUE_NUMBER"])
    issue = live_issue(number)
    if (canary.trusted_issue(repository(), issue) and
            not canary.creation_verified(repository(), issue, lambda p: json.loads(gh("api", p)))):
        raise ValueError("Unverified canary source")
    check_retry(issue)


def check_retry(issue=None):
    issue_number = int(os.environ["ISSUE_NUMBER"])
    inputs, actor = retry_input(event_payload(), issue_number)
    if issue is None:
        issue = live_issue(issue_number)
    allowed = json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"])
    if (issue_number <= 0 or not isinstance(allowed, list)
            or not (admitted(actor, issue["user"]["login"], frozenset(allowed))
                    or inputs.get("recovery_id") and actor == issue["user"]["login"]
                    and canary.trusted_issue(repository(), issue))):
        raise ValueError("Invalid retry admission.")
    verify_revision(issue, (inputs["title_hash"], inputs["input_hash"]))
    if inputs.get("recovery_id"):
        attempt = check_recovery(issue_number, inputs, actor, issue, preflight=True)
        reason = ""
        if canary.trusted_issue(repository(), issue):
            reason = canary.plan_prompt(issue) if attempt == "1" else (
                "The daily plan needs normal owner review. Set decision_needed true and ask whether to proceed.")
        output(reason=reason)
    else:
        output(reason=PlanReason(inputs["reason"]).value)


def recover(reason, issue_number, comment_path, event, expected):
    recovery = event.get("inputs", {}).get("recovery_id")
    # Delete only the unchanged Actions comment returned by this run's safe output.
    if comment_path:
        if recovery:
            check_publication(cleanup=True)
        verify_comment(json.loads(gh("api", comment_path)), issue_number)
        gh("api", "--method", "DELETE", comment_path)
    if recovery:
        return 1  # Watchdog owns the missing-plan budget and exhaustion report.
    if os.environ["GITHUB_EVENT_NAME"] == "workflow_dispatch":
        gh("issue", "comment", str(issue_number), "--repo", repository(),
           "--body", f"{PLAN_FAILED_MARKER}{reason.value} -->")
        gh("label", "create", PLAN_FAILED_LABEL, "--repo", repository(), "--color", "b60205", "--force")
        gh("issue", "edit", str(issue_number), "--repo", repository(), "--add-label", PLAN_FAILED_LABEL)
        return 1
    if reason in (PlanReason.ISSUE_CHANGED, PlanReason.BAD_FORM) or os.environ["GITHUB_RUN_ATTEMPT"] != "1":
        return 1
    gh("api", "--method", "POST", f"repos/{repository()}/actions/workflows/factory-planner.lock.yml/dispatches", "--input", "-",
       payload={"ref": "main", "inputs": {
           "issue_number": str(issue_number), "reason": reason.value,
           "title_hash": expected[0], "input_hash": expected[1],
           "aw_context": json.dumps(retry_context(issue_number, event["sender"]["login"])),
       }})
    return 0


def main():
    issue_number = int(os.environ["ISSUE_NUMBER"])
    comment_id = os.environ["COMMENT_ID"]
    if issue_number <= 0 or (comment_id and not re.fullmatch(r"[1-9][0-9]*", comment_id)):
        raise ValueError("Invalid issue or comment.")
    event = event_payload()
    if os.environ["GITHUB_EVENT_NAME"] == "workflow_dispatch":
        inputs, actor = retry_input(event, issue_number)
        expected = inputs["title_hash"], inputs["input_hash"]
        if inputs.get("recovery_id"):
            check_recovery(issue_number, inputs, actor, live_issue(issue_number))
    else:
        expected = revision(event["issue"])
    comment_path = f"repos/{repository()}/issues/comments/{comment_id}" if comment_id else None
    if comment_path:
        comment = json.loads(gh("api", comment_path))
        verify_comment(comment, issue_number)
    try:
        issue = live_issue(issue_number)
        verify_revision(issue, expected)
        sensitive = form_requires_decision(issue["body"])
        if not comment_path:
            raise InvalidPlan(PlanReason.BAD_COMMENT)
        plan = parse_comment(comment.get("body"))
        check_plan(plan, sensitive)
        check_canary_plan(issue, plan, comment)
    except InvalidPlan as error:
        record_failure(error.reason)
        return recover(error.reason, issue_number, comment_path, event, expected)
    output(decision_needed=str(plan.decision_needed).lower(), title_hash=expected[0], input_hash=expected[1])
    return 0


def record_failure(reason: PlanReason):
    message = f"Planner verification failed: {reason.value}"
    print(message, file=sys.stderr)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
        summary.write(f"{message}\n")


def cli():
    try:
        if sys.argv[1:] == ["--check-admission"]:
            check_admission()
            return 0
        if sys.argv[1:] == ["--check-retry"]:
            check_retry()
            return 0
        if sys.argv[1:] in (["--check-publication"], ["--check-publication", "--decision-queued"]):
            check_publication("--decision-queued" in sys.argv)
            return 0
        return main()
    except InvalidPlan as error:
        record_failure(error.reason)
    except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError):
        record_failure(PlanReason.VERIFICATION_ERROR)
    return 1


if __name__ == "__main__":
    sys.exit(cli())
