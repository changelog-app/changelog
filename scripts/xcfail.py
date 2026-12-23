"""Fast fail for iOS shards (coordinator 2026-12-19, step 1 of the owner's test-time plan).

xcfail.py TRIES CMD... runs an xcodebuild test command and streams its log. It stops the run (SIGINT, so xcodebuild
still writes the partial result bundle) when one test has failed TRIES times (its retry included), or when the sibling
iOS shard of this run already failed. Exit 1 then, with one annotation naming the cause; else xcodebuild's exit code.
Each failing test also gets one annotation with its last assertion, file and line (coordinator 2026-12-23: the repair
note quotes annotations; Copilot cannot run iOS). UI tests append the labels on screen (EvidenceTestCase).
"""

import json
import os
import re
import signal
import subprocess
import sys
import threading

FAILED = re.compile(r"Test Case '-\[([\w.]+) (\w+)\]' failed")
ENDED = re.compile(r"Test Case '-\[([\w.]+) (\w+)\]' (passed|failed)")
ISSUE = re.compile(r"^(\S+\.swift):(\d+): error: -\[([\w.]+) (\w+)\] : (.*)$")
SWIFT_TESTING = re.compile(r"Test (\w+)\(.*?\) recorded an issue at (\S+?\.swift):(\d+):\d+: (.*)$")
EVIDENCE_MAX, MESSAGE_MAX = 3, 900
SIBLING = {"test": "ci-ios-screens", "screens": "ci-ios-test"}
POLL, GRACE = 30, 120


def sibling_failed(env=os.environ):
    """The other shard of this run attempt concluded `failure`. API doubt → keep testing."""
    other = SIBLING.get(env.get("SHARD", ""))
    run, repo, attempt = env.get("GITHUB_RUN_ID", ""), env.get("GITHUB_REPOSITORY", ""), env.get("GITHUB_RUN_ATTEMPT", "1")
    if not (other and run.isdigit() and attempt.isdigit() and re.fullmatch(r"[\w.-]+/[\w.-]+", repo)):
        return False
    try:
        out = subprocess.run(["gh", "api", f"repos/{repo}/actions/runs/{run}/attempts/{attempt}/jobs?per_page=100"],
                             capture_output=True, text=True, timeout=30)
        jobs = json.loads(out.stdout)["jobs"] if out.returncode == 0 else []
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
        return False
    return any(j.get("name") == other and j.get("conclusion") == "failure" for j in jobs)


def run(tries, command, stdout=sys.stdout, poll=POLL, check=sibling_failed):
    proc = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1,
                            env=os.environ | {"NSUnbufferedIO": "YES"})
    reason, done = [], threading.Event()

    def stop(why):
        if not reason:
            reason.append(why)
            proc.send_signal(signal.SIGINT)

    def watch():
        while not done.wait(poll):
            if check():
                stop(f"{SIBLING.get(os.environ.get('SHARD', ''), 'the sibling shard')} failed first")
                return

    threading.Thread(target=watch, daemon=True).start()
    counts, issues, ended = {}, {}, {}
    for line in proc.stdout:
        stdout.write(line)
        text = line.rstrip("\n")
        if match := ISSUE.search(text):
            issues[f"{match[3].rsplit('.', 1)[-1]}.{match[4]}"] = (match[1], match[2], match[5])
        elif match := SWIFT_TESTING.search(text):
            issues.setdefault(match[1], (match[2], match[3], match[4]))
        if match := ENDED.search(line):
            ended[f"{match[1].rsplit('.', 1)[-1]}.{match[2]}"] = match[3]
        if match := FAILED.search(line):
            name = f"{match[1].rsplit('.', 1)[-1]}.{match[2]}"
            counts[name] = counts.get(name, 0) + 1
            if counts[name] >= tries:
                stop(f"{name} failed" + (f" all {tries} attempts" if tries > 1 else ""))
    done.set()
    proc.stdout.close()
    try:
        code = proc.wait(timeout=GRACE if reason else None)
    except subprocess.TimeoutExpired:
        proc.kill()
        code = proc.wait()
    if reason or code:
        failing = [(name, found) for name, found in issues.items() if ended.get(name) != "passed"]
        for name, (path, number, message) in failing[:EVIDENCE_MAX]:
            stdout.write(evidence(name, path, number, message))
    if reason:
        stdout.write(f"::error::Fast fail: {reason[0]}; this shard stopped.\n")
        return 1
    return code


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
    sys.exit(run(int(sys.argv[1]), sys.argv[2:]))
