"""Deduplicate factory health alerts in the verified Decisions inbox."""

from datetime import timedelta

from .decision_inbox import _verified_inbox
from .owner_identity import owner_login
from .watchdog import BOT_ID, api, write_json


def destination(repo, marker):
    root = f"repos/{repo}/issues/79"
    inbox = _verified_inbox(api(root))
    if any(label["name"] == "factory:halt" for label in inbox["labels"]):
        return
    if any(c["user"]["id"] == BOT_ID and c["issue_url"] == f"https://api.github.com/{root}"
           and c["body"].endswith("\n\n" + marker) for c in api(root + "/comments?per_page=100", paginate=True)):
        return
    return root + "/comments"


def autonomy_failure(repo, last_pass):
    marker = f"<!-- factory-health:v1:autonomy:{last_pass} -->"
    if path := destination(repo, marker):
        post = f"The autonomy gate failed. See #84 for the latest canary, recovery time and intervention count.\n\n{marker}"
        write_json(path, "POST", {"body": post})


def publish(repo, candidates, now):
    if not candidates:
        return
    stamp, n, kind = min(candidates)
    if now - stamp < timedelta(hours=4):
        return
    root = f"repos/{repo}/issues"
    since = stamp.strftime("%Y-%m-%dT%H:%M:%SZ")
    marker = f"<!-- factory-health:v1:stall:{n}:{since} -->"
    path = destination(repo, marker)
    if not path:
        return
    live = api(f"{root}/{n}")
    if live["state"] != "open" or live["updated_at"] != since or any(
        label["name"] in {"factory:halt", "factory:parked", "needs:decision", "factory:rejected",
                          "factory:blocked", "factory:major-pending", "blocked"} for label in live["labels"]
    ):
        return
    body = (f"@{owner_login()} No progress on #{n}.\n\nStalled since: {since}\n\n"
            f"Tried: Checked the open {kind}, labels and last update.\n\n{marker}")
    write_json(path, "POST", {"body": body})
