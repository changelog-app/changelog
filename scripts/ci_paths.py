"""ci-ios path rule. Owner 2026-12-15: factory/docs-only PRs skip ci-ios. Every doubt runs ci-ios.

skip:  pull_request / merge_group → `skip=true` only when no changed path is in TRIGGERS.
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
areas, widgets: owner test-time plan A (coordinator 2026-12-19). PR rounds capture light + dark for UI areas
       whose paths changed (scripts/screenshot-sets/*.json `area` + `paths`); a changed path no area claims → `all`;
       NO_AREA paths select none. `shares` splits them: SCREENS_AREAS on ci-ios-screens, the rest on ci-ios-test.
       ci-ios-screens runs for those areas or WIDGETS paths (widgets last; dark-AX, screens share dark, contrast warm
       the simulator when no area ran). Main full suite: all light on test, dark split by `shares`.
merge first: pull_request → after the hold, PR shards wait (≤ MERGE_FIRST_CAP) while a merge group's shard is
       queued for a Mac, so the group takes the next free Mac (coordinator 2026-12-21, Mac queue).
tested: merge_group → `skip=true` also when the group's PR head passed its iOS round (ci-ios-test + the ci-ios gate)
       and nothing in TRIGGERS changed from that head to the group commit (owner drain 2026-12-19; owner 2026-12-20:
       merge groups compile only, and that head's test shard compiled the same tree). main push `proof` accepts it.
Never exits non-zero: a failed job would count as a red CI round.
"""

import base64
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

# Everything ci-ios builds, tests, runs or installs. tests/test_ci_paths.py pins it: may grow, never shrink.
# #571 retired the Control Center extension and its test paths.
TRIGGERS = (
    "App/", "Packages/", "Shared/", "Widgets/", "QATour/", "AppTests/", "QuickLogUITests/",
    "Config/", "project.yml", "Package.resolved", ".github/workflows/ci.yml", "scripts/ci_paths.py",
    "scripts/install-xcodegen.sh", "scripts/build-unsigned-device.sh", "scripts/ci-ios.sh", "scripts/require-xcode.sh",
    "scripts/app-group.sh", "scripts/screenshot-sets/", "scripts/capture-feed-timer.sh", "scripts/ocr-lines.swift",
    "docs/design/pebble-tokens.json",  # CoreAppTests reads the widget sizes.
)
# What the shipped build compiles, bundles or signs: target sources, Info.plist, entitlements, privacy manifests, assets,
# xcconfig, Core, pinned packages, project generation and the archive script. May grow, never shrink.
APP = ("App/", "Widgets/", "Shared/", "Packages/", "Config/", "project.yml", "Package.resolved",
       "scripts/install-xcodegen.sh", "scripts/testflight-upload.sh")
PR_FILES_CAP, COMPARE_CAP = 3000, 300
# Paths no light/dark screen area renders: unit tests run on every round; widget code has its own shard.
NO_AREA = ("AppTests/", "Packages/Core/Tests/", "QATour/", "Widgets/", "docs/design/pebble-tokens.json",
           "App/QAQuickLogBoard.swift", "QuickLogUITests/WidgetScreenshotTests+Boards.swift",
           "App/QALockWidgetFaces.swift", "App/QACareTimesBoard.swift", "QuickLogUITests/WidgetScreenshotTests.swift",
           "QuickLogUITests/CareTimesEvidence.swift",
           "QuickLogUITests/HomeWidgetEvidence.swift", "QuickLogUITests/WidgetScreenshotTests+QuickLog.swift")
# Widget capture inputs: every widget target source (tests/test_ci_paths.py pins project.yml), Core widget snapshot
# and day-line models, widget test code, and the build and capture plumbing.
WIDGETS = ("Widgets/", "Shared/", "App/SyntheticWidget.swift", "App/QAHooks.swift", "App/QALockWidgetFaces.swift",
           "App/QAQuickLogBoard.swift", "QuickLogUITests/WidgetScreenshotTests+Boards.swift",
           "App/QACareTimesBoard.swift",
           "App/Pebble/PebbleTokens.swift",
           "App/Pebble/PebbleWidgetTokens.swift", "App/QuickLogIntent.swift", "App/OpenQuickLogIntents.swift",
           "App/Assets.xcassets/", "Packages/Core/Sources/Core/WidgetSnapshot.swift",
           "Packages/Core/Sources/Core/WidgetSnapshot+Shared.swift",
           "Packages/Core/Sources/Core/PracticeWidgetTimes.swift", "Packages/Core/Sources/Core/DayLineModel.swift",
           "Packages/Core/Sources/Core/DayLineWindow.swift", "Packages/Core/Sources/Core/DurationText.swift",
           "QuickLogUITests/WidgetScreenshotTests.swift", "QuickLogUITests/WidgetScreenshotTests+QuickLog.swift",
           "QuickLogUITests/HomeWidgetEvidence.swift", "QuickLogUITests/CareTimesEvidence.swift", "Config/",
           "project.yml", "Package.resolved", ".github/workflows/ci.yml", "scripts/ci_paths.py", "scripts/ci-ios.sh",
           "scripts/require-xcode.sh", "scripts/install-xcodegen.sh", "scripts/build-unsigned-device.sh",
           "scripts/app-group.sh")
# #288 feed-timer capture inputs: the path-gated ci-ios-timer job.
TIMER = ("App/FeedTimers.swift", "App/FeedTimerPlan.swift", "Shared/FeedTimerAttributes.swift",
         "Widgets/FeedTimerLiveActivity.swift", "QATour/FeedTimerTour.swift", "scripts/capture-feed-timer.sh",
         "scripts/ocr-lines.swift")
SETS = Path(__file__).resolve().parent / "screenshot-sets"
ROOT = Path(__file__).resolve().parents[1]


def hit(path, patterns):
    return any(path.startswith(t) if t.endswith("/") else path == t or path.endswith("/" + t) for t in patterns)


def touches(paths):
    return any(hit(path, TRIGGERS) for path in paths)


def gh(path):
    out = subprocess.run(["gh", "api", "--paginate", "--slurp", f"repos/{os.environ['GH_REPO']}/{path}"],
                         check=True, capture_output=True, text=True, timeout=60).stdout
    return json.loads(out)


def names(files):
    return [n for f in files for n in (f["filename"], f.get("previous_filename")) if n]


def changed_files(base, head):
    """Files changed base...head (with patches), or None when GitHub can't say for sure."""
    [page, *_] = gh(f"compare/{base}...{head}")
    files = page.get("files") or []
    if page.get("status") not in ("ahead", "identical") or len(files) >= COMPARE_CAP:
        return None
    return files


def changed(base, head):
    """Paths changed base...head, or None when GitHub can't say for sure."""
    files = changed_files(base, head)
    return None if files is None else names(files)


def registry():
    """{area: paths it claims} from scripts/screenshot-sets/*.json."""
    claims = {}
    for path in sorted(SETS.glob("*.json")):
        data = json.loads(path.read_text(encoding="utf-8"))
        claims.setdefault(data["area"], []).extend(data.get("paths", []))
    return claims


def areas(paths, claims=None):
    """`all`, `none` or comma-separated areas to capture on a PR round."""
    claims = registry() if claims is None else claims
    if paths is None:
        return "all"
    found = set()
    for path in paths:
        if not touches([path]) or hit(path, NO_AREA):
            continue
        owners = {area for area, own in claims.items() if hit(path, own)}
        if not owners:
            return "all"
        found |= owners
    return ",".join(sorted(found)) or "none"


# Owner 2026-12-23 (7 of 21 widget rounds 12-20..23: #531 #542 #553 listed app sources in project.yml, #494 changed
# ci-core): these two count for widgets only through what reaches widget capture. A project.yml edit that only adds or
# drops `.swift` list entries outside WIDGETS (tests pin every widget-target source into WIDGETS), or a ci.yml edit
# inside jobs that never run widgets, is neutral. No patch, unreadable file or any other line → widgets run.
WIDGET_JOBS = ("paths", "ci-ios-test", "ci-ios-screens", "ci-ios")
LISTED = re.compile(r"[+-]\s+- (\S+\.swift)\s*")
HUNK = re.compile(r"@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@")


def touched(patch):
    """New-file line number at each added or removed line of a unified diff."""
    out, new = [], 0
    for line in patch.splitlines():
        if match := HUNK.match(line):
            new = int(match[1])
        elif line.startswith("+"):
            out.append(new)
            new += 1
        elif line.startswith("-"):
            out.append(new)
        elif not line.startswith("\\"):
            new += 1
    return out


def jobs_by_line(text):
    """{line number: job id} for ci.yml; workflow-wide lines (outside `jobs:`) map to None."""
    job, in_jobs, out = None, False, {}
    for number, line in enumerate(text.splitlines(), 1):
        if line.startswith("jobs:"):
            in_jobs, job = True, None
        elif in_jobs and (match := re.fullmatch(r"  ([\w-]+):\s*", line)):
            job = match[1]
        elif line[:1] not in ("", " ", "#"):
            in_jobs, job = False, None
        out[number] = job
    return out


def neutral(file, read):
    patch, name = file.get("patch"), file.get("filename")
    if not patch or file.get("previous_filename") or file.get("status") not in ("modified", "changed"):
        return False
    lines = [line for line in patch.splitlines() if line[:1] in "+-" and not line.startswith(("+++", "---"))]
    if name == "project.yml":
        return all((m := LISTED.fullmatch(line)) and not hit(m[1], WIDGETS) for line in lines)
    if name == ".github/workflows/ci.yml":
        jobs = jobs_by_line(read(name))
        return all(jobs.get(n) not in (None, *WIDGET_JOBS) for n in touched(patch))
    return False


# Coordinator 2026-12-23 (a red UI round failed ~38 min into its shard): UI tests the PR adds or edits run right after
# the unit tests, in their own call, before the rest of their pass. Widget tests keep their warm-simulator slot.
FIRST_MAX = 15
TEST_FUNC = re.compile(r"\s*(?:@MainActor\s+)?func (test\w+)\(\)")
TEST_TYPE = re.compile(r"\s*(?:final\s+)?(?:class|extension)\s+(\w+)")


def first(files, root=ROOT):
    """`QuickLogUITests/<Class>/<test>` ids of the test functions whose bodies the patch touches (every test of an added
    file), comma-separated, at most FIRST_MAX. Doubt → "" (normal order)."""
    found = []
    for file in files or ():
        name = file.get("filename") or ""
        if (file.get("status") == "removed" or not re.fullmatch(r"QuickLogUITests/[\w+-]+\.swift", name)
                or hit(name, WIDGETS)):
            continue
        lines = (root / name).read_text(encoding="utf-8").splitlines()
        changed = None if file.get("status") == "added" else set(touched(file.get("patch") or ""))
        kind, current, tests = None, None, []

        def close(end):
            if current and (changed is None or changed & set(range(current[1], end))):
                tests.append(current[0])

        for number, line in enumerate(lines, 1):
            if match := TEST_TYPE.match(line):
                close(number)
                kind, current = match[1], None
            elif kind and (match := TEST_FUNC.match(line)):
                close(number)
                current = (f"QuickLogUITests/{kind}/{match[1]}", number)
        close(len(lines) + 1)
        found += tests
    return ",".join(list(dict.fromkeys(found))[:FIRST_MAX])


def head_text(path):
    blob = gh(f"contents/{path}?ref={os.environ['HEAD_SHA']}")[0]
    return base64.b64decode(blob["content"]).decode("utf-8")


def widgets(paths, files=(), read=head_text):
    if paths is None:
        return True
    quiet, loud = set(), set()
    for file in files:
        try:
            (quiet if neutral(file, read) else loud).add(file["filename"])
        except (KeyError, OSError, TypeError, ValueError, IndexError, subprocess.SubprocessError):
            loud.add(file.get("filename"))
    return any(hit(path, WIDGETS) for path in paths if path not in quiet - loud)


# Balance (coordinator 2026-12-19 step 3; #491 round 4 put 54 min of UI tests on ci-ios-test): on PR rounds these
# areas run on ci-ios-screens, ahead of widgets (~28 min, which warms its simulator); other areas, new ones too, on
# ci-ios-test with the unlisted tests. 19 of the last 21 iOS PRs selected every area. LogSheets (7 min) moved to
# test: run 50656588382 took test 48 min (43 without retries), screens 60.
SCREENS_AREAS = ("Backup", "DayLine", "Practice", "Settings", "Timeline")


def shares(selected, claims=None):
    """(ci-ios-test areas, ci-ios-screens areas), each `none` or comma-separated."""
    claims = registry() if claims is None else claims
    on = sorted(claims) if selected == "all" else [] if selected == "none" else selected.split(",")
    return (",".join(a for a in on if a not in SCREENS_AREAS) or "none",
            ",".join(a for a in on if a in SCREENS_AREAS) or "none")


def files_changed():
    if os.environ["EVENT"] == "pull_request":
        files = [f for page in gh(f"pulls/{int(os.environ['PR_NUMBER'])}/files?per_page=100") for f in page]
        return None if len(files) >= PR_FILES_CAP else files
    return changed_files(os.environ["BASE_SHA"], os.environ["HEAD_SHA"])


def changed_paths():
    files = files_changed()
    return None if files is None else names(files)


def skip(paths):
    return paths is not None and not touches(paths)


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
            timeline = [e for page in gh(f"issues/{int(number)}/timeline?per_page=100") for e in page]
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
            if not mac_waiting(lambda path: gh(path)[0], ("merge_group",)):
                return
        except (KeyError, IndexError, OSError, TypeError, ValueError, subprocess.SubprocessError):
            return
        print("A merge group waits for a Mac; this PR's iOS shards start after it.")
        sleep(POLL)


def critic(number, head):
    """This head's build critic: None (never asked), pending, failed, clean or must-fix (bot comments only); `fixed`
    first when the owner's fix round for an earlier head was posted: repair (review.state) gives one per PR, so no fix
    push can follow a later must-fix or pending verdict (#631 bc3d5a87 waited the full 75 min; coordinator
    2026-12-23). A round posted for this head is still in flight and waits (throughput review 2026-12-21, item 2)."""
    comments = [c for page in gh(f"issues/{number}/comments?per_page=100") for c in page]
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
    ends = [e["created_at"] for page in gh(f"issues/{number}/timeline?per_page=100") for e in page
            if (e.get("performed_via_github_app") or {}).get("id") == COPILOT_APP and e.get("event") in SESSION_ENDS]
    if not ends:
        return None
    return (datetime.now(timezone.utc) - datetime.fromisoformat(max(ends).replace("Z", "+00:00"))).total_seconds()


def hold(number, head, sleep=time.sleep, clock=time.monotonic):
    """Wait up to GRACE after the session for a request, CRITIC_CAP for a pending verdict, HOLD_CAP on must-fix;
    any doubt starts ci-ios."""
    if not (number.isdigit() and int(number) > 0 and re.fullmatch("[a-f0-9]{40}", head)):
        return
    try:
        since = ended(int(number))
    except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError):
        since = None
    start = clock()
    while clock() - start < HOLD_CAP:
        try:
            state = critic(int(number), head)
        except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError):
            print("::warning::Build critic check failed; starting ci-ios.", file=sys.stderr)
            return
        if state is None and since is not None and since + clock() - start < GRACE:
            print("No build critic request for this head yet; ci-ios waits up to 10 min after Copilot's session.")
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
    jobs = [j for page in gh(f"actions/runs/{int(run)}/attempts/{int(attempt)}/jobs?per_page=100")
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


def ios(run_id):
    jobs = [j for page in gh(f"actions/runs/{int(run_id)}/jobs?per_page=100") for j in page["jobs"]]
    return [j["conclusion"] for j in jobs if j["name"] == "ci-ios"]


def shards_passed(head):
    """A pull_request CI run on `head` passed ci-ios-test and the ci-ios gate (latest attempt). The gate holds
    ci-ios-screens to success when it ran; owner 2026-12-20: merge groups only compile."""
    for page in gh(f"actions/workflows/ci.yml/runs?event=pull_request&head_sha={head}&per_page=20"):
        for run in page["workflow_runs"]:
            jobs = {j["name"]: j["conclusion"] for p in gh(f"actions/runs/{int(run['id'])}/jobs?per_page=100")
                    for j in p["jobs"]}
            if run["head_sha"] == head and all(jobs.get(n) == "success" for n in ("ci-ios-test", "ci-ios")):
                return True
    return False


def tested_head(sha):
    """Merge group commit (parents: base, PR head) whose iOS inputs equal its PR head's, and that head passed its iOS
    round: the group's compile would repeat a passed build. Measured 12-18/19: ~12 Mac-min per group, about half qualify."""
    [commit, *_] = gh(f"commits/{sha}")
    parents = [p["sha"] for p in commit["parents"]]
    if len(parents) != 2:
        return False
    paths = changed(parents[1], sha)
    return paths is not None and not touches(paths) and shards_passed(parents[1])


def proof(sha=None):
    sha = sha or os.environ["HEAD_SHA"]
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
                    return not touches(paths) or tested_head(sha)
    return tested_head(sha)


def shipped(before=None, head=None):
    """Main push: BEFORE_SHA...HEAD_SHA changed a path in APP. Doubt → True (upload)."""
    before = os.environ.get("BEFORE_SHA", "") if before is None else before
    if not re.fullmatch(r"[0-9a-f]{40}", before) or not before.strip("0"):
        return True
    paths = changed(before, head or os.environ["HEAD_SHA"])
    return paths is None or any(hit(path, APP) for path in paths)


UPLOADED = "TestFlight uploaded "  # ci.yml testflight: the step after a successful upload, named with its commit.


def latest():
    """(sha, built): newest main push commit ahead of HEAD_SHA whose own testflight job runs: `proof` and an APP change
    over its whole push (base: the next older main push run's head; none → doubt, counts as APP), else HEAD_SHA; run
    number of a testflight job whose upload step for it passed, else "". Skip only on that proof. Coordinator
    2026-12-23: push 94ff826d..93d1b414 bundled #606 (APP) under #646 (docs); its first-parent delta was docs only."""
    head = os.environ["HEAD_SHA"]
    ahead = {c["sha"] for page in gh(f"compare/{head}...main") if page.get("status") == "ahead"
             for c in page.get("commits") or []}
    runs = [r for page in gh("actions/workflows/ci.yml/runs?event=push&branch=main&per_page=30")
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
        for page in gh(f"actions/runs/{int(run['id'])}/jobs?per_page=100"):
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
    checks = {"tested": proof, "app": shipped} if mode == "proof" else {"files": files_changed}
    doubt = {"tested": False, "app": True, "files": None}
    values = {}
    for key, check in checks.items():
        try:
            values[key] = check()
        except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError) as error:
            print(f"::warning::ci-ios {key} check failed ({type(error).__name__}); running ci-ios.", file=sys.stderr)
            values[key] = doubt[key]
    if mode != "proof":
        files = values.pop("files")
        paths = None if files is None else names(files)
        try:
            test, screens = shares(areas(paths))
        except (KeyError, OSError, TypeError, ValueError) as error:
            print(f"::warning::ci-ios area check failed ({type(error).__name__}); capturing all.", file=sys.stderr)
            test = screens = "all"
        wide = widgets(paths, files or ())
        try:
            ahead = first(files)
        except (KeyError, OSError, TypeError, ValueError, UnicodeDecodeError) as error:
            print(f"::warning::ci-ios first-tests check failed ({type(error).__name__}); normal order.", file=sys.stderr)
            ahead = ""
        values = {"skip": skip(paths), "widgets": wide, "first": ahead, "test_areas": test, "screens_areas": screens,
                  "screens": wide or screens != "none", "timer": paths is None or any(p in TIMER for p in paths)}
        if os.environ.get("EVENT") == "merge_group" and not values["skip"]:
            try:
                if tested_head(os.environ["HEAD_SHA"]):
                    print("PR head passed its iOS round; nothing in TRIGGERS changed since. ci-ios skips.", file=sys.stderr)
                    values["skip"] = True
            except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError) as error:
                print(f"::warning::ci-ios tested-head check failed ({type(error).__name__}); compiling.", file=sys.stderr)
    for key, value in values.items():
        print(f"{key}={value if isinstance(value, str) else 'true' if value else 'false'}")


if __name__ == "__main__":
    main(sys.argv[1])
