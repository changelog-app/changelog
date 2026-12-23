"""One note per incident. Owner 2026-12-22 (no #79 hub, #147 retired): an owner card (privacy revert) mentions the
owner on the item it concerns; a four-hour stall is a note on the stalled item, no mention; other factory health
(failed autonomy gate) is one line on the #84 bot log."""

from datetime import timedelta

from .owner_identity import owner_login
from .watchdog import BOT_ID, LOG, api, timestamp, write_json

STALL = timedelta(hours=4)
# Our own stall note moves the item's updated_at a moment after it is written.
QUIET = timedelta(minutes=1)


def card(repo, key, headline, tried, details=(), on=None, owner=False):
    """One note per incident key on item `on` (else the bot log). `owner` mentions the owner and posts even on a
    halted item (a privacy revert PR is halted on purpose); otherwise a halted target gets nothing."""
    root = f"repos/{repo}/issues"
    target = on or LOG
    if not owner and any(label["name"] == "factory:halt" for label in api(f"{root}/{target}")["labels"]):
        return False
    marker = f"<!-- factory-health:v1:{key} -->"
    source = f"https://api.github.com/{root}/{target}"
    comments = api(f"{root}/{target}/comments?per_page=100", paginate=True)
    if any(c["user"]["id"] == BOT_ID and c["issue_url"] == source and c["body"].endswith("\n\n" + marker)
           for c in comments):
        return False
    if owner:
        body = "\n\n".join([f"@{owner_login()} {headline}", *details, f"Tried: {tried}", marker])
    else:
        body = " ".join([headline, *details, f"Tried: {tried}"]).replace("\n", " ") + "\n\n" + marker
    write_json(f"{root}/{target}/comments", "POST", {"body": body})
    return True


def publish(repo, candidates, now):
    for stamp, n, kind in sorted(candidates):
        if now - stamp < STALL:
            return
        since = stamp.strftime("%Y-%m-%dT%H:%M:%SZ")
        live = api(f"repos/{repo}/issues/{n}")
        # Waiting on an open native blocked_by is planned, not a stall (#234). Check the next oldest.
        if (live.get("issue_dependencies_summary") or {}).get("blocked_by"):
            continue
        if stall(repo, n, kind, since, live, stamp) != "noted":
            return


def stall(repo, n, kind, since, live, stamp):
    """The note goes on the item and moves its updated_at: while that note is the last activity, it is "noted" (one
    note until something moves; the next oldest item gets its turn)."""
    if live["state"] != "open" or live["updated_at"] != since or any(
        label["name"] in {"factory:halt", "factory:parked", "needs:decision", "factory:rejected",
                          "factory:blocked", "factory:major-pending", "blocked", "factory:stalled"}
        for label in live["labels"]
    ):
        return None
    mark = f"<!-- factory-health:v1:stall:{n}:"
    if any(c["user"]["id"] == BOT_ID and mark in c["body"] and stamp - timestamp(c["created_at"]) <= QUIET
           for c in api(f"repos/{repo}/issues/{n}/comments?per_page=100", paginate=True)):
        return "noted"
    card(repo, f"stall:{n}:{since}", f"No progress on this {kind}.", "Checked its labels and last update.",
         [f"Stalled since: {since}"], on=n)
    return None
