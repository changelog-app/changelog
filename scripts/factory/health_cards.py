"""One note per incident. Owner 2026-12-22 (no #79 hub): an owner card (privacy revert) mentions the owner on the item
it concerns; factory health (four-hour stall, failed autonomy gate, Agent QA redesign) is one #147 line without a
mention, for the coordinator."""

from datetime import timedelta

from .owner_identity import owner_login
from .watchdog import BOT_ID, api, write_json

STALL = timedelta(hours=4)
STATUS = 147


def card(repo, key, headline, tried, details=(), on=None):
    """One note per incident key: an owner card on item `on` (a privacy revert PR is halted on purpose), else one #147
    line unless #147 is halted."""
    root = f"repos/{repo}/issues"
    target = on or STATUS
    if not on and any(label["name"] == "factory:halt" for label in api(f"{root}/{target}")["labels"]):
        return False
    marker = f"<!-- factory-health:v1:{key} -->"
    source = f"https://api.github.com/{root}/{target}"
    comments = api(f"{root}/{target}/comments?per_page=100", paginate=True)
    if any(c["user"]["id"] == BOT_ID and c["issue_url"] == source and c["body"].endswith("\n\n" + marker)
           for c in comments):
        return False
    if on:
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
