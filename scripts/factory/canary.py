"""Factory-opened ideas the planner accepts: red main. Exact shape only.
Owner 2026-12-23: the docs and iOS canaries are retired; real ideas are the proof."""

from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))  # `python3 -I` leaves the checkout off sys.path.
from scripts.factory.owner_identity import APP_ID  # noqa: E402

APP_LOGIN = "changelog-factory[bot]"
SENSITIVE = ("Data or privacy", "Money or billing", "Authentication or authorization")
# Owner test-time plan A (coordinator 2026-12-19): a red `main` CI run opens one top-priority fix idea.
# `build`: the nightly Swift CodeQL build on the Xcode 26.6 pin (coordinator 2026-12-21: red 2 nights unseen).
UNBLOCKER, CODEQL = "factory:unblocker", "build"
JOBS = ("ci-core", "ci-ios-test", "ci-ios-screens", CODEQL, "testflight")
RED = re.compile(r"<!-- factory-main-red:v1:([a-f0-9]{40}):([1-9]\d{0,15}):([a-z-]+(?:,[a-z-]+)*):([a-f0-9]{40}|none) -->\Z")


def red_title(sha, jobs=()):
    if list(jobs) == [CODEQL]:
        return f"Fix red CodeQL build (Xcode 26.6) at {sha[:7]}"
    return f"Fix red main CI at {sha[:7]}"


def red_body(sha, run, jobs, since=None):
    """Owner 2026-12-20: name the commits since the last run where these jobs passed."""
    span = f"Commits since the last green run: `{since}...{sha}`." if since else "No green run in the last 20."
    codeql = (f"\n\n`{CODEQL}` is the nightly Swift CodeQL build (CodeQL build, Xcode 26.6 pin in `ci.yml`): fix "
              "Xcode 26.6 compatibility only. Keep the app's behavior, the pin and the CodeQL steps."
              if CODEQL in jobs else "")
    if "testflight" in jobs:  # Owner 2026-12-26: merge groups build nothing, so two PRs meet here first.
        codeql += ("\n\n`testflight` archives the newest tested commit on `main`, named in its log. It didn't build, though "
                   "every pull request built alone: look for two merged changes that don't fit together.")
    return "\n\n".join([
        "### Problem",
        f"`main` CI at `{sha}` failed {', '.join(f'`{job}`' for job in jobs)} in CI run {run}. {span}{codeql}",
        "### Desired outcome", "`main` CI passes again.",
        "### Acceptance criteria",
        f"- Fix the cause of the failures in CI run {run}; never skip, disable or loosen a test.\n"
        "- A flaky test becomes deterministic.",
        "### Sensitive areas", "\n".join(f"- [ ] {area}" for area in SENSITIVE),
        f"<!-- factory-main-red:v1:{sha}:{run}:{','.join(jobs)}:{since or 'none'} -->",
    ])


def main_red(issue):
    """(sha, run) of a verified controller-opened red-main fix idea, else None."""
    match = RED.search(issue.get("body") or "") if isinstance(issue, dict) else None
    user = issue.get("user") or {} if match else {}
    jobs = match[3].split(",") if match else []
    if (not match or "pull_request" in issue or jobs != sorted(set(jobs) & set(JOBS))
            or (user.get("id"), user.get("login"), user.get("type")) != (APP_ID, APP_LOGIN, "Bot")
            or UNBLOCKER not in {label.get("name") for label in issue.get("labels") or []}
            or (issue.get("title"), issue.get("body")) != (
                red_title(match[1], jobs), red_body(match[1], match[2], jobs, None if match[4] == "none" else match[4]))):
        return None
    return match[1], int(match[2])


def red_idea(issue):
    """The App filed this for a red `main`, whatever was edited since. The Mac builder's or nobody's, never Copilot's (ADR 0026);
    `assignment.failing` decides if a Mac may start."""
    return ("pull_request" not in issue and (issue.get("user") or {}).get("id") == APP_ID
            and ("<!-- factory-main-red:" in (issue.get("body") or "")
                 or UNBLOCKER in {label["name"] for label in issue["labels"]}))


CONTEXT_BOT = 41898282  # github-actions


def planner_output(issue, output):
    """gh-aw drops text of bot-authored issues (bot role = none). Supply only a verified red-main idea's."""
    if (issue.get("user") or {}).get("id") not in (APP_ID, CONTEXT_BOT):
        return 0
    if not main_red(issue):
        return 1
    text = "\n".join(line if line.strip() != "EOF_CANARY" else "EOF_CANARY (text)" for line in f"{issue['title']}\n\n{issue['body']}".split("\n"))
    output.write(f"text<<EOF_CANARY\n{text}\nEOF_CANARY\n")
    return 0


if __name__ == "__main__":
    import json
    import os

    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
        sys.exit(planner_output(json.load(sys.stdin), out))
