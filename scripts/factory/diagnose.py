"""Diagnose before stall (coordinator decision 2026-12-16, measured: about 8 hand nudges on 12-15).

At a PR's second red CI round, `stop` dispatches factory-diagnose once. Its read-only agent posts
`Factory diagnosis (v1) <head>`: root cause plus concrete fix, or what evidence it lacked. Repair links it in one owner
`@copilot` round. A failed diagnosis or none within WAIT is asked again, and a different failing test after a fix gets its
own, MAX per PR in all; then, or when the same failure is back, the PR stalls.
"""

from datetime import datetime, timedelta, timezone
import json
import os
import re
import secrets
import sys

from .owner_identity import owner_login
from .review import bot, diff_sections, file_list, pull
from .watchdog import BOT_ID, GitHubOperationError, api, newest, read, run, timestamp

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
ERROR = re.compile(r"error|fail|assert|exceeded|cannot find|undefined|violation", re.I)
# Lines that name the failure. #409 run 50329175926: compile lines (`-warnings-as-errors`, `ErrorReporting.swift`)
# filled LOG_CAP before `TodayLayoutEvidence.swift:187: error:`; four diagnoses in a row answered `unknown`.
# #602 run 51221720242: CoreUI's `fromBundle:error:]` selector lines counted as decisive and passing tests named
# `failed…` filled the cap; the Swift Testing `✘ Test … recorded an issue` line never reached the agent (`unknown`).
DECISIVE = re.compile(rf"(?<![\w:])error:|Test Case .* failed|✘ Test .* recorded an issue|\*\* .*FAILED \*\*"
                      rf"|^(?:FAIL|ERROR):|Traceback|{TIMEOUT}", re.I)
QUIET = re.compile(r"[✔◇] |Test Case '.*' (?:passed|started)")
STAMP = re.compile(r"^\d{4}-\d\d-\d\dT[\d:.]+Z ")
ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
PATH = re.compile(r"(?<![\w/.-])((?:App|Packages|Shared|Widgets|Controls|AppTests|QuickLogUITests|ControlIntentTests"
                  r"|QATour|scripts|tests|docs)/[\w+./-]+\.(?:swift|py|rb|sh|yml|json|md))")
WORKSPACE = re.compile(r"/(?:Users|home)/runner/work/[^/\s]+/[^/\s]+/")
# #296: a 300-char line cap cut the decisive `strip holds FFF8EC×4579`; the agent answered `unknown`.
LOG_CAP, LINE_CAP, FILE_CAP, FILES = 16_000, 1_000, 40_000, 8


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


def excerpt(log):
    """Error lines with one line of context, timestamps and colour stripped, capped; decisive lines claim the cap
    first, output keeps log order."""
    lines = [ANSI.sub("", STAMP.sub("", line)).rstrip()[:LINE_CAP] for line in log.splitlines()]
    hits = [i for i, line in enumerate(lines)
            if ERROR.search(line) and not QUIET.search(line) and not line.lstrip().startswith(("+", "echo ", "if ", "#"))]
    keep, seen, size, cut = set(), set(), 0, False
    for tier in ([i for i in hits if DECISIVE.search(lines[i].lstrip())], hits):
        for i in tier:
            for j in range(max(i - 1, 0), min(i + 2, len(lines))):
                if not lines[j] or lines[j] in seen:
                    continue
                if size + len(lines[j]) + 1 > LOG_CAP:
                    cut = True
                    continue
                seen.add(lines[j])
                keep.add(j)
                size += len(lines[j]) + 1
    return "\n".join(lines[j] for j in sorted(keep)) + ("\n[log excerpt truncated]" if cut else "")


def evidence_paths(evidence, changed):
    """Files the failure names first (runner workspace prefix stripped), then project.yml, then changed Swift.
    #313: the failing test, named only by its absolute path, sat behind project.yml, repeated script mentions
    from the whole log and changed files; it never reached the prompt and the agent answered `unknown`."""
    named = PATH.findall(WORKSPACE.sub("", evidence))
    return list(dict.fromkeys([*named, "project.yml", *(f for f in changed if f.endswith(".swift"))]))


def contents(repo, head, paths):
    """Files the evidence names, at the PR head, within FILE_CAP; an oversized file is skipped, not a stop."""
    blocks, total = [], 0
    for path in paths[:FILES]:
        try:
            text = read("-H", "Accept: application/vnd.github.raw", f"repos/{repo}/contents/{path}?ref={head}")
        except (GitHubOperationError, OSError):  # A deleted or binary path just stays out of the prompt.
            continue
        block = f"--- {path} (numbered)\n" + "\n".join(f"{i}: {line}" for i, line in enumerate(text.splitlines(), 1))
        if total + len(block) > FILE_CAP:
            continue
        blocks.append(block)
        total += len(block)
    return "\n\n".join(blocks) or "none"


def collect():
    repo, n, head = os.environ["GITHUB_REPOSITORY"], int(os.environ["PR_NUMBER"]), os.environ["HEAD_SHA"]
    if n <= 0 or not SHA.fullmatch(head):
        raise ValueError("Invalid diagnosis input")
    pr = pull(repo, n, head)
    failed = failures(repo, head)
    if not failed:
        raise ValueError("No failed required check on the bound head")
    evidence = []
    for r, notes in failed:
        log = read("--allow-escape-sequences", f"repos/{repo}/actions/jobs/{r['id']}/logs")
        lines = [f"- {n.get('path')}:{n.get('start_line')}: {' '.join(str(n.get('message') or '').split())[:LINE_CAP]}"
                 for n in notes[:20]]
        evidence.append(f"Job {r['name']}: {r['conclusion']}\nAnnotations:\n" + ("\n".join(lines) or "none")
                        + f"\nLog excerpt:\n{excerpt(log)}")
    files = api(f"repos/{repo}/pulls/{n}/files?per_page=100", paginate=True)
    named = evidence_paths("\n\n".join(evidence), [f["filename"] for f in files])
    diffs, unreviewed = diff_sections(files)
    text = (f"Head SHA: {head}\n\nPull request: {pr['title'][:200]}\n\n" + "\n\n".join(evidence)
            + f"\n\nRepository files at the head:\n\n{contents(repo, head, named)}"
            + f"\n\nChanged files ({len(files)}):\n{file_list(files, unreviewed)}\n\nPull request diff:")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
        for key, value in (("context", text), ("diff_1", diffs[0]), ("diff_2", diffs[1])):
            fence = "EOF_" + secrets.token_hex(16)
            out.write(f"{key}<<{fence}\n{value}\n{fence}\n")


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
