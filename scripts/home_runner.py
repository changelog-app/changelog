"""Home Mac runners (owner 2026-12-18): an accelerator, never a dependency.

pick: print one `<job>=<runs-on JSON>` line per Mac job for $GITHUB_OUTPUT. A job goes home only when
  - the run is a same-repo pull_request or the nightly main dispatch (merge groups and main pushes never ask), and
  - this run's previous attempt left no home job unstarted (the controller's 10-minute fallback re-ran it), and
  - no home job waits for a runner anywhere (a queued heartbeat means home is off or full), and
  - home shows life: a home job runs now or the heartbeat succeeded within FRESH, and
  - fewer than CAPACITY home jobs run.
Any doubt or API error → GitHub-hosted. Never exits non-zero.
"""

import json
import os
import subprocess
import sys
from datetime import datetime, timedelta, timezone

LABEL = "changelog-home"
HOME = ["self-hosted", "macOS", "ARM64", LABEL]
# Nightly CodeQL `build` stays hosted: Xcode 26.6 does not run on macOS 27 (owner 2026-12-18).
HOSTED = {"test": "xcode-27", "screens": "xcode-27", "qa_tour": "xcode-27"}
WANT = {"pull_request": ("test", "screens"), "workflow_dispatch": ("qa_tour",)}
CAPACITY, FRESH = 3, timedelta(minutes=45)
WAITING = {"queued", "waiting", "pending", "requested"}


def gh(path):
    # python3 -I (as CI runs it) can't import ci_paths beside this file.
    out = subprocess.run(["gh", "api", "--paginate", "--slurp", f"repos/{os.environ['GH_REPO']}/{path}"],
                         check=True, capture_output=True, text=True, timeout=60).stdout
    return json.loads(out)


def stamp(text):
    return datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)


def home(job):
    return LABEL in (job.get("labels") or [])


def jobs(run_id, attempt):
    return [j for page in gh(f"actions/runs/{int(run_id)}/attempts/{int(attempt)}/jobs?per_page=100")
            for j in page["jobs"]]


def free(now):
    """Home slots free right now; 0 when home is off, full or unknown."""
    run, attempt = os.environ["RUN_ID"], int(os.environ["RUN_ATTEMPT"])
    if attempt > 1 and any(home(j) and not j.get("runner_name") and j["conclusion"] == "cancelled"
                           for j in jobs(run, attempt - 1)):
        return 0
    live = [j for status in ("queued", "in_progress") for page in gh(f"actions/runs?status={status}&per_page=100")
            for r in page["workflow_runs"] for j in jobs(r["id"], r["run_attempt"]) if home(j)]
    if any(j["status"] in WAITING for j in live):
        return 0
    busy = sum(j["status"] == "in_progress" for j in live)
    beats = [r for page in gh("actions/workflows/home-heartbeat.yml/runs?status=success&per_page=1")
             for r in page["workflow_runs"]]
    alive = busy > 0 or any(now - stamp(r["updated_at"]) <= FRESH for r in beats)
    return max(CAPACITY - busy, 0) if alive else 0


def pick(now=None):
    event = os.environ["EVENT"]
    eligible = (event == "pull_request" and os.environ.get("HEAD_REPO") == os.environ["GH_REPO"]) or (
        event == "workflow_dispatch" and os.environ.get("REF") == "refs/heads/main")
    slots = free(now or datetime.now(timezone.utc)) if eligible else 0
    chosen = {}
    for job in WANT.get(event, ()):
        chosen[job], slots = (HOME, slots - 1) if slots > 0 else (HOSTED[job], slots)
    return {job: chosen.get(job, HOSTED[job]) for job in HOSTED}


def main():
    try:
        chosen = pick()
    except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError) as error:
        print(f"::warning::Home runner check failed ({type(error).__name__}); using GitHub-hosted.", file=sys.stderr)
        chosen = dict(HOSTED)
    for job, runner in chosen.items():
        print(f"{job}={json.dumps(runner, separators=(',', ':'))}")


if __name__ == "__main__":
    main()
