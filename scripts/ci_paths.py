"""ci-ios path rule. Owner 2026-12-15: factory/docs-only PRs skip ci-ios. Every doubt runs ci-ios.

skip:  pull_request / merge_group → `skip=true` only when no changed path is in TRIGGERS.
proof: main push → `tested=true` when the merge group for this SHA passed ci-ios, or skipped it and nothing in
       TRIGGERS changed since the newest main ancestor whose ci-ios passed.
debounce: pull_request → hold the macOS shards on this cheap job (retro 2026-12-17: 878 Mac-min in 2 days went
       to PR runs a newer push cancelled). Wait QUIET, then while the PR's Copilot session still works, up to
       SESSION_CAP. A newer push cancels the run here, before any Mac. Doubt → proceed.
Never exits non-zero: a failed job would count as a red CI round.
"""

import json
import os
import subprocess
import sys
import time

# Everything ci-ios builds, tests, runs or installs. tests/test_ci_paths.py pins it: may grow, never shrink.
TRIGGERS = (
    "App/", "Packages/", "Controls/", "Shared/", "Widgets/", "QATour/", "AppTests/", "QuickLogUITests/",
    "ControlIntentTests/", "Config/", "project.yml", "Package.resolved", ".github/workflows/ci.yml", "scripts/ci_paths.py",
    "scripts/install-xcodegen.sh", "scripts/build-unsigned-device.sh", "scripts/ci-ios.sh", "scripts/require-xcode.sh",
    "scripts/home_runner.py",
)
PR_FILES_CAP, COMPARE_CAP = 3000, 300


def touches(paths):
    return any(path.startswith(t) if t.endswith("/") else path == t or path.endswith("/" + t)
               for path in paths for t in TRIGGERS)


def gh(path):
    out = subprocess.run(["gh", "api", "--paginate", "--slurp", f"repos/{os.environ['GH_REPO']}/{path}"],
                         check=True, capture_output=True, text=True, timeout=60).stdout
    return json.loads(out)


def names(files):
    return [n for f in files for n in (f["filename"], f.get("previous_filename")) if n]


def changed(base, head):
    """Paths changed base...head, or None when GitHub can't say for sure."""
    [page, *_] = gh(f"compare/{base}...{head}")
    files = page.get("files") or []
    if page.get("status") not in ("ahead", "identical") or len(files) >= COMPARE_CAP:
        return None
    return names(files)


def skip():
    if os.environ["EVENT"] == "pull_request":
        files = [f for page in gh(f"pulls/{int(os.environ['PR_NUMBER'])}/files?per_page=100") for f in page]
        paths = None if len(files) >= PR_FILES_CAP else names(files)
    else:
        paths = changed(os.environ["BASE_SHA"], os.environ["HEAD_SHA"])
    return paths is not None and not touches(paths)


QUIET, SESSION_CAP, POLL = 240, 3600, 30
COPILOT_APP = 1143301


def working(timeline):
    """Copilot's session on this PR started and has not finished (its own app's events only)."""
    marks = [e["event"] for e in timeline if (e.get("performed_via_github_app") or {}).get("id") == COPILOT_APP
             and e.get("event") in ("copilot_work_started", "copilot_work_finished")]
    return marks.count("copilot_work_started") > marks.count("copilot_work_finished")


def debounce(sleep=time.sleep, clock=time.monotonic):
    start = clock()
    sleep(QUIET)
    number = os.environ.get("PR_NUMBER", "")
    while number.isdigit() and int(number) > 0 and clock() - start < SESSION_CAP:
        try:
            timeline = [e for page in gh(f"issues/{int(number)}/timeline?per_page=100") for e in page]
        except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError):
            print("::warning::Copilot session check failed; starting ci-ios.", file=sys.stderr)
            return
        if not working(timeline):
            return
        print("Copilot is still working on this PR; ci-ios waits for its session to finish.")
        sleep(POLL)


def ios(run_id):
    jobs = [j for page in gh(f"actions/runs/{int(run_id)}/jobs?per_page=100") for j in page["jobs"]]
    return [j["conclusion"] for j in jobs if j["name"] == "ci-ios"]


def proof():
    sha = os.environ["HEAD_SHA"]
    groups = [r for page in gh(f"actions/workflows/ci.yml/runs?event=merge_group&head_sha={sha}&per_page=20")
              for r in page["workflow_runs"] if r["head_sha"] == sha]
    seen = [c for r in groups for c in ios(r["id"])]
    if "success" in seen:
        return True
    if not seen or set(seen) != {"skipped"}:
        return False
    for event in ("merge_group", "push"):
        for page in gh(f"actions/workflows/ci.yml/runs?event={event}&per_page=30"):
            for run in page["workflow_runs"]:
                if run["head_sha"] == sha or "success" not in ios(run["id"]):
                    continue
                paths = changed(run["head_sha"], sha)
                if paths is not None:
                    return not touches(paths)
    return False


def main(mode):
    if mode == "debounce":
        debounce()
        return
    key, check = {"skip": ("skip", skip), "proof": ("tested", proof)}[mode]
    try:
        value = check()
    except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError) as error:
        print(f"::warning::ci-ios path check failed ({type(error).__name__}); running ci-ios.", file=sys.stderr)
        value = False
    print(f"{key}={'true' if value else 'false'}")


if __name__ == "__main__":
    main(sys.argv[1])
