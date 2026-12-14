"""Notify Decisions once for the oldest eligible item with no update in four hours."""

from datetime import timedelta

from .decision_inbox import _verified_inbox
from .owner_identity import owner_login
from .watchdog import BOT_ID, api, write_json


def publish(repo, candidates, now):
    if not candidates:
        return
    stamp, n, kind = min(candidates)
    if now - stamp < timedelta(hours=4):
        return
    root = f"repos/{repo}/issues"
    inbox = _verified_inbox(api(f"{root}/79"))
    if any(label["name"] == "factory:halt" for label in inbox["labels"]):
        return
    since = stamp.strftime("%Y-%m-%dT%H:%M:%SZ")
    marker = f"<!-- factory-health:v1:stall:{n}:{since} -->"
    source = f"https://api.github.com/{root}/79"
    comments = api(f"{root}/79/comments?per_page=100", paginate=True)
    if any(c["user"]["id"] == BOT_ID and c["issue_url"] == source and c["body"].endswith("\n\n" + marker)
           for c in comments):
        return
    live = api(f"{root}/{n}")
    if live["state"] != "open" or live["updated_at"] != since or any(
        label["name"] in {"factory:halt", "factory:parked", "needs:decision", "factory:rejected",
                          "factory:blocked", "factory:major-pending", "blocked"} for label in live["labels"]
    ):
        return
    body = (f"@{owner_login()} No progress on #{n}.\n\nStalled since: {since}\n\n"
            f"Tried: Checked the open {kind}, labels and last update.\n\n{marker}")
    write_json(f"{root}/79/comments", "POST", {"body": body})
