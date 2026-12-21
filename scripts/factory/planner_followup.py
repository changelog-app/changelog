#!/usr/bin/env python3
"""Verify a published planner comment before any assignment; spend the shared retry budget on failure."""

import json
import os
import re
import sys

from scripts.factory.planner import (
    ACTION_BOT_ID, InvalidPlan, PlanReason, admitted_issue, check_plan, form_requires_decision, parse_comment,
    repository, retry_actor, retry_context, revision, verify_comment,
)
from scripts.factory.planner_recovery import retry
from scripts.factory.watchdog import api, run, write_json


def published_plan(comment, issue_number):
    verify_comment(comment, issue_number)
    return parse_comment(comment.get("body"))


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
    return api(f"repos/{repository()}/issues/{issue_number}")


def verify_revision(issue, expected):
    if issue.get("state") != "open" or "pull_request" in issue or revision(issue) != expected:
        raise InvalidPlan(PlanReason.ISSUE_CHANGED)


def check_retry():
    """Admit a controller dispatch only for the same allowlisted issue revision."""
    issue_number = int(os.environ["ISSUE_NUMBER"])
    inputs, actor = retry_input(event_payload(), issue_number)
    issue = live_issue(issue_number)
    author = (issue.get("user") or {}).get("login")
    if actor != author and actor == retry_actor(author):
        actor = author  # Owner named only for gh-aw's role gate; admit on the author's own verification.
    allowed = json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"])
    if (issue_number <= 0 or not isinstance(allowed, list)
            or not admitted_issue(actor, issue, frozenset(allowed),
                                  lambda run: api(f"repos/{repository()}/actions/runs/{int(run)}"))):
        raise ValueError("Invalid retry admission.")
    verify_revision(issue, (inputs["title_hash"], inputs["input_hash"]))
    output(reason="" if inputs["reason"] == "missing_plan" else PlanReason(inputs["reason"]).value)


def main():
    issue_number = int(os.environ["ISSUE_NUMBER"])
    comment_id = os.environ["COMMENT_ID"]
    if issue_number <= 0 or (comment_id and not re.fullmatch(r"[1-9][0-9]*", comment_id)):
        raise ValueError("Invalid issue or comment.")
    event = event_payload()
    if os.environ["GITHUB_EVENT_NAME"] == "workflow_dispatch":
        inputs, _ = retry_input(event, issue_number)
        expected = inputs["title_hash"], inputs["input_hash"]
    else:
        expected = revision(event["issue"])
    comment_path = f"repos/{repository()}/issues/comments/{comment_id}" if comment_id else None
    if comment_path:
        comment = api(comment_path)
        verify_comment(comment, issue_number)
    try:
        issue = live_issue(issue_number)
        verify_revision(issue, expected)
        sensitive = form_requires_decision(issue["body"])
        if not comment_path:
            raise InvalidPlan(PlanReason.BAD_COMMENT)
        plan = parse_comment(comment.get("body"))
        check_plan(plan, sensitive)
    except InvalidPlan as error:
        record_failure(error.reason)
        if comment_path:
            # Delete only the unchanged Actions comment returned by this run's safe output.
            verify_comment(api(comment_path), issue_number)
            run("api", "--method", "DELETE", comment_path)
        if error.reason not in (PlanReason.ISSUE_CHANGED, PlanReason.BAD_FORM) and os.environ["GITHUB_RUN_ATTEMPT"] == "1":
            comments = api(f"repos/{repository()}/issues/{issue_number}/comments?per_page=100", paginate=True)
            retry(repository(), issue, comments, error.reason.value, write_json)
        return 1
    critic = "ok" if critic_ran(comment["body"]) else "skipped"
    if plan.needs_design and DESIGN_APPROVED not in {label["name"] for label in issue.get("labels", [])}:
        # No input marker, no plan:posted: the route publishes nothing and the planner runs again after the design.
        defer_to_design(comment_path, issue_number, plan)
        output(decision_needed="false", critic=critic)
        return 0
    output(decision_needed=str(plan.decision_needed).lower(), title_hash=expected[0], input_hash=expected[1],
           critic=critic)
    return 0


DESIGN_APPROVED = "design:approved"
DESIGN_FIRST = "<!-- factory-design-first:v1 -->"


def defer_to_design(comment_path, issue_number, plan):
    """Owner 2026-12-21 (ADR 0020): a UI change no merged design covers gets designer rounds first. The plan comment
    loses its marker so planning can run again once the design merges; `design:needed` starts the designer."""
    verify_comment(api(comment_path), issue_number)
    notes = " ".join(plan.design.split())
    write_json(comment_path, "PATCH", {"body": (
        "Design first. This idea changes what people see, and no merged design covers it yet. The designer will post "
        "rounds here; planning starts after the design merges.\n\n"
        f"Planner's design notes: {notes}\n\n{DESIGN_FIRST}")})
    write_json(f"repos/{repository()}/issues/{issue_number}/labels", "POST", {"labels": ["design:needed"]})


def critic_ran(body):
    """Fail open: a missing or unavailable plan-critic line only flags the issue."""
    lines = re.findall(r"(?m)^Critic \(plan-critic\): (.+)$", body)
    return len(lines) == 1 and lines[0].strip() != "unavailable"


def record_failure(reason: PlanReason):
    message = f"Planner verification failed: {reason.value}"
    print(message, file=sys.stderr)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
        summary.write(f"{message}\n")


def cli():
    try:
        if sys.argv[1:] == ["--check-retry"]:
            check_retry()
            return 0
        return main()
    except InvalidPlan as error:
        record_failure(error.reason)
    except (KeyError, OSError, TypeError, ValueError, RuntimeError):
        record_failure(PlanReason.VERIFICATION_ERROR)
    return 1


if __name__ == "__main__":
    sys.exit(cli())
