"""CI flow that neither selects nor runs iPhone tests, so it sits outside ci_paths.TRIGGERS: editing it costs no
Mac (coordinator 2026-12-23: factory-only edits spent ~25% of occupied Mac minutes). Test selection (skip, areas,
widgets, first tests, tested merge groups) stays in scripts/ci_paths.py.

proof: main push → `tested=true` (TestFlight may upload) when the merge group for this SHA passed ci-ios, or skipped it
       and nothing in TRIGGERS changed since the newest main ancestor whose ci-ios passed. `app=false` when this push
       changed nothing in APP: TestFlight skips (owner, #79 comment 7904776029: same binary as the last build).
latest: TestFlight job on its Mac → `sha` = newest main push commit at or after this one that passes the same gate
       (owner 2026-12-22: "by the time we get one, we should just upload the latest change"); `built` = run number
       of an earlier job that already uploaded it (skip green), else empty. Doubt → this commit, upload.
debounce: pull_request → hold the macOS shards on this cheap job (retro 2026-12-17: 878 Mac-min in 2 days went
       to PR runs a newer push cancelled). Wait QUIET, then while the PR's Copilot session still works, up to
       SESSION_CAP. A newer push cancels the run here, before any Mac. Then wait for this run's ci-core: failed →
       `core=failed`, no Mac (owner 2026-12-18 Mac budget: 12 of 191 PR runs, 171 Mac-min/day). Doubt → proceed.
merge first: pull_request → after the hold, PR shards wait (≤ MERGE_FIRST_CAP) while a merge group's shard is
       queued for a Mac, so the group takes the next free Mac (coordinator 2026-12-21, Mac queue).
Never exits non-zero: a failed job would count as a red CI round.
"""

from datetime import datetime, timezone
import os
from pathlib import Path
import re
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))  # `python3 -I` leaves the checkout off sys.path.
from scripts import ci_paths  # noqa: E402

QUIET, SESSION_CAP, POLL, CORE_CAP = 240, 3600, 30, 1200
# Owner 2026-12-18 (Mac contention: a must-fix push cost a full Mac round on most PRs): wait for this head's pending
# build critic (review.WAIT), then hold a must-fix head for its fix push, which cancels this run before any Mac.
CRITIC_CAP, HOLD_CAP = 1800, 4500
# Coordinator 2026-12-21 (Mac queue): merge groups gate every merge and compile in ~5 Mac-min, yet waited p90 16 min
# (24 h to 12-21 17Z) while PR shards held 4.4 of the 5 Macs. Fresh PR shards let a queued group go first.
MERGE_FIRST_CAP = 900
SHARDS = ("ci-ios-test", "ci-ios-screens")
# Coordinator 2026-12-18 (option A): the review request trails Copilot's session end (median 3.9 min, p75 8.2, max 17.5
# over 19); with no request yet, wait up to GRACE after that end for one. Fallback to admission.settle (#419).
GRACE = 600
COPILOT_APP, BOT = 1143301, 41898282
RED = ("failure", "timed_out")
SESSION_ENDS = ("copilot_work_finished", "copilot_work_finished_failure")
VERDICT = re.compile(r"(?m)^Verdict: (clean|must-fix)$")
FIX = "<!-- factory-review-fix:v1:"  # scripts/factory/review.py FIX


def working(timeline):
    """Copilot's session on this PR started and has not finished (its own app's events only)."""
    marks = [e["event"] for e in timeline if (e.get("performed_via_github_app") or {}).get("id") == COPILOT_APP
             and e.get("event", "").startswith("copilot_work_")]
    # `copilot_work_finished_failure` ends a session too (#409 20:08Z: died after 9 s, read as running).
    return marks.count("copilot_work_started") > sum(m in SESSION_ENDS for m in marks)


def debounce(sleep=time.sleep, clock=time.monotonic):
    start = clock()
    sleep(QUIET)
    number = os.environ.get("PR_NUMBER", "")
    while number.isdigit() and int(number) > 0 and clock() - start < SESSION_CAP:
        try:
            if core_state() in RED:  # No Mac run to wait for (#409: paths ran 58.5 min after ci-core went red).
                break
        except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError):
            pass
        try:
            timeline = [e for page in ci_paths.gh(f"issues/{int(number)}/timeline?per_page=100") for e in page]
        except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError):
            print("::warning::Copilot session check failed; starting ci-ios.", file=sys.stderr)
            break
        if not working(timeline):
            break
        print("Copilot is still working on this PR; ci-ios waits for its session to finish.")
        sleep(POLL)
    if core(sleep, clock) in RED:
        print("ci-core failed on this head; the iOS shards skip (no Mac for a red Linux check).")
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
            print("core=failed", file=output)
        return
    hold(number, os.environ.get("PR_HEAD", ""), sleep, clock)
    merge_first(sleep, clock)


def mac_waiting(get, events):
    """A CI run of `events` has an iOS shard waiting for a runner. `get(path)` returns one API page."""
    for status in ("queued", "in_progress"):
        for run in get(f"actions/workflows/ci.yml/runs?status={status}&per_page=50")["workflow_runs"]:
            if run["event"] in events and any(
                    j["status"] == "queued" and j["name"] in SHARDS
                    for j in get(f"actions/runs/{int(run['id'])}/jobs?per_page=100")["jobs"]):
                return True
    return False


def merge_first(sleep=time.sleep, clock=time.monotonic):
    start = clock()
    while clock() - start < MERGE_FIRST_CAP:
        try:
            if not mac_waiting(lambda path: ci_paths.gh(path)[0], ("merge_group",)):
                return
        except (KeyError, IndexError, OSError, TypeError, ValueError, subprocess.SubprocessError):
            return
        print("A merge group waits for a Mac; this PR's iOS shards start after it.")
        sleep(POLL)


def thread(number):
    return [c for page in ci_paths.gh(f"issues/{number}/comments?per_page=100") for c in page]


def critic(number, head):
    """This head's build critic: None (never asked), pending, failed, clean or must-fix (bot comments only); `fixed`
    first when the owner's fix round for an earlier head was posted: repair (review.state) gives one per PR, so no fix
    push can follow a later must-fix or pending verdict (#631 bc3d5a87 waited the full 75 min; coordinator
    2026-12-23). A round posted for this head is still in flight and waits (throughput review 2026-12-21, item 2).
    Sensitive PRs get a fix round per must-fix, the third included: `later` when this head's next review needs these tests
    (all but the first review and an early second, admission.before_tests) or no fix push follows: the last review was
    asked, or Copilot replied without one and finished."""
    from scripts.factory import review  # Here: its design module imports `working` from this file.
    comments = thread(number)
    if (asked := review.strict_rounds(comments)) is not None:
        given, mine = review.verdicts(asked), [r for r in asked if r[0] == head]
        if review.strict_rounds(comments, last=True):
            return "later"
        if answers := [r for r in given if r[0] == head]:
            _, outcome, answer = answers[-1]
            replied = outcome == "must-fix" and review.answered(comments, answer) and not working(
                [e for page in ci_paths.gh(f"issues/{number}/timeline?per_page=100") for e in page])
            return "later" if replied else outcome
        if review.spent(comments) or given and not review.second(comments, head):
            return "later"
        return mine[-1][1] if mine else None
    owner = os.environ.get("FACTORY_OWNER_LOGIN") or "kivarsha"  # scripts/factory/owner_identity.py (-I: no import)
    if any(str(c["user"].get("login", "")).casefold() == owner.casefold() and FIX in c["body"]
           and f"{FIX}{head} -->" not in c["body"] for c in comments):
        return "fixed"
    ours = [c for c in comments if c["user"]["id"] == BOT]
    verdicts = [v for c in ours if c["body"].startswith(f"Factory review (v1) {head}\n")
                and len(v := VERDICT.findall(c["body"])) == 1]
    if verdicts:
        return verdicts[-1][0]
    if any(c["body"].endswith(f"<!-- factory-review-failed:v1:{head} -->") for c in ours):
        return "failed"
    if any(c["body"] == f"<!-- factory-review-requested:v1:{head} -->" for c in ours):
        return "pending"
    return None


def ended(number):
    """Seconds since this PR's last Copilot session ended (its own app's events), else None."""
    ends = [e["created_at"] for page in ci_paths.gh(f"issues/{number}/timeline?per_page=100") for e in page
            if (e.get("performed_via_github_app") or {}).get("id") == COPILOT_APP and e.get("event") in SESSION_ENDS]
    if not ends:
        return None
    return (datetime.now(timezone.utc) - datetime.fromisoformat(max(ends).replace("Z", "+00:00"))).total_seconds()


def waited(number, head):
    """Seconds of GRACE already gone, or None: no review request comes before these tests. A sensitive PR's second review
    is asked only once ci-core is green, so its GRACE starts here, for a ready head without a Copilot session too. Never
    for a head whose approved mockups need these tests."""
    from scripts.factory import review
    since = ended(number)
    if not review.second(thread(number), head):
        return since
    [pull, *_] = ci_paths.gh(f"pulls/{number}")
    if review.design_shots(os.environ["GH_REPO"], pull["body"]):
        return None
    return None if since is None and pull["draft"] else 0


def hold(number, head, sleep=time.sleep, clock=time.monotonic):
    """Wait up to GRACE after the session (or, see `waited`, from now) for a request, CRITIC_CAP for a pending verdict,
    HOLD_CAP on must-fix; any doubt starts ci-ios."""
    if not (number.isdigit() and int(number) > 0 and re.fullmatch("[a-f0-9]{40}", head)):
        return
    try:
        since = waited(int(number), head)
    except (KeyError, OSError, RuntimeError, TypeError, ValueError, subprocess.SubprocessError):
        since = None
    start = clock()
    while clock() - start < HOLD_CAP:
        try:
            state = critic(int(number), head)
        except (KeyError, OSError, RuntimeError, TypeError, ValueError, subprocess.SubprocessError):
            print("::warning::Build critic check failed; starting ci-ios.", file=sys.stderr)
            return
        if state is None and since is not None and since + clock() - start < GRACE:
            print("No build critic request for this head yet; ci-ios waits up to 10 min for one.")
        elif state == "pending" and clock() - start < CRITIC_CAP:
            print("The build critic is reviewing this head; ci-ios waits for its verdict.")
        elif state == "must-fix":
            print("The build critic asked for fixes on this head; ci-ios waits for the fix push, which cancels this run.")
        else:
            return
        sleep(POLL)
    print("::warning::No fix push in time; starting ci-ios on this head.", file=sys.stderr)


def core_state():
    """This run's ci-core conclusion once completed, else None."""
    run, attempt = os.environ.get("GITHUB_RUN_ID", ""), os.environ.get("GITHUB_RUN_ATTEMPT", "")
    if not (run.isdigit() and attempt.isdigit()):
        return None
    jobs = [j for page in ci_paths.gh(f"actions/runs/{int(run)}/attempts/{int(attempt)}/jobs?per_page=100")
            for j in page["jobs"] if j["name"] == "ci-core"]
    return jobs[0]["conclusion"] if len(jobs) == 1 and jobs[0]["status"] == "completed" else None


def core(sleep=time.sleep, clock=time.monotonic):
    """This run's ci-core conclusion, or None (unknown, still running at CORE_CAP)."""
    run, attempt, start = os.environ.get("GITHUB_RUN_ID", ""), os.environ.get("GITHUB_RUN_ATTEMPT", ""), clock()
    while run.isdigit() and attempt.isdigit() and clock() - start < CORE_CAP:
        try:
            state = core_state()
        except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError):
            return None
        if state:
            return state
        sleep(POLL)
    return None


def proof(sha=None):
    sha = sha or os.environ["HEAD_SHA"]
    groups = [r for page in ci_paths.gh(f"actions/workflows/ci.yml/runs?event=merge_group&head_sha={sha}&per_page=20")
              for r in page["workflow_runs"] if r["head_sha"] == sha]
    seen = [c for r in groups for c in ci_paths.ios(r["id"])]
    if "success" in seen:
        return True
    if not seen or set(seen) != {"skipped"}:
        return False
    for event in ("merge_group", "push"):
        for page in ci_paths.gh(f"actions/workflows/ci.yml/runs?event={event}&per_page=30"):
            for run in page["workflow_runs"]:
                if run["head_sha"] == sha or "success" not in ci_paths.ios(run["id"]):
                    continue
                paths = ci_paths.changed(run["head_sha"], sha)
                if paths is not None:
                    return not ci_paths.touches(paths) or ci_paths.tested_head(sha)
    return ci_paths.tested_head(sha)


def shipped(before=None, head=None):
    """Main push: BEFORE_SHA...HEAD_SHA changed a path in APP. Doubt → True (upload)."""
    before = os.environ.get("BEFORE_SHA", "") if before is None else before
    if not re.fullmatch(r"[0-9a-f]{40}", before) or not before.strip("0"):
        return True
    paths = ci_paths.changed(before, head or os.environ["HEAD_SHA"])
    return paths is None or any(ci_paths.hit(path, ci_paths.APP) for path in paths)


UPLOADED = "TestFlight uploaded "  # ci.yml testflight: the step after a successful upload, named with its commit.


def latest():
    """(sha, built): newest main push commit ahead of HEAD_SHA whose own testflight job runs: `proof` and an APP change
    over its whole push (base: the next older main push run's head; none → doubt, counts as APP), else HEAD_SHA; run
    number of a testflight job whose upload step for it passed, else "". Skip only on that proof. Coordinator
    2026-12-23: push 94ff826d..93d1b414 bundled #606 (APP) under #646 (docs); its first-parent delta was docs only."""
    head = os.environ["HEAD_SHA"]
    ahead = {c["sha"] for page in ci_paths.gh(f"compare/{head}...main") if page.get("status") == "ahead"
             for c in page.get("commits") or []}
    runs = [r for page in ci_paths.gh("actions/workflows/ci.yml/runs?event=push&branch=main&per_page=30")
            for r in page["workflow_runs"] if r["event"] == "push" and r["head_branch"] == "main"]
    target = head
    for index, run in enumerate(runs):  # Newest first; every main push runs ci.yml.
        if run["head_sha"] in ahead:
            before = runs[index + 1]["head_sha"] if index + 1 < len(runs) else ""
            if proof(run["head_sha"]) and shipped(before, run["head_sha"]):
                target = run["head_sha"]
                break
    if not re.fullmatch(r"[0-9a-f]{40}", target):
        raise ValueError("invalid commit")
    for run in runs:
        for page in ci_paths.gh(f"actions/runs/{int(run['id'])}/jobs?per_page=100"):
            for job in page["jobs"]:
                if job["name"] == "testflight" and any(step.get("name") == UPLOADED + target and
                                                       step.get("conclusion") == "success" for step in job["steps"]):
                    return target, str(int(run["run_number"]))
    return target, ""


def main(mode):
    if mode == "debounce":
        debounce()
        return
    if mode == "latest":
        try:
            sha, built = latest()
        except (KeyError, IndexError, OSError, TypeError, ValueError, subprocess.SubprocessError) as error:
            print(f"::warning::TestFlight latest check failed ({type(error).__name__}); uploading this commit.",
                  file=sys.stderr)
            sha, built = os.environ["HEAD_SHA"], ""
        print(f"sha={sha}")
        print(f"built={built}")
        return
    if mode != "proof":
        raise SystemExit(f"unknown mode {mode}")
    values = {}
    for key, check, doubt in (("tested", proof, False), ("app", shipped, True)):
        try:
            values[key] = check()
        except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError) as error:
            print(f"::warning::ci-ios {key} check failed ({type(error).__name__}); running ci-ios.", file=sys.stderr)
            values[key] = doubt
    for key, value in values.items():
        print(f"{key}={'true' if value else 'false'}")


if __name__ == "__main__":
    main(sys.argv[1])
