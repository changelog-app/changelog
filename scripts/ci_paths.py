"""ci-ios path rule. Owner 2026-12-15: factory/docs-only PRs skip ci-ios. Every doubt runs ci-ios.

skip:  pull_request / merge_group → `skip=true` only when no changed path is in TRIGGERS.
areas, widgets: owner test-time plan A (coordinator 2026-12-19). PR rounds capture light + dark for UI areas
       whose paths changed (scripts/screenshot-sets/*.json `area` + `paths`); a changed path no area claims → `all`;
       NO_AREA paths select none. `shares` splits them: SCREENS_AREAS on ci-ios-screens, the rest on ci-ios-test (Settings
       too when every area and widgets run).
       ci-ios-screens runs for those areas or WIDGETS paths (widgets last; dark-AX, screens share dark, contrast warm
       the simulator when no area ran). Main full suite: all light on test, dark split by `shares`.
tested: merge_group → `skip=true` also when the group's PR head passed its iOS round (ci-ios-test + the ci-ios gate)
       and nothing in TRIGGERS changed from that head to the group commit (owner drain 2026-12-19; owner 2026-12-20:
       merge groups compile only, and that head's test shard compiled the same tree). main push `proof` accepts it.
Waits, holds, `proof` and the TestFlight pick: scripts/ci_flow.py.
Never exits non-zero: a failed job would count as a red CI round.
"""

import base64
import fnmatch
import json
import os
from pathlib import Path
import re
import subprocess
import sys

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
           "App/QALockWidgetFaces.swift", "App/QACareTimesBoard.swift", "QuickLogUITests/WidgetScreenshotTests.swift",
           "QuickLogUITests/CareTimesEvidence.swift")
# Widget capture inputs: every widget target source (tests/test_ci_paths.py pins project.yml), Core widget snapshot
# and day-line models, widget test code, and the build and capture plumbing.
WIDGETS = ("Widgets/", "Shared/", "App/SyntheticWidget.swift", "App/QAHooks.swift", "App/QALockWidgetFaces.swift",
           "App/QACareTimesBoard.swift",
           "App/Pebble/PebbleTokens.swift",
           "App/Pebble/PebbleWidgetTokens.swift", "App/QuickLogIntent.swift", "App/OpenQuickLogIntents.swift",
           "App/Assets.xcassets/", "Packages/Core/Sources/Core/WidgetSnapshot.swift",
           "Packages/Core/Sources/Core/WidgetSnapshot+Shared.swift",
           "App/FeedTimerIntents.swift",
           "Packages/Core/Sources/Core/PracticeWidgetTimes.swift", "Packages/Core/Sources/Core/DayLineModel.swift",
           "Packages/Core/Sources/Core/DayLineWindow.swift", "Packages/Core/Sources/Core/DurationText.swift",
           "QuickLogUITests/CareTimesEvidence.swift", "Config/",
           "project.yml", "Package.resolved", ".github/workflows/ci.yml", "scripts/ci_paths.py", "scripts/ci-ios.sh",
           "scripts/require-xcode.sh", "scripts/install-xcodegen.sh", "scripts/build-unsigned-device.sh",
           "scripts/app-group.sh")
# #288 feed-timer capture inputs: the path-gated ci-ios-timer job.
TIMER = ("App/FeedTimers.swift", "App/FeedTimerPlan.swift", "Shared/FeedTimerAttributes.swift",
         "App/FeedTimerIntents.swift", "App/QuickLogStore+TimerActions.swift", "Shared/FeedTimerFaces.swift",
         "Widgets/FeedTimerLiveActivity.swift", "QATour/FeedTimerTour.swift", "scripts/capture-feed-timer.sh",
         "scripts/ocr-lines.swift")
SETS = Path(__file__).resolve().parent / "screenshot-sets"
ROOT = Path(__file__).resolve().parents[1]


# By name (2026-12-25: #598, #631 and #714 each edited the lists above and clashed there, a Mac round per clash), so a
# new widget test, QA board or widget intent needs no line in them. A name nothing matches still captures every area.
WIDGET_CODE = ("App/QA*Widget*.swift", "App/QA*Board.swift", "QuickLogUITests/*Widget*.swift")
NO_AREA += WIDGET_CODE
WIDGETS += (*WIDGET_CODE, "App/*Widget*.swift", "App/*Intents.swift", "Packages/Core/Sources/Core/*Widget*.swift")


def hit(path, patterns):
    """A folder (`x/`), a file, or a name pattern (`*`)."""
    return any(path.startswith(t) if t.endswith("/") else fnmatch.fnmatchcase(path, t) if "*" in t
               else path == t or path.endswith("/" + t) for t in patterns)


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
        if not touches([path]):
            continue
        owners = {area for area, own in claims.items() if hit(path, own)}
        if not owners:
            if hit(path, NO_AREA):
                continue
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


def shares(selected, claims=None, wide=False):
    """(ci-ios-test areas, ci-ios-screens areas), each `none` or comma-separated. `wide`: a PR round that captures widgets;
    with every area selected too, screens ends last, so Settings (4 tests) runs on ci-ios-test (2026-12-25: ten linked
    pairs ended 67 min sooner in all)."""
    claims = registry() if claims is None else claims
    on = sorted(claims) if selected == "all" else [] if selected == "none" else selected.split(",")
    screens = [a for a in on if a in SCREENS_AREAS and not (wide and a == "Settings" and set(on) == set(claims))]
    return ",".join(a for a in on if a not in screens) or "none", ",".join(screens) or "none"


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


def main(mode):
    if mode != "skip":  # debounce, proof, latest: scripts/ci_flow.py, outside TRIGGERS.
        raise SystemExit(f"unknown mode {mode}")
    try:
        files = files_changed()
    except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError) as error:
        print(f"::warning::ci-ios files check failed ({type(error).__name__}); running ci-ios.", file=sys.stderr)
        files = None
    paths = None if files is None else names(files)
    wide = widgets(paths, files or ())
    try:
        test, screens = shares(areas(paths), wide=wide)
    except (KeyError, OSError, TypeError, ValueError) as error:
        print(f"::warning::ci-ios area check failed ({type(error).__name__}); capturing all.", file=sys.stderr)
        test = screens = "all"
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
