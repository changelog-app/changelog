"""Publish the stall alert to the verified Decisions inbox."""

from .decision_inbox import _verified_inbox
from .owner_identity import owner_login
from .tick import iso, number
from .watchdog import BOT_ID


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
