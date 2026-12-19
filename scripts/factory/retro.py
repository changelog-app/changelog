"""#147 lists exceptions and in-flight counts; one weekly digest. Fixed phrases only: no titles or comment text."""

from datetime import date, datetime, timedelta, timezone
import json
import os
import re
import sys
from urllib.parse import urlencode

from . import guardrail_report, health_cards
from .watchdog import BOT_ID, api, timestamp, write_json


STATUS = 147
MARKER = "<!-- factory-status:v1 -->"
HOLDS = (("factory:halt", "Halted"), ("factory:privacy", "Privacy check failed"), ("factory:parked", "Parked"),
         ("factory:blocked", "Blocked"), ("blocked", "Blocked"), ("factory:rejected", "Rejected"),
         ("factory:plan-failed", "Planning failed"), ("needs:decision", "Needs decision"),
         ("factory:major-pending", "Major update pending"), ("factory:stalled", "Stopped after two red CI rounds"))
RULESET = "Main's required checks differ from ci-core and ci-ios. Review the ruleset."
UNREADABLE = "Could not read main's required checks."
ADMISSION = "Admission did not finish on the latest controller run, so CI results are missing below."


def issue(repo, number):
    """Open, bot-owned issue, or ValueError. Returns None when halted."""
    item = api(f"repos/{repo}/issues/{number}")
    if item["number"] != number or "pull_request" in item or item["state"] != "open":
        raise ValueError("Invalid report issue")
    return None if any(label["name"] == "factory:halt" for label in item["labels"]) else item


COPILOT = 198982749
CLOSES = re.compile(r"(?im)\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)\s+(?:[\w.-]+/[\w.-]+)?#([1-9]\d*)\b")


def notes(item, pull, reasons):
    n = item["number"]
    if type(n) is not int or n < 1:
        raise ValueError("Invalid number")
    labels = {label["name"] for label in item["labels"]}
    found = list(dict.fromkeys(text for label, text in HOLDS if label in labels))
    if "factory:critic-skipped" in labels:
        found.append("Critic skipped (review failed open)")
    if "factory:critic-partial" in labels:
        found.append("Critic review partial (diff too large)")
    if pull:
        head, base = item["head"]["sha"], item["base"]["sha"]
        if not all(re.fullmatch(r"[a-f0-9]{40}", sha) for sha in (head, base)):
            raise ValueError("Invalid revision")
        for code, text in ((f"{n}:checks_failed:{head}:{base}", "Required CI failed"),
                           (f"{n}:queue_failed:{head}", "Merge-group checks failed on this head"),
                           (f"{n}:queue_starved:{head}", "Merge group never got a runner; re-queue waits 30 min"),
                           (f"{n}:queue_timed_out:{head}", "Merge queue checks timed out twice on this head"),
                           (f"{n}:merge_error", "Cannot verify admission"),
                           (f"{n}:queue_unverified", "Removed from the merge queue; waiting for a new push")):
            if code in reasons:
                found.append(text)
    return found


def ruleset(repo):
    try:
        rules = api(f"repos/{repo}/rules/branches/main")
        contexts = {c["context"] for rule in rules if rule["type"] == "required_status_checks"
                    for c in rule["parameters"]["required_status_checks"]}
    except (OSError, RuntimeError, TypeError, ValueError, KeyError):
        return UNREADABLE
    return None if contexts == {"ci-core", "ci-ios"} else RULESET


def report(repo, now):
    status = issue(repo, STATUS)
    if status is None:
        return
    if status["user"]["id"] != BOT_ID or not (status["body"] or "").startswith(MARKER):
        raise ValueError("Unverified status issue")
    allowed = json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"])
    if not isinstance(allowed, list) or not allowed or not all(isinstance(s, str) and s for s in allowed):
        raise ValueError("Invalid author configuration")
    admission = os.environ.get("ADMISSION_RESULT")
    reasons = set(os.environ.get("ADMISSION_REASONS", "").split()) if admission == "success" else set()
    attention, flight, candidates, worked, queued, seats = [], {"Issue": 0, "PR": 0}, [], set(), set(), 0
    for pull, path in ((False, "issues?state=open"), (True, "pulls?state=open&base=main")):
        for item in api(f"repos/{repo}/{path}&per_page=100", paginate=True):
            if (not pull and ("pull_request" in item or item["number"] == STATUS) or
                    pull and (item["head"]["repo"] or {}).get("full_name") != repo):
                continue
            kind, stamp, found = "PR" if pull else "Issue", item["updated_at"], notes(item, pull, reasons)
            datetime.strptime(stamp, "%Y-%m-%dT%H:%M:%SZ")
            if found:
                attention.append((kind != "Issue", item["number"], f"- {kind} #{item['number']}: {'; '.join(found)} (since {stamp})"))
            else:
                flight[kind] += 1
            holds = {label["name"] for label in item["labels"]} & {label for label, _ in HOLDS}
            managed = item["user"]["login"] in allowed or item["user"]["id"] in {198982749, 49699333}
            if managed and not holds and (pull or item["assignees"] or any(l["name"] == "plan:posted" for l in item["labels"])):
                candidates.append((timestamp(stamp), item["number"], "pull request" if pull else "issue"))
            if not pull:
                if any(a["id"] == COPILOT for a in item["assignees"]):
                    seats += 1
                elif not item["assignees"]:
                    queued.add(item["number"])
            if pull:
                worked.update(int(n) for n in CLOSES.findall(item.get("body") or ""))
    # An idea with an open PR is measured by the PR's activity, not the issue's (#233 card, PR #252 busy to 20:41Z).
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
    lines = [MARKER, ""]
    for line in (ruleset(repo), ADMISSION if admission == "failure" else None):
        if line:
            lines += [line, ""]
    lines += ["Needs attention:", *(row for *_, row in sorted(attention))] if attention else ["Nothing needs attention."]
    lines += ["", f"Moving normally: issues {flight['Issue']}, pull requests {flight['PR']}.", "",
              "Daily canary evidence and the weekly digest are posted as comments below."]
    body = "\n".join(lines)
    # Skipped admission leaves no CI evidence; keep the last full view instead of flapping.
    if admission in ("success", "failure") and body != status["body"]:
        live = issue(repo, STATUS)
        if live is None or live["body"] != status["body"]:
            return
        write_json(f"repos/{repo}/issues/{STATUS}", "PATCH", {"body": body})
    health_cards.publish(repo, candidates, now)
    target = os.environ.get("FACTORY_CONTROLS_ISSUE") or str(STATUS)
    if not re.fullmatch(r"[1-9][0-9]{0,14}", target):
        raise ValueError("Invalid controls issue")
    digest(repo, int(target), now)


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
    lines = [marker, f"Week of {start.date()}. Reply to pending decisions in #79."]
    if stalled:
        lines.append("Stopped after two red CI rounds: " + ", ".join(f"#{n}" for n in sorted(stalled)) + ".")
    if changes:
        lines.append("Merged guardrail changes:\n" + "\n".join(f"- #{n}: {category}" for n, category in changes))
    lines += ["Review agent docs and README status against merged work. Batch updates in one PR.",
              f"Recorded assignment token expiry: {expiry}. Renew privately and update the recorded date."]
    if issue(repo, number) is not None:
        write_json(path, "POST", {"body": "\n\n".join(lines)})


if __name__ == "__main__":
    try:
        report(os.environ["GH_REPO"], datetime.now(timezone.utc))
    except Exception:
        sys.exit("Factory report unavailable")
