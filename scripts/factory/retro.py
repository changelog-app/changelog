"""Stall notes and one weekly digest on the bot log. Fixed phrases only: no titles or comment text.

Owner 2026-12-22: #147 Factory status retired (he didn't use it). A stall note goes on the stalled item; the digest
goes to the #84 bot log for the coordinator; the one owner action it carried (token renewal) is its own ask."""

from datetime import date, datetime, timedelta, timezone
import json
import os
import re
import sys
import traceback
from urllib.parse import urlencode

from . import guardrail_report, health_cards

from .assignment import BUILDER_RUNS, ahead, ideas
from .owner_identity import author
from .watchdog import BOT_ID, LOG, GitHubOperationError, api, timestamp, write_json


HOLDS = {"factory:halt", "factory:privacy", "factory:parked", "factory:blocked", "blocked", "factory:rejected",
         "factory:plan-failed", "needs:decision", "factory:major-pending", "factory:stalled"}
RULESET = "Main's required checks differ from ci-core and ci-ios. Review the ruleset."
UNREADABLE = "Could not read main's required checks."
# Renewal ask (owner class: credentials). Opened this many days before the recorded expiry.
RENEW = timedelta(days=14)


def issue(repo, number):
    """Bot log or digest target, or ValueError. Returns None when halted. The bot log is closed on purpose."""
    item = api(f"repos/{repo}/issues/{number}")
    if item["number"] != number or "pull_request" in item or item["state"] != "open" and number != LOG:
        raise ValueError("Invalid report issue")
    return None if any(label["name"] == "factory:halt" for label in item["labels"]) else item


COPILOT = 198982749
CLOSES = re.compile(r"(?im)\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)\s+(?:[\w.-]+/[\w.-]+)?#([1-9]\d*)\b")


def ruleset(repo):
    try:
        rules = api(f"repos/{repo}/rules/branches/main")
        contexts = {c["context"] for rule in rules if rule["type"] == "required_status_checks"
                    for c in rule["parameters"]["required_status_checks"]}
    except (OSError, RuntimeError, TypeError, ValueError, KeyError):
        return UNREADABLE
    return None if contexts == {"ci-core", "ci-ios"} else RULESET


def report(repo, now):
    expiry_ask(repo, now)  # First: a failure below must not hold back the token ask (2026-12-24: 8 h of failed runs).
    allowed = json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"])
    if not isinstance(allowed, list) or not allowed or not all(isinstance(s, str) and s for s in allowed):
        raise ValueError("Invalid author configuration")
    candidates, worked, queued, seats = [], set(), set(), 0
    for pull, path in ((False, "issues?state=open"), (True, "pulls?state=open&base=main")):
        for item in api(f"repos/{repo}/{path}&per_page=100", paginate=True):
            if not pull and "pull_request" in item or pull and (item["head"]["repo"] or {}).get("full_name") != repo:
                continue
            stamp = item["updated_at"]
            datetime.strptime(stamp, "%Y-%m-%dT%H:%M:%SZ")
            holds = {label["name"] for label in item["labels"]} & HOLDS
            managed = (author(item) if pull else item["user"])["login"] in allowed or item["user"]["id"] in {198982749, 49699333}
            # Design rounds wait on the owner between rounds; the round post on the idea is their signal (ADR 0020).
            design = any(l["name"] == "factory:design" for l in item["labels"])
            if managed and not holds and not design and (pull or item["assignees"] or any(l["name"] == "plan:posted" for l in item["labels"])):
                candidates.append((timestamp(stamp), item["number"], "pull request" if pull else "issue"))
            if not pull:
                if any(a["id"] == COPILOT for a in item["assignees"]):
                    seats += 1
                elif not item["assignees"]:
                    queued.add(item["number"])
            if pull:
                worked.update(int(n) for n in CLOSES.findall(item.get("body") or ""))
    # An idea with an open PR is measured by the PR's activity, not the issue's (#233 card, PR #252 busy to 20:41Z). Nor is one a
    # Mac builds, or that waits for its Mac: nothing moves the issue meanwhile.
    worked |= ideas(ahead(api(f"repos/{repo}/{BUILDER_RUNS}")["workflow_runs"]))
    candidates = [c for c in candidates if c[2] != "issue" or c[1] not in worked]
    # A planned idea waiting for a seat is queued, not stalled (#261, #264): skip it while the cap is full.
    # Assignment moves updated_at, so an assigned idea is measured from assignment.
    # A merge frees a seat and the next wake assigns: a queued idea stalls only once a seat has been free that long
    # (#282 carded 13:47Z, a minute after #343 merged, assigned 13:51Z; same race for #283, #284, #359).
    released = max((timestamp(p["closed_at"]) for p in api(
        f"repos/{repo}/pulls?state=closed&base=main&sort=updated&direction=desc&per_page=30")
        if p.get("closed_at") and (p["user"]["id"] == COPILOT or p["head"]["ref"].startswith("copilot/"))),
        default=None)
    if seats >= int(os.environ.get("ASSIGN_LIMIT") or 3) or released and now - released < health_cards.STALL:
        candidates = [c for c in candidates if c[2] != "issue" or c[1] not in queued]
    health_cards.publish(repo, candidates, now)
    target = os.environ.get("FACTORY_CONTROLS_ISSUE") or str(LOG)
    if not re.fullmatch(r"[1-9][0-9]{0,14}", target):
        raise ValueError("Invalid controls issue")
    digest(repo, int(target), now)


def expiry_ask(repo, now):
    """One owner ask per recorded expiry date, RENEW before it: renew the assignment token. Owner-only (a secret)."""
    expiry = date.fromisoformat(os.environ["ASSIGNMENT_EXPIRY"])
    if expiry - now.date() > RENEW:
        return
    marker = f"<!-- factory-token-expiry:v1:{expiry} -->"
    if any(i["user"]["id"] == BOT_ID and (i.get("body") or "").endswith(marker) for i in api(
            f"repos/{repo}/issues?state=all&creator=github-actions%5Bbot%5D&sort=created&direction=desc&per_page=100")):
        return
    write_json(f"repos/{repo}/issues", "POST", {
        "title": f"Renew the factory assignment token by {expiry}", "labels": ["needs:decision"],
        "body": (f"The token the factory uses to assign Copilot expires on {expiry}. Copilot "
                 "assignment stops after that. Renew it, replace the secret in the `factory-assign` environment, set the "
                 "`FACTORY_ASSIGNMENT_TOKEN_EXPIRES_ON` variable to the new date, then close this issue.\n\n"
                 f"{marker}")})


def digest(repo, number, now):
    """Last completed ISO week: stopped PRs, merged guardrail changes, token reminder. Posted once."""
    day = now.replace(hour=0, minute=0, second=0, microsecond=0)
    end = day - timedelta(days=day.weekday())
    start = end - timedelta(days=7)
    marker = "<!-- factory-digest:v1 " + start.strftime("%G-W%V") + " -->"
    path = f"repos/{repo}/issues/{number}/comments"
    if issue(repo, number) is None or any(
            c["user"]["id"] == BOT_ID and c["issue_url"] == f"https://api.github.com/repos/{repo}/issues/{number}"
            and c["body"].startswith(marker + "\n") for c in api(path + "?per_page=100", paginate=True)):
        return
    def read(method, route):
        assert method == "GET"
        return api(f"repos/{repo}/{route}")
    expiry = date.fromisoformat(os.environ["ASSIGNMENT_EXPIRY"])
    query = urlencode({"since": start.isoformat(), "per_page": 100})
    stalled = guardrail_report.stalled_changes(repo, api(f"repos/{repo}/issues/comments?{query}", paginate=True), start, end)
    changes = guardrail_report.merged_changes(read, start, end)
    lines = [marker, f"Week of {start.date()}."] + [line for line in (ruleset(repo),) if line]
    if stalled:
        lines.append("Stopped after two red CI rounds: " + ", ".join(f"#{n}" for n in sorted(stalled)) + ".")
    if changes:
        lines.append("Merged guardrail changes:\n" + "\n".join(f"- #{n}: {category}" for n, category in changes))
    try:  # Owner 2026-12-22: shelved ideas are closed, not planned; a count, no ping.
        shelved = [i for i in api(f"repos/{repo}/issues?state=closed&labels=shelved&per_page=100", paginate=True)
                   if "pull_request" not in i]
        lines.append(f"Shelved ideas: {len(shelved)}. Reopening one revives it.")
    except (KeyError, ValueError, TypeError, RuntimeError, OSError):
        lines.append("Shelved count unavailable.")
    lines += ["Review agent docs and README status against merged work. Batch updates in one PR.",
              f"Recorded assignment token expiry: {expiry}; the renewal ask opens {RENEW.days} days before."]
    if issue(repo, number) is not None:
        write_json(path, "POST", {"body": "\n\n".join(lines)})


def failed(error):
    """Python's traceback without the message, which can quote a title or comment. GitHubOperationError texts are fixed."""
    reason = f": {error}" if isinstance(error, GitHubOperationError) else ""
    return "".join(["Traceback (most recent call last):\n", *traceback.format_tb(error.__traceback__),
                    f"{type(error).__name__}{reason}\nFactory report unavailable"])


if __name__ == "__main__":
    try:
        report(os.environ["GH_REPO"], datetime.now(timezone.utc))
    except Exception as error:
        sys.exit(failed(error))
