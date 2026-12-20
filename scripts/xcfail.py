"""Fast fail for iOS shards (coordinator 2026-12-19, step 1 of the owner's test-time plan).

xcfail.py TRIES CMD... runs an xcodebuild test command and streams its log. It stops the run (SIGINT, so xcodebuild
still writes the partial result bundle) when one test has failed TRIES times (its retry included), or when the sibling
iOS shard of this run already failed. Exit 1 then, with one annotation naming the cause; else xcodebuild's exit code.
"""

import json
import os
import re
import signal
import subprocess
import sys
import threading

FAILED = re.compile(r"Test Case '-\[([\w.]+) (\w+)\]' failed")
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
    counts = {}
    for line in proc.stdout:
        stdout.write(line)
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
    if reason:
        stdout.write(f"::error::Fast fail: {reason[0]}; this shard stopped.\n")
        return 1
    return code


if __name__ == "__main__":
    sys.exit(run(int(sys.argv[1]), sys.argv[2:]))
