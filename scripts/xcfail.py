"""Test runs of the iOS shards: every failure named, and fast fail on a pull request's first red round.

xcfail.py TRIES CMD... runs an xcodebuild test command and streams its log. With fast fail (coordinator 2026-12-19) it
stops the run (SIGINT, so xcodebuild still writes the partial result bundle) when one test has failed TRIES times (its
retry included), or when the sibling iOS shard of this run already failed. Exit 1 then, with one annotation naming the
cause; else xcodebuild's exit code. FAST_FAIL=false (coordinator 2026-12-25: Copilot can't run the app, and #679 got one
failure per 2-3 h round) runs to the end and records every failed test in $FAILED_TESTS; only MAX_FAILED of them stop it,
say an app that crashes at launch. On `main` MAX_MAIN of them, or one after MAIN_LIMIT: old screen tests run only there (owner
2026-12-29), one repair gets all that fail, and the job's own time limit would leave no list. `xcfail.py report` prints the
shard's record once, over all its calls: every name in one annotation, then the first EVIDENCE_MAX with their assertion.
`xcfail.py first-round` prints which mode applies.
Each failing test also gets one annotation with its last assertion, file and line (coordinator 2026-12-23: the repair
note quotes annotations; Copilot cannot run iOS). A multi-line thrown error keeps its first line and the labels in its
element subtree; UI tests append the labels on screen (EvidenceTestCase).
ci-core's `swift test` and `python3 -m unittest` run through it for these annotations alone: TRIES no test ever reaches.
"""

import json
import os
import pathlib
import re
import signal
import subprocess
import sys
import threading
import time

STARTED = re.compile(r"Test Case '-\[([\w.]+) (\w+)\]' started")
FAILED = re.compile(r"Test Case '-\[([\w.]+) (\w+)\]' failed")
ENDED = re.compile(r"Test Case '-\[([\w.]+) (\w+)\]' (passed|failed|skipped)")
ISSUE = re.compile(r"^(\S+\.swift):(\d+): error: -\[([\w.]+) (\w+)\] : (.*)$")
# #602 run 51221720242: parameterized tests print `recorded an issue with 2 arguments … at F.swift:L:C: …`.
SWIFT_TESTING = re.compile(r"Test (\w+)\(.*?\) recorded an issue(?: with \d+ arguments? .*?)? at (\S+?\.swift):(\d+):\d+: (.*)$")
# `python3 -m unittest`'s summary: test, traceback, first line of the error. The last frame in tests/ is the assertion.
PYTHON = re.compile(r"(?m)^(?:FAIL|ERROR): \w+ \((?:[\w.]+\.)?(\w+\.\w+)\).*\n(?:.*\n)?-{70}\n((?:Traceback .*\n| .*\n|\n)*)(.*)")
FRAME = re.compile(r'(?m)^  File "(.*\btests/.*)", line (\d+)')
# A thrown error's message runs on (Attributes, Element subtree) until xcodebuild's next activity or test line.
NEXT = re.compile(r"^\s*(?:t = |Test Case '|Test Suite '|\*\* |\u200b?[\u2718\u2714\u25c7] )")
# #585 run 51212354979: `Could not place small` named no cause; the widget's own labels in the subtree did.
LABEL = re.compile(r"^\s*\u2192?(\w+), 0x[0-9a-f]+, .*?label: '(.*?)'(?:,|$)")
LINES_MAX, LABELS_MAX = 400, 20
MAX_FAILED, MESSAGE_MAX = 5, 900  # Most in one round before fast fail: 4.
MAX_MAIN, MAIN_LIMIT = 20, 95 * 60  # Seconds since the shard's first call. The build before it: up to 15 min. The job ends at 120.
EVIDENCE_MAX = 7  # GitHub keeps ten error annotations per step: these, the names, an early stop and the exit code.
SIBLING = {"test": "ci-ios-screens", "screens": "ci-ios-test"}
POLL, GRACE = 30, 120
FAILURE_ARTIFACTS = ("ci-ios-failure", "ci-ios-screens-failure")
DOUBT = (OSError, ValueError, KeyError, TypeError, AttributeError, subprocess.SubprocessError)


def api(path):
    out = subprocess.run(["gh", "api", path], capture_output=True, text=True, timeout=30)
    if out.returncode:
        raise ValueError("GitHub API error")
    return json.loads(out.stdout)


def first_round(env=os.environ):
    """A pull request whose earlier CI runs never failed in the iOS tests: such a run leaves a failure artifact (7 days).
    Run history 12-20 to 12-25: fast fail saves ~48 Mac-min per red round, more than the rounds it adds. Main and any
    doubt: False, every test runs."""
    branch, run, repo = env.get("GITHUB_HEAD_REF", ""), env.get("GITHUB_RUN_ID", ""), env.get("GITHUB_REPOSITORY", "")
    rerun = env.get("GITHUB_RUN_ATTEMPT", "1") != "1"  # Its first attempt may be the earlier red round.
    if env.get("GITHUB_EVENT_NAME") != "pull_request" or not branch or not re.fullmatch(r"[\w.-]+/[\w.-]+", repo):
        return False
    try:
        runs = [a.get("workflow_run") or {} for name in FAILURE_ARTIFACTS
                for a in api(f"repos/{repo}/actions/artifacts?name={name}&per_page=100")["artifacts"]]
        return not any(r.get("head_branch") == branch and (rerun or str(r.get("id")) != run) for r in runs)
    except DOUBT:
        return False


def sibling_failed(env=os.environ):
    """The other shard of this run attempt concluded `failure`. API doubt → keep testing."""
    other = SIBLING.get(env.get("SHARD", ""))
    run, repo, attempt = env.get("GITHUB_RUN_ID", ""), env.get("GITHUB_REPOSITORY", ""), env.get("GITHUB_RUN_ATTEMPT", "1")
    if not (other and run.isdigit() and attempt.isdigit() and re.fullmatch(r"[\w.-]+/[\w.-]+", repo)):
        return False
    try:
        jobs = api(f"repos/{repo}/actions/runs/{run}/attempts/{attempt}/jobs?per_page=100")["jobs"]
    except DOUBT:
        return False
    return any(j.get("name") == other and j.get("conclusion") == "failure" for j in jobs)


def run(tries, command, stdout=sys.stdout, poll=POLL, check=sibling_failed, record=None):
    """`record`: file for the shard's failed tests; without one, fast fail."""
    fast, main = record is None, os.environ.get("GITHUB_REF") == "refs/heads/main"
    most = MAX_MAIN if main else MAX_FAILED
    if not fast and main:
        first = pathlib.Path(f"{record}.start")
        first.touch() if not first.exists() else None
        end = first.stat().st_mtime + MAIN_LIMIT
    proc = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace", bufsize=1,
                            env=os.environ | {"NSUnbufferedIO": "YES"})
    reason, done = [], threading.Event()

    def stop(why):
        if not reason:
            reason.append(why)
            proc.send_signal(signal.SIGINT)

    def watch():
        while not done.wait(poll):
            if fast and check():
                stop(f"Fast fail: {SIBLING.get(os.environ.get('SHARD', ''), 'the sibling shard')} failed first")
                return
            if not fast and time.time() > end and (os.path.exists(record) or any(count >= tries for count in list(counts.values()))):
                stop("Tests failed and the time is nearly up")
                return

    counts, issues, ended, last, running, said = {}, {}, {}, None, set(), []
    if fast or main:
        threading.Thread(target=watch, daemon=True).start()
    for line in proc.stdout:
        stdout.write(line)
        said.append(line)
        text = line.rstrip("\n")
        if match := ISSUE.search(text):
            last = f"{match[3].rsplit('.', 1)[-1]}.{match[4]}"
            issues[last] = (match[1], match[2], [match[5]])
        elif match := SWIFT_TESTING.search(text):
            last = None
            issues.setdefault(match[1], (match[2], match[3], [match[4]]))
        elif last and not NEXT.search(text) and len(issues[last][2]) < LINES_MAX:
            issues[last][2].append(text)
        else:
            last = None
        if match := STARTED.search(line):
            running.add(f"{match[1].rsplit('.', 1)[-1]}.{match[2]}")
        if match := ENDED.search(line):
            ended[name := f"{match[1].rsplit('.', 1)[-1]}.{match[2]}"] = match[3]
            running.discard(name)
        if match := FAILED.search(line):
            name = f"{match[1].rsplit('.', 1)[-1]}.{match[2]}"
            counts[name] = counts.get(name, 0) + 1
            spent = sum(count >= tries for count in counts.values())
            if fast and counts[name] >= tries:
                stop(f"Fast fail: {name} failed" + (f" all {tries} attempts" if tries > 1 else ""))
            elif spent >= most:
                stop(f"{spent} tests failed")
    done.set()
    proc.stdout.close()
    try:
        code = proc.wait(timeout=GRACE if reason else None)
    except subprocess.TimeoutExpired:
        proc.kill()
        code = proc.wait()
    if reason or code:
        for name, trace, error in PYTHON.findall("".join(said)):
            issues.setdefault(name, (*(FRAME.findall(trace) or [("tests", 1)])[-1], [error]))
        failing = [(name, found) for name, found in issues.items() if ended.get(name) not in ("passed", "skipped")]
        notes = {name: evidence(name, path, number, condensed(lines)) for name, (path, number, lines) in failing}
        if fast:
            stdout.writelines(list(notes.values())[:EVIDENCE_MAX])
        else:
            bare = [name for name in [*(n for n, end in ended.items() if end == "failed"), *sorted(running if not reason else ())] if name not in notes]
            with open(record, "a", encoding="utf-8") as out:
                out.writelines(json.dumps([name, notes.get(name, "")]) + "\n" for name in [*notes, *bare])
            if code == 65 and (running or not (notes or bare)):  # Cut off in a test, or red for no named one: no full list.
                code = 1
    if reason:
        stdout.write(f"{'::error::' if fast else ''}{reason[0]}; this shard stopped.\n")
        return 1
    return code


def report(record, stdout=sys.stdout):
    """One list for the whole shard: later calls' failures must not fall off GitHub's annotation limit (review of #712)."""
    try:
        with open(record, encoding="utf-8") as rows:
            failed = dict(json.loads(row) for row in rows)
    except FileNotFoundError:
        return
    if not failed:  # Red without a named test: ci-ios.sh said so.
        return
    stdout.write(f"::error::Tests failed: {', '.join(failed)}.\n")
    stdout.writelines([note for note in failed.values() if note][:EVIDENCE_MAX])


def condensed(lines):
    """First message line, the labelled elements of its subtree (no SpringBoard icons, no blanks), then the labels on
    screen that EvidenceTestCase appended at the end."""
    labels = list(dict.fromkeys(m[2] for line in lines[1:] if (m := LABEL.search(line)) and m[1] != "Icon" and m[2].strip()))
    shown = [line[line.index(" Visible: "):] for line in lines[1:] if " Visible: " in line]
    return lines[0] + (f" Subtree: {' | '.join(labels[:LABELS_MAX])}" if labels else "") + "".join(shown[-1:])


def evidence(name, path, line, message, root=None):
    """One workflow annotation: repo-relative file, line, test name and its assertion (escaped, bounded)."""
    root = (os.environ.get("GITHUB_WORKSPACE", "") if root is None else root).rstrip("/")
    path = path[len(root) + 1:] if root and path.startswith(root + "/") else os.path.basename(path)

    def data(value):
        return value.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")

    def prop(value):
        return data(value).replace(":", "%3A").replace(",", "%2C")

    return f"::error file={prop(path)},line={int(line)},title={prop(name)}::{data(message.strip()[:MESSAGE_MAX])}\n"


if __name__ == "__main__":
    if sys.argv[1:] == ["first-round"]:
        print(str(first_round()).lower())
    elif sys.argv[1:] == ["report"]:
        report(os.environ["FAILED_TESTS"])
    else:
        sys.exit(run(int(sys.argv[1]), sys.argv[2:],
                     record=os.environ["FAILED_TESTS"] if os.environ.get("FAST_FAIL") == "false" else None))
