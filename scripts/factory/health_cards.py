"""One note per incident. Owner 2026-12-18: only owner-class cards (privacy revert, Agent QA redesign: design is an
owner class, ADR 0014/0018) ping the owner on #79; factory health (four-hour stall, failed autonomy gate) is one
#147 line without a mention, for the coordinator."""

from datetime import timedelta

from .owner_identity import owner_login
from .watchdog import BOT_ID, api, write_json

STALL = timedelta(hours=4)
INBOX, STATUS = 79, 147


def card(repo, key, headline, tried, details=(), owner=False):
    """One note per incident key unless the inbox is halted: an owner card on #79, else one #147 line."""
    root = f"repos/{repo}/issues"
    inbox = api(f"{root}/{INBOX}")
    if any(label["name"] == "factory:halt" for label in inbox["labels"]):
        return False
    target = INBOX if owner else STATUS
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
        stall(repo, n, kind, since, live)
        return


def stall(repo, n, kind, since, live):
    if live["state"] != "open" or live["updated_at"] != since or any(
        label["name"] in {"factory:halt", "factory:parked", "needs:decision", "factory:rejected",
                          "factory:blocked", "factory:major-pending", "blocked", "factory:stalled"}
        for label in live["labels"]
    ):
        return
    card(repo, f"stall:{n}:{since}", f"No progress on #{n}.", f"Checked the open {kind}, labels and last update.",
         [f"Stalled since: {since}"])
