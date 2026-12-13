"""Publish factory health incidents to the verified Decisions inbox."""

import os
import sys

from .decision_inbox import _verified_inbox
from .owner_identity import owner_login
from .tick import API, iso, number, parse_time
from .watchdog import BOT_ID


PROBES = {
    "owner-pat": ("Owner PAT", "Checked the expiry header and assignment access."),
    "factory-app": ("Factory App", "Requested a factory writer token."),
    "checks-app": ("Checks App", "Requested a checks token."),
    "copilot-token": ("Copilot token", "Requested the model list without running inference."),
    "gh-aw-credits": ("Planner credit guardrail", "Checked recent planner admission results."),
}
STATUS = {
    "expiring": "expires within 14 days",
    "failed": "check failed",
    "blocked": "credit limit reached",
    "unknown": "could not verify",
}


def comments(api, marker):
    _verified_inbox(api.call("issues/79"))
    return [c for c in api.pages("issues/79/comments") if c["user"]["id"] == BOT_ID
            and (c["body"] or "").endswith("\n\n" + marker)]


def card(item, since, tried, marker):
    return f"@{owner_login()} {item}\n\nStalled since: {since}\n\nTried: {tried}\n\n{marker}"


def publish_stall(api, n, stamp, tried):
    since = iso(stamp)
    marker = f"<!-- factory-health:v1:stall:{number(n)}:{since} -->"
    if not comments(api, marker):
        body = card(f"No progress on #{n}.", since, tried, marker)
        api.call("issues/79/comments", "POST", {"body": body})


def publish_probe(api, name, status):
    title, tried = PROBES[name]
    if status != "healthy" and status not in STATUS:
        raise ValueError("invalid probe status")
    marker = f"<!-- factory-health:v1:probe:{name} -->"
    active = comments(api, marker)
    if len(active) > 1:
        raise ValueError("ambiguous probe incident")
    if active:
        c = active[0]
        path = f"issues/comments/{number(c['id'])}"
        # Preserve the first observation across daily samples and status changes.
        since = iso(parse_time(c["body"].split("\n\nStalled since: ", 1)[1].split("\n", 1)[0]))
        if status == "healthy":
            # Retire the marker on this card; the next failure starts a new incident.
            body = f"{title} recovered: {iso(api.now)}\n\nStalled since: {since}\n\nTried: {tried}"
        else:
            body = card(f"{title}: {STATUS[status]}.", since, tried, marker)
        if body != c["body"]:
            api.call(path, "PATCH", {"body": body})
    elif status != "healthy":
        body = card(f"{title}: {STATUS[status]}.", iso(api.now), tried, marker)
        api.call("issues/79/comments", "POST", {"body": body})


if __name__ == "__main__":
    if len(sys.argv) != 4 or sys.argv[1] != "probe" or os.environ.get("GITHUB_REF") != "refs/heads/main":
        sys.exit("Expected a main-branch probe result.")
    publish_probe(API(os.environ["GITHUB_REPOSITORY"]), *sys.argv[2:])
