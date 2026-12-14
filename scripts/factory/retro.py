"""Publish rolling status and the last completed ISO week's digest. No work dispatch."""

from datetime import date, datetime, timedelta, timezone
import json
import os
import re
import sys
from urllib.parse import urlencode

from . import factory_status as status, guardrail_report, health_cards, status_signals
from .owner_identity import is_owner
from .watchdog import BOT_ID, api, run, timestamp, write_json


def controls(repo, number):
    issue = api(f"repos/{repo}/issues/{number}")
    if issue["number"] != number or "pull_request" in issue or issue["state"] != "open":
        raise ValueError("Invalid controls issue")
    return not any(label["name"] == "factory:halt" for label in issue["labels"])


def live_status(repo):
    owner, name = repo.split("/")
    query = (f"query($o:String!,$r:String!){{repository(owner:$o,name:$r){{"
             f"issue(number: 147) {{ state body {status.PROVENANCE} }}}}}}")
    response = json.loads(run("api", "graphql", "-f", "query=" + query, "-f", "o=" + owner, "-f", "r=" + name))
    if response.get("errors"):
        raise ValueError("Incomplete GraphQL response")
    item = response["data"]["repository"]["issue"]
    if not (status.trusted_source(item) and item["state"] == "OPEN" and item["body"].startswith(status.MARKER + "\n")):
        raise ValueError("Unverified status issue")
    return item["body"]


def digest(repo, number, now, read, *, dry_run=False):
    day = now.replace(hour=0, minute=0, second=0, microsecond=0)
    end = day - timedelta(days=day.weekday())
    start = end - timedelta(days=7)
    marker = "<!-- factory-digest:v1 " + start.strftime("%G-W%V") + " -->"
    path = f"repos/{repo}/issues/{number}/comments"
    def published():
        return any(c["user"]["id"] == BOT_ID and c["issue_url"] == f"https://api.github.com/repos/{repo}/issues/{number}"
                   and c["body"].startswith(marker + "\n") for c in api(path + "?per_page=100", paginate=True))
    if not controls(repo, number) or published():
        return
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
    if not dry_run and controls(repo, number) and not published():
        write_json(path, "POST", {"body": "\n\n".join(lines)})


def report(repo, now, *, dry_run=False):
    original = live_status(repo)
    if not controls(repo, 147):
        return
    def read(method, path):
        assert method == "GET"
        return api(f"repos/{repo}/{path}")
    target = os.environ.get("FACTORY_CONTROLS_ISSUE") or "147"
    if not re.fullmatch(r"[1-9][0-9]{0,14}", target):
        raise ValueError("Invalid controls issue")
    allowed = json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"])
    if not isinstance(allowed, list) or not allowed or not all(isinstance(s, str) and s for s in allowed):
        raise ValueError("Invalid author configuration")
    reasons = set(os.environ.get("ADMISSION_REASONS", "").split())
    rows, candidates = [], []
    for pull, path in ((False, "issues?state=open"), (True, "pulls?state=open&base=main")):
        for item in api(f"repos/{repo}/{path}&per_page=100", paginate=True):
            if (not pull and ("pull_request" in item or item["number"] == 147) or
                    pull and (item["head"]["repo"] or {}).get("full_name") != repo):
                continue
            row = status.row(item, pull, reasons, os.environ.get("ADMISSION_RESULT") == "success")
            n, kind, _, state, stamp = row
            if pull:
                repairs = set()
                for c in api(f"repos/{repo}/issues/{n}/comments?per_page=100", paginate=True):
                    if c["issue_url"] != f"https://api.github.com/repos/{repo}/issues/{n}" or c["updated_at"] != c["created_at"]:
                        continue
                    match = guardrail_report.stalled_notice(c["body"])
                    if match and c["user"]["id"] == BOT_ID and match[1] == str(n) and state.startswith("Needs decision"):
                        state += "; " + status.STOPPED
                    marker = re.search(r"\n\n<!-- factory-watchdog:nudge:v1:([a-f0-9]{40}) -->\Z", c["body"])
                    if marker and is_owner(c["user"]):
                        repairs.add(marker[1])
                if len(repairs) >= 2:
                    state += "; " + status.EXHAUSTED
            rows.append((*row[:3], state, stamp))
            managed = item["user"]["login"] in allowed or item["user"]["id"] in {198982749, 49699333}
            if managed and state.split("; ")[0] in {"Planned", "Assigned", "In review", "Draft", "Merge requested"}:
                candidates.append((timestamp(stamp), n, "pull request" if pull else "issue"))
    day = now.replace(hour=0, minute=0, second=0, microsecond=0)
    through = (day - timedelta(days=1)).date()
    try:
        previous = status.parse(original, repo)
    except ValueError:
        previous = {}
    changes = (previous["changes"] if previous.get("through") == str(through)
               else guardrail_report.merged_changes(read, day - timedelta(days=7), day))
    try:
        setup = status_signals.setup(read("GET", "rules/branches/main"))
    except (OSError, RuntimeError, TypeError, ValueError, KeyError):
        setup = status_signals.UNKNOWN
    body = status.render(repo, rows, setup, changes, through)
    if not dry_run:
        if not controls(repo, 147) or live_status(repo) != original:
            return
        if body != original:
            write_json(f"repos/{repo}/issues/147", "PATCH", {"body": body})
        health_cards.publish(repo, candidates, now)
    digest(repo, int(target), now, read, dry_run=dry_run)


if __name__ == "__main__":
    if sys.argv[1:] not in ([], ["--dry-run"]):
        sys.exit("Unknown option")
    try:
        report(os.environ["GH_REPO"], datetime.now(timezone.utc), dry_run=bool(sys.argv[1:]))
    except Exception:
        sys.exit("Factory report unavailable")
