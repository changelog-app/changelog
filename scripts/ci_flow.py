"""CI flow that neither selects nor runs iPhone tests, so it sits outside ci_paths.TRIGGERS: editing it costs no
Mac (coordinator 2026-12-23: factory-only edits spent ~25% of occupied Mac minutes). Test selection (skip, areas,
widgets, first tests) stays in scripts/ci_paths.py.

proof: main push → `tested=true` (TestFlight may upload) when every pull request it merged passed its own iOS round or
       changed nothing in TRIGGERS. `app=false` when this push changed nothing in APP: TestFlight skips (owner,
       #79 comment 7904776029: same binary as the last build).
latest: TestFlight job on its Mac → `sha` = newest main push commit at or after this one that passes the same gate
       (owner 2026-12-22: "by the time we get one, we should just upload the latest change"); `built` = run number
       of an earlier job that already uploaded it (skip green), else empty. Doubt → this commit, upload.
debounce: pull_request → hold the macOS shards on this cheap job (retro 2026-12-17: 878 Mac-min in 2 days went
       to PR runs a newer push cancelled). Wait QUIET, then while the PR's Copilot session still works, up to
       SESSION_CAP. A newer push cancels the run here, before any Mac. Then wait for this run's ci-core: failed →
       `core=failed`, no Mac (owner 2026-12-18 Mac budget: 12 of 191 PR runs, 171 Mac-min/day). Doubt → proceed.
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


def mac_waiting(get):
    """A pull request's iOS shard waits for a runner. `get(path)` returns one API page."""
    for status in ("queued", "in_progress"):
        for run in get(f"actions/workflows/ci.yml/runs?status={status}&per_page=50")["workflow_runs"]:
            if run["event"] == "pull_request" and any(
                    j["status"] == "queued" and j["name"] in SHARDS
                    for j in get(f"actions/runs/{int(run['id'])}/jobs?per_page=100")["jobs"]):
                return True
    return False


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
    may be asked only once ci-core is green, so its GRACE starts here, for a ready head without a Copilot session too.
    Never for a head whose approved mockups need these tests."""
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


def passed(run, get=None):
    """A pull_request CI run passed ci-ios-test and the ci-ios gate, which holds ci-ios-screens to success when it ran
    (latest attempt). One rule for the queue, TestFlight and the next round (ci_paths.since)."""
    jobs = {j["name"]: j["conclusion"] for page in (get or ci_paths.gh)(f"actions/runs/{int(run['id'])}/jobs?per_page=100")
            for j in page["jobs"]}
    return all(jobs.get(name) == "success" for name in ("ci-ios-test", "ci-ios"))


def round_passed(head, get=None):
    """A pull_request CI run on `head` passed. A run started by hand is no round: it doesn't cover the touched areas. For the
    queue (admission.round_done) and TestFlight (`proof`). `get(path)` returns the API pages. A round after a passed one
    tested only what changed since then (owner 2026-12-27, ADR 0025): together they cover the version."""
    get = get or ci_paths.gh
    return any(run["head_sha"] == head and passed(run, get)
               for page in get(f"actions/workflows/ci.yml/runs?event=pull_request&head_sha={head}&per_page=20")
               for run in page["workflow_runs"])


def proof(before, sha):
    """Every queue merge (parents: base, PR head) in the push `before`..`sha` changed nothing in TRIGGERS, or its pull
    request passed its own round. Merge groups start no Mac job (owner 2026-12-26), so nothing else tested it. Two
    entries at most merge at once; anything that isn't such a chain is no proof."""
    for _ in range(10):
        [commit, *_] = ci_paths.gh(f"commits/{sha}")
        parents = [p["sha"] for p in commit["parents"]]
        if len(parents) != 2:
            return False
        paths = ci_paths.changed(parents[0], sha)
        if (paths is None or ci_paths.touches(paths)) and not round_passed(parents[1]):
            return False
        sha = parents[0]
        if sha == before:
            return True
    return False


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
    over its whole push (base: the next older main push run's head; none → no proof), else HEAD_SHA; run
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
            if proof(before, run["head_sha"]) and shipped(before, run["head_sha"]):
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
    for key, check, doubt in (("tested", lambda: proof(os.environ.get("BEFORE_SHA", ""), os.environ["HEAD_SHA"]), False),
                              ("app", shipped, True)):
        try:
            values[key] = check()
        except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError) as error:
            print(f"::warning::ci-ios {key} check failed ({type(error).__name__}); running ci-ios.", file=sys.stderr)
            values[key] = doubt
    for key, value in values.items():
        print(f"{key}={'true' if value else 'false'}")


if __name__ == "__main__":
    main(sys.argv[1])
