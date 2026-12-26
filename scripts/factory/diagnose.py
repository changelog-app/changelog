"""Diagnose before stall (coordinator decision 2026-12-16, measured: about 8 hand nudges on 12-15).

At a PR's second red CI round, `stop` dispatches factory-diagnose once. Its read-only agent posts
`Factory diagnosis (v1) <head>`: root cause plus concrete fix, or what evidence it lacked. Repair links it in one owner
`@copilot` round. A failed diagnosis or none within WAIT is asked again, and a different failing test after a fix gets its
own, MAX per PR in all; then, or when the same failure is back, the PR stalls.
"""

from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import re
import sys

from .owner_identity import owner_login
from .review import bot, outputs, pull
from .watchdog import BOT_ID, api, newest, read, run, timestamp

WORKFLOW = "actions/workflows/factory-diagnose.lock.yml"
WAIT = timedelta(minutes=30)
REQUEST = "<!-- factory-diagnose-requested:v1:{} -->"
REQUESTED = re.compile(r"<!-- factory-diagnose-requested:v1:([a-f0-9]{40}) -->")
FAILED = re.compile(r"<!-- factory-diagnose-failed:v1:[a-f0-9]{40} -->\Z")
SHA = re.compile(r"[a-f0-9]{40}")
MAX, LISTED, STOPPED_AT = 3, "Tests failed: ", re.compile(r"Fast fail: (?!ci-ios-)(\S+) failed")
RESTART = "<!-- factory-full-list:v1:{} -->"
RESTARTED = re.compile(r"<!-- factory-full-list:v1:([a-f0-9]{40}) -->\Z")
CI_APP, REQUIRED = 15368, ("ci-core", "ci-ios")
# The required ci-ios gate mirrors two macOS shards; failures and logs live in the shards (coordinator 2026-12-16).
# #598: a real optional ci-ios-timer red is a red round (guardrail_report), so its second round is diagnosed too.
FAILING = ("ci-core", "ci-ios-test", "ci-ios-screens", "ci-ios-timer")
TIMEOUT = "has exceeded the maximum execution time"
ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
TREES = {"ci-ios-test": "ci-ios-failure", "ci-ios-screens": "ci-ios-screens-failure"}


def asks(comments):
    return [i for i, c in enumerate(comments) if bot(c) and REQUESTED.fullmatch(c["body"])]


def updating(comments, head, now=None):
    """Restarted on this head within the hour: its branch update is due. After that (GitHub refuses an up-to-date branch)
    the PR goes on with the list it has (review of #712)."""
    left, at, _ = since_restart(comments)
    return left == head and (now or datetime.now(timezone.utc)) - timestamp(at) < timedelta(hours=1)


def since_restart(comments):
    """(head, time, comments after it) of the PR's restart with a full failure list, else (None, "", all). Red rounds,
    diagnoses and repair requests count from there: before it, fast fail showed one failure per round (#679)."""
    for i in range(len(comments) - 1, -1, -1):
        if (left := RESTARTED.search(comments[i]["body"] or "")) and bot(comments[i]):
            return left[1], comments[i]["created_at"], comments[i + 1:]
    return None, "", comments


def failed_tests(notes):
    """Names in a shard's failure annotations (scripts/xcfail.py): its full list, the titles of its assertions and the test
    fast fail stopped at. Swift Testing names carry no `test` prefix."""
    names = set()
    for n in notes:
        message = str(n.get("message") or "")
        if message.startswith(LISTED):
            names.update(name for name in message.removeprefix(LISTED).rstrip(".").split(", ") if name)
        elif n.get("title"):
            names.add(n["title"])
        elif at := STOPPED_AT.match(message):
            names.add(at[1])
    return names


def cut(repo, head):
    """Fast fail stopped a shard on `head`, so its other failures are unknown."""
    return any("Fast fail: " in str(n.get("message") or "") for _, notes in failures(repo, head) for n in notes)


def requested(comments):
    """(head, time) of the newest diagnosis request on this PR, else None."""
    if not (made := asks(comments)):
        return None
    c = comments[made[-1]]
    return REQUESTED.fullmatch(c["body"])[1], timestamp(c["created_at"])


def again(comments, repo, head):
    """Ask for one more diagnosis, up to MAX. After a failed one (coordinator 2026-12-24): all five failures of 12-22 to
    12-25 were good answers in a rejected format and stalled #585, #631, #679 and #684 for hours. After a fix that worked,
    when a test it was about passes on the new head, whatever else is red (#679: `testSettingsLight`, then
    `testPracticeLight`)."""
    phase = state(comments)
    if len(asks(comments)) >= MAX or phase in ("none", "pending"):
        return False
    if phase == "failed":
        return True
    if requested(comments)[0] == head:
        return False
    def red(sha):
        return {test for _, notes in failures(repo, sha) for test in failed_tests(notes)}
    # Every version compared must name its failed tests: without a name, the same failure would look like a new one.
    now, before = red(head), [red(REQUESTED.fullmatch(comments[i]["body"])[1]) for i in asks(comments)]
    return bool(now) and all(tests - now for tests in before)


def diagnosis(comments, head):
    """URL of the verified-format bot diagnosis for `head`, else None."""
    for c in comments:
        if bot(c) and c["body"].startswith(f"Factory diagnosis (v1) {head}\n") and valid(c["body"], head):
            return c["html_url"]
    return None


def state(comments, now=None):
    """none | pending | ready | failed. Pending past WAIT without a verdict counts as failed."""
    ask = requested(comments)
    if not ask:
        return "none"
    if any(bot(c) and FAILED.search(c["body"]) for c in comments[asks(comments)[-1]:]):
        return "failed"
    if diagnosis(comments, ask[0]):
        return "ready"
    return "failed" if (now or datetime.now(timezone.utc)) - ask[1] >= WAIT else "pending"


def request(repo, n, head, write):
    """Marker first: a lost dispatch still starts the WAIT clock."""
    write("POST", f"issues/{n}/comments", {"body": REQUEST.format(head)})
    write("POST", f"{WORKFLOW}/dispatches", {"ref": "main", "inputs": {
        "pr_number": str(n), "head_sha": head, "aw_context": json.dumps({
            "item_type": "pull_request", "event_type": "pull_request", "item_number": str(n), "repo": repo,
            "actor": owner_login(), "trigger_label": "factory-diagnose"})}})


def head_runs(repo, head):
    return newest(r for page in json.loads(read("--paginate", "--slurp", f"repos/{repo}/commits/{head}/check-runs?filter=latest&per_page=100"))
                  for r in page["check_runs"])


def green(repo, head, since=""):
    """Required CI runs on `head` all passed (ci-ios may skip: factory-only paths). With `since` (a hold's label
    time), one of them also finished after it: the head went green after the hold, not before."""
    runs = [r for r in head_runs(repo, head) if r["app"]["id"] == CI_APP and r["name"] in REQUIRED]
    return {r["name"] for r in runs} == set(REQUIRED) and all(
        r["status"] == "completed" and (r["conclusion"] == "success" or r["name"] == "ci-ios" and r["conclusion"] == "skipped")
        for r in runs) and (not since or max(r.get("completed_at") or "" for r in runs) >= since)


def failures(repo, head):
    """Failed required check runs on `head`: failure, or cancelled by its timeout."""
    runs = [r for r in head_runs(repo, head) if r["app"]["id"] == CI_APP and r["name"] in FAILING and r["status"] == "completed"]
    out = []
    for r in sorted(runs, key=lambda r: r["name"]):
        notes = [n for n in api(f"repos/{repo}/check-runs/{r['id']}/annotations?per_page=50")
                 if n.get("annotation_level") == "failure"]
        if r["conclusion"] in {"failure", "timed_out"} or r["conclusion"] == "cancelled" and any(
                TIMEOUT in str(n.get("message") or "") for n in notes):
            out.append((r, notes))
    return out


def collect():
    """The failure as files for the read-only agent; the workflow puts the PR head's files beside them. Packed into the prompt
    under caps, the decisive line or file went missing (#296, #313, #409, #602, #679)."""
    repo, n, head = os.environ["GITHUB_REPOSITORY"], int(os.environ["PR_NUMBER"]), os.environ["HEAD_SHA"]
    if n <= 0 or not SHA.fullmatch(head):
        raise ValueError("Invalid diagnosis input")
    pr = pull(repo, n, head)
    failed = failures(repo, head)
    if not failed:
        raise ValueError("No failed required check on the bound head")
    out, summary = Path("evidence"), [f"Head SHA: {head}", f"Pull request: {pr['title'][:200]}"]
    out.mkdir(exist_ok=True)
    for r, notes in failed:
        log = read("--allow-escape-sequences", f"repos/{repo}/actions/jobs/{r['id']}/logs")
        (out / f"{r['name']}.log").write_text(ANSI.sub("", log), encoding="utf-8")
        summary.append("\n".join([f"Job {r['name']}: {r['conclusion']}", *(
            f"- {x.get('path')}:{x.get('start_line')}: {' '.join(str(x.get('message') or '').split())}" for x in notes)]))
        if r["name"] in TREES:  # A build failure has none.
            run("run", "download", r["details_url"].split("/runs/")[1].split("/")[0], "--repo", repo, "--name", TREES[r["name"]],
                "--dir", str(out / f"{r['name']}-ui"), allowed=(0, 1))
    (out / "pr.diff").write_text("".join(
        f"diff --git a/{f.get('previous_filename') or f['filename']} b/{f['filename']} [{f['status']}]\n{f.get('patch') or 'no patch'}\n"
        for f in api(f"repos/{repo}/pulls/{n}/files?per_page=100", paginate=True)), encoding="utf-8")
    outputs(context="\n\n".join(summary)[:60_000])  # Fits an environment variable; the logs have every line.


def valid(body, head):
    """Header, then Root cause, Fix and Check, each with text; `@` only in code. Any label ending and any Markdown inside:
    #684's exact fix sat in a code block, #427's in sub-bullets and #631's under `Fix (all in ...):`, all deleted. `unknown`
    under Fix is an answer too: it names the evidence this agent lacks, and Copilot has the code and the failure artifact
    (#679)."""
    sections = re.fullmatch(rf"Factory diagnosis \(v1\) {head}\n+[*# ]*Root cause\b(.+?)\n[*# ]*Fix\b(.+?)\n[*# ]*Check\b(.+?)"
                            r"(?:\n> Generated by \[.*)?", body, re.S)
    return bool(sections) and all(text.strip(" :*#\n") for text in sections.groups()) and "@" not in re.sub(
        r"```.*?```|`[^`\n]*`", "", "\n".join(sections.groups()), flags=re.S)


def give_up(repo, n, head, why):
    run("api", "--method", "POST", f"repos/{repo}/issues/{n}/comments", "--input", "-", input_data=json.dumps({
        "body": f"Factory diagnosis gave no usable fix ({why}).\n\n"
                f"<!-- factory-diagnose-failed:v1:{head} -->"}))
    print(f"Diagnosis: {why}.", file=sys.stderr)
    return 1


def verify():
    repo, n, head = os.environ["GITHUB_REPOSITORY"], int(os.environ["PR_NUMBER"]), os.environ["HEAD_SHA"]
    comment_id = os.environ.get("COMMENT_ID", "")
    if not SHA.fullmatch(head) or n <= 0:
        raise ValueError("Invalid diagnosis input")
    if not re.fullmatch(r"[1-9]\d*", comment_id):
        return give_up(repo, n, head, "no comment")
    path = f"repos/{repo}/issues/comments/{comment_id}"
    comment = api(path)
    if (comment.get("user") or {}).get("id") != BOT_ID or comment.get("issue_url") != f"https://api.github.com/repos/{repo}/issues/{n}":
        raise ValueError("Unverified diagnosis comment")
    if valid(comment["body"], head):
        return 0
    run("api", "--method", "DELETE", path)
    return give_up(repo, n, head, "malformed, deleted")


if __name__ == "__main__":
    command = sys.argv[1:]
    if command == ["collect"]:
        collect()
    elif command == ["verify"]:
        sys.exit(verify())
    else:
        sys.exit("usage: diagnose collect|verify")
