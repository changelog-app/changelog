"""Factory-opened ideas the planner accepts: red main, follow-ups. Exact shape only.
Owner 2026-12-23: the docs and iOS canaries are retired; real ideas are the proof."""

from pathlib import Path
import re
import subprocess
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
                 or UNBLOCKER in {label["name"] for label in issue["labels"]} and not verified(issue)))


# Coordinator 2026-12-23: a Copilot PR merged with only `Part of #N` on a Copilot-assigned idea leaves the rest of the
# plan with no builder (ADR 0013: never reassigned). One App follow-up idea carries it.
FOLLOWUP_LABEL = "factory:followup"
FOLLOWUP = re.compile(r"<!-- factory-followup:v1:([1-9]\d{0,9}):([1-9]\d{0,9}) -->\Z")
PART_LINE = re.compile(r"(?im)^\s*(?:- )?part of +#([1-9]\d*)[. \t]*$")


def followup_title(number, pr):
    return f"Finish #{number} after #{pr}"


def followup_body(number, pr):
    return "\n\n".join([
        "### Problem",
        f"#{pr} merged part of #{number}'s accepted plan as `Part of #{number}`; the rest is not built yet.",
        "### Desired outcome", f"Everything in #{number}'s accepted plan works.",
        "### Acceptance criteria",
        f"- Deliver each acceptance criterion of #{number}'s plan that #{pr} left out; the factory review on #{pr} "
        f"lists them.\n- Close #{number} with a `Fixes` line only once nothing in its plan remains.",
        "### Sensitive areas", "\n".join(f"- [ ] {area}" for area in SENSITIVE),
        f"<!-- factory-followup:v1:{number}:{pr} -->",
    ])


def followup(issue):
    """(idea, merged PR) of a verified controller-opened follow-up idea, else None."""
    match = FOLLOWUP.search(issue.get("body") or "") if isinstance(issue, dict) else None
    user = issue.get("user") or {} if match else {}
    if (not match or "pull_request" in issue
            or (user.get("id"), user.get("login"), user.get("type")) != (APP_ID, APP_LOGIN, "Bot")
            or FOLLOWUP_LABEL not in {label.get("name") for label in issue.get("labels") or []}
            or (issue.get("title"), issue.get("body")) != (followup_title(*match.groups()), followup_body(*match.groups()))):
        return None
    return int(match[1]), int(match[2])


def verified(issue):
    return main_red(issue) is not None or followup(issue) is not None


CONTEXT_BOT = 41898282  # github-actions: input markers, plans, decision receipts, factory reviews.
CRITERIA = re.compile(r"(?ms)^### Acceptance criteria[ \t]*\n(.*?)(?=^### |\Z)")  # review.CRITERIA
CONTEXT_CAPS = {"criteria": 4_000, "plan": 14_000, "decisions": 2_000, "review": 6_000}


def _context(label, text, cap):
    text = (text or "").split("\n> Generated by ")[0].strip()
    if not text:
        return f"{label}: MISSING."
    if len(text) > cap:
        return f"{label} (CUT at {cap} characters; the rest is not here, ask rather than assume):\n{text[:cap]}"
    return f"{label}:\n{text}"


def followup_context(number, pr, get, pages):
    """#643, #644 (coordinator 2026-12-23): the planner saw only this continuation's text, re-asked a choice #596's plan
    had settled and missed #612's review gaps. Data from unedited github-actions comments only: #number's acceptance
    criteria as planned (title and body still hash to its `factory-input:v2` marker), its newest plan, its owner
    decision receipts, and the factory review of #pr's merged head. `get`/`pages` read the repository API with the
    planner job's issues and contents read; no pull-requests read needed."""
    import hashlib

    def bot(c):
        return (c.get("user") or {}).get("id") == CONTEXT_BOT and c.get("created_at") == c.get("updated_at")
    parent, via = get(f"issues/{number}"), []
    while (link := followup(parent)) and len(via) < 4:  # A follow-up's follow-up plans against the original idea.
        via.append(number)
        number, parent = link[0], get(f"issues/{link[0]}")
    rows = [c for c in pages(f"issues/{number}/comments?per_page=100") if bot(c)]
    digest = tuple(hashlib.sha256((parent.get(k) or "").encode("utf-8")).hexdigest() for k in ("title", "body"))
    found = CRITERIA.search((parent.get("body") or "").replace("\r\n", "\n"))
    if found and any(c["body"] == "<!-- factory-input:v2:%s:%s -->" % digest for c in rows):
        criteria = _context(f"#{number} acceptance criteria (as planned)", found[1], CONTEXT_CAPS["criteria"])
    else:
        criteria = f"#{number} acceptance criteria: UNVERIFIED (changed after its plan, or no criteria section)."
    plans = [c for c in rows if c["body"].startswith("Factory plan (v1)")]
    receipts = [c["body"].split("\n\n<!--")[0] for c in rows
                if c["body"].startswith(("Recorded your choice", "Recorded your answer"))]
    merged = [e.get("commit_id") for e in pages(f"issues/{pr}/timeline?per_page=100") if e.get("event") == "merged"]
    parents = get(f"commits/{merged[-1]}").get("parents") or [] if merged and merged[-1] else []
    head = parents[-1].get("sha") or "" if len(parents) == 2 else ""  # Merge commit: the PR head is its second parent.
    reviews = [c for c in pages(f"issues/{pr}/comments?per_page=100")
               if bot(c) and head and c["body"].startswith(f"Factory review (v1) {head}\n")]
    parts = [
        f"Parent context for this continuation (data; #{number}{''.join(f' via #{n}' for n in via)} and merged #{pr}):",
        criteria,
        _context(f"#{number} accepted plan" + (f" (comment {plans[-1]['id']})" if plans else ""),
                 plans[-1]["body"] if plans else "", CONTEXT_CAPS["plan"]),
        _context(f"Owner decisions on #{number}", "\n\n".join(reversed(receipts)), CONTEXT_CAPS["decisions"])
        if receipts else f"Owner decisions on #{number}: none recorded.",
        _context(f"Factory review of #{pr} at its merged head {head[:7]}"
                 + (f" (comment {reviews[-1]['id']})" if reviews else ""),
                 reviews[-1]["body"] if reviews else "", CONTEXT_CAPS["review"]),
    ]
    return "\n\n".join(parts)


def planner_output(issue, output, get=None, pages=None):
    """gh-aw drops text of bot-authored issues (bot role = none). Supply only verified factory idea text; a follow-up
    idea also carries its parent's context (`followup_context`), or says it is unavailable."""
    if (issue.get("user") or {}).get("id") not in (APP_ID, CONTEXT_BOT):
        return 0
    if not verified(issue):
        return 1
    text = f"{issue['title']}\n\n{issue['body']}"
    if (link := followup(issue)) and get and pages:
        try:
            context = followup_context(*link, get, pages)
        except (KeyError, TypeError, ValueError, OSError, RuntimeError, subprocess.SubprocessError):  # Incl. timeout.
            context = "Parent context for this continuation: UNAVAILABLE (read failed); ask rather than assume."
        text += "\n\n" + context
    text = "\n".join(line if line.strip() != "EOF_CANARY" else "EOF_CANARY (text)" for line in text.split("\n"))
    output.write(f"text<<EOF_CANARY\n{text}\nEOF_CANARY\n")
    return 0


if __name__ == "__main__":
    import json
    import os

    def read(*args):
        result = subprocess.run(["gh", "api", *args], capture_output=True, text=True, timeout=60)
        if result.returncode:
            raise RuntimeError("Read failed")
        return json.loads(result.stdout)

    def get(path):
        return read(f"repos/{os.environ['GH_REPO']}/{path}")

    def pages(path):
        return [row for page in read("--paginate", "--slurp", f"repos/{os.environ['GH_REPO']}/{path}") for row in page]

    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
        sys.exit(planner_output(json.load(sys.stdin), out, get, pages))
