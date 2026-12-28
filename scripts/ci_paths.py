"""ci-ios path rule. Owner 2026-12-15: factory/docs-only PRs skip ci-ios. Every doubt runs ci-ios.

skip:  pull_request → `skip=true` only when no changed path is in TRIGGERS.
areas: a PR round runs only the UI tests of the areas its paths touch (scripts/screenshot-sets/*.json), light and dark,
       plus EveryRound's one test (owner 2026-12-25: a round took two hours). Pictures its approved plan maps count as
       touched. An edit in the UI tests runs the area whose tests use it; a helper of several areas gets one try, in the
       shortest, and main's full suite runs the rest (owner 2026-12-25: changed files only). What nobody claims runs
       Today, so a new screen never gets zero pictures. `about`: a Mac builder's pull request runs only the areas it is
       really about. `shares`: one Mac, two when one could run into the job's limit. Main full suite: every area.
since: once a round of the pull request passed, the next ones test what changed since the last passed one, always with
       build, unit tests and EveryRound (owner 2026-12-27, ADR 0025). The screens its plan names count as changed when app
       code did. The passed round's other pictures come along for the review. Every doubt tests everything the pull request
       touches.
Waits, holds, `proof` and the TestFlight pick: scripts/ci_flow.py.
Never exits non-zero: a failed job would count as a red CI round.
"""

import fnmatch
import io
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import quote
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))  # `python3 -I` leaves the checkout off sys.path.
from scripts.factory.owner_identity import DEFAULT_ID, author  # noqa: E402
from scripts.factory.watchdog import BOT_ID, LINKS  # noqa: E402

# Everything ci-ios builds, tests, runs or installs. tests/test_ci_paths.py pins it: may grow, never shrink.
# #571 retired the Control Center extension and its test paths.
TRIGGERS = (
    "App/", "Packages/", "Shared/", "Widgets/", "QATour/", "AppTests/", "QuickLogUITests/",
    "Config/", "project.yml", "Package.resolved", ".github/workflows/ci.yml", "scripts/ci_paths.py",
    "scripts/install-xcodegen.sh", "scripts/build-unsigned-device.sh", "scripts/ci-ios.sh", "scripts/require-xcode.sh",
    "scripts/app-group.sh", "scripts/screenshot-sets/",
    "docs/design/pebble-tokens.json",  # CoreAppTests reads the widget sizes.
)
# What the shipped build compiles, bundles or signs: target sources, Info.plist, entitlements, privacy manifests, assets,
# xcconfig, Core, pinned packages, project generation and the archive script. May grow, never shrink.
APP = ("App/", "Widgets/", "Shared/", "Packages/", "Config/", "project.yml", "Package.resolved",
       "scripts/install-xcodegen.sh", "scripts/testflight-upload.sh")
CODE = ("App/", "Widgets/", "Shared/", "Packages/Core/Sources/")  # What screens are drawn from.
PR_FILES_CAP, COMPARE_CAP = 3000, 300
# No picture shows these, nor an app file that imports no UI framework; unit tests cover them. An area's `paths` win: ci.yml
# exports and uploads pictures, so it runs a short area that takes some.
NO_PICTURES = ("AppTests/", "QATour/", "Packages/", "Config/", "project.yml", "Package.resolved", "scripts/ci_paths.py",
               "docs/design/pebble-tokens.json", "App/Info.plist", "App/PrivacyInfo.xcprivacy", "App/*.entitlements")
DRAWS = re.compile(r"(?m)^\s*(?:@\w+\s+)?import\s.*\b(?:SwiftUI|UIKit|WidgetKit)\b")
# The two unit test suites that draw every widget and Live Activity state (5 min) run when one of these changes, else only
# in main's full suite (owner 2026-12-25: changed files only). What draws nothing is exempt; a new file isn't.
LAYOUT = ("Widgets/", "Shared/", "App/Pebble/PebbleTokens.swift", "App/Pebble/PebbleWidget*.swift",
          "App/QuickLogGlyph.swift", "App/Assets.xcassets/", "docs/design/pebble-tokens.json",
          "Packages/Core/Sources/Core/DayLineWindow.swift", "Packages/Core/Sources/Core/DurationText.swift",
          "Packages/Core/Sources/Core/QuickLogWidgetLayout.swift", "Packages/Core/Sources/Core/WidgetSnapshot*.swift",
          "Packages/Core/Sources/Core/WidgetTotals.swift", "Packages/Core/Sources/Core/Summary.swift",
          "Packages/Core/Sources/Core/Timeline*.swift", "Packages/Core/Sources/Core/CareEvent.swift",
          "Packages/Core/Sources/Core/FeedEstimate.swift", "AppTests/WidgetFaceLayout*",
          "AppTests/WidgetTextLayout*", "AppTests/FeedTimerFaceLayout*", "AppTests/WidgetSizes.swift",
          "AppTests/WidgetRaster.swift", ".github/workflows/ci.yml", "scripts/ci-ios.sh")
NO_LAYOUT = ("Widgets/CarePushHandler.swift", "Widgets/CareWidgetProvider.swift", "Widgets/Info.plist",
             "Widgets/*.entitlements", "Shared/LogButtonDefaults.swift", "Shared/WidgetCredentials.swift")
SETS = Path(__file__).resolve().parent / "screenshot-sets"
ROOT = Path(__file__).resolve().parents[1]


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


def changed(base, head):
    """Paths changed base...head, or None when GitHub can't say for sure."""
    [page, *_] = gh(f"compare/{base}...{head}")
    files = page.get("files") or []
    return None if page.get("status") not in ("ahead", "identical") or len(files) >= COMPARE_CAP else names(files)


def registry():
    """{file name: set} from scripts/screenshot-sets/: `area`, `minutes`, `tests`, `paths`, `light` and `dark` names."""
    return {path.name: json.loads(path.read_text(encoding="utf-8")) for path in sorted(SETS.glob("*.json"))}


HUNK = re.compile(r"@@ -\d+(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")
UI_TESTS = "QuickLogUITests/"
TYPE = re.compile(r"\s*(?:@?\w+(?:\([^)]*\))?\s+)*(?:class|extension)\s+(?!func\b|var\b)(\w+)")
MEMBER = re.compile(r"\s*(?:@?\w+(?:\([^)]*\))?\s+)*(?:func|var|let|struct|enum|class|typealias)\s+(\w+)")


def touched(file, lines):
    """The new-file lines before and after each edit of a changed file: an added line is both. None without a patch, or
    with one that is cut short or doesn't fit `lines` (the checkout is the merge with main, the patch the PR's head)."""
    out, new, short = [], 0, 0
    for line in (file.get("patch") or "").splitlines():
        if match := HUNK.match(line):
            new = int(match[2])
            short += int(match[1] or 1) + int(match[3] or 1)
        elif line.startswith("-"):
            out.append((new - 1, new))
            short -= 1
        elif not line.startswith("\\"):
            if lines[new - 1:new] != [line[1:]]:
                return None
            if line.startswith("+"):
                out.append((new, new))
            short -= 1 if line.startswith("+") else 2
            new += 1
    return out if out and not short and file.get("changes", len(out)) == len(out) else None


def source(path):
    try:
        return (ROOT / path).read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError):  # Removed, or not text.
        return ""


def members(lines):
    """{line number: (type, name)} of a UI test file: the function, property or nested type each line belongs to, with the
    lines right above it (attributes, comments). Read from the indentation, which ci-core's `swift format lint` holds."""
    own, kind, outer, inside, current, level, edge, blank = {}, "", 0, 0, None, 0, 0, []
    for number, line in enumerate(lines, 1):
        code = line.lstrip()
        indent = len(line) - len(code)
        if not code:
            blank.append(number)
            continue
        if current and (indent > level or indent == level and code[0] in "{})]"):
            own.update(dict.fromkeys([*blank, number], current))
        elif code.startswith("#"):  # Around whole members: they stand one step further in.
            inside += {"#if": 2, "#endif": -2}.get(code.split()[0], 0)
            current, edge = None, number
        elif kind and indent <= outer:  # The type ends.
            kind, inside, current, edge = "", outer, None, number
        elif not kind and (match := TYPE.match(line)):
            kind, outer, inside, current, edge = match[1], indent, indent + 2, None, number
        elif indent <= inside and (match := MEMBER.match(line)):
            current, level = (kind, match[1]), indent
            above = number
            while above > edge and above not in own and lines[above - 1].strip():
                own[above] = current
                above -= 1
        else:
            current = None
        blank = []
    return own


def edited(file, lines):
    """Names of the members a changed UI test file edits, all of them when its patch can't say. A line in none of them (an
    import, a type's header, a comment) says nothing."""
    own, edits = members(lines), touched(file, lines)
    if edits is None:
        return {name for _, name in own.values()}
    return {own[line][1] for edit in edits for line in edit if line in own}


# A name on its own, or after `self.` or a type, or after anything else (`button.label`). Then whether it is called.
USE = re.compile(r"(?:\b(self|[A-Z]\w*)\.|(\.)|(?<![\w.]))(\w+)(\s*[({])?")


def users():
    """{member name: `<Class>/<test>` ids that reach it}: tests that use it, or use a member that reaches it. A function
    counts where it is called; `x.name` only for the members of other types than the tests' own (#714: `label` and `tap`
    matched every `button.label` and `.tap()`). XCTest calls an override itself, so every test reaches it."""
    uses, functions, others, tests, hooks, found = {}, set(), set(), {}, set(), {}
    files = [source(path).splitlines() for path in sorted((ROOT / UI_TESTS).glob("*.swift"))]
    ours = {"", "self", "Self"}.union(*(own for lines in files for own in members(lines).values()))
    for lines in files:
        for number, (kind, name) in members(lines).items():
            code = re.sub(r"(^|\s)//.*", "", lines[number - 1])
            for owner, dot, word, call in USE.findall(code):
                if owner in ours:  # `XCTWaiter.wait(` isn't our `wait`.
                    uses.setdefault(name, set()).update({(word, bool(dot), bool(call)), (owner, False, False)})
            if re.search(rf"\bfunc {name}\b", code):
                functions.add(name)
            if "override " in code:
                hooks.add(name)
            if not kind.endswith(("Tests", "TestCase")):
                others.add(name)
            if name.startswith("test"):
                tests.setdefault(name, set()).add(f"{kind}/{name}")
    for test, ids in tests.items():
        queue, seen = [test, *hooks], set()
        while queue:
            name = queue.pop()
            if name in uses and name not in seen:
                seen.add(name)
                queue += [word for word, dot, call in uses[name]
                          if (call or word not in functions) and (not dot or word in others)]
                found.setdefault(name, set()).update(ids)
    return found


def plans(number):
    """The published plans a PR builds. The review compares the pictures they name, so the round captures those too."""
    [pull, *_] = gh(f"pulls/{int(number)}")
    links = list(dict.fromkeys(LINKS.findall(pull["body"] or "")))[:3]
    found = []
    for link in links:
        try:
            comments = [c for page in gh(f"issues/{link}/comments?per_page=100") for c in page]
        except (OSError, ValueError, subprocess.SubprocessError) as error:  # The other plans still count.
            print(f"::warning::Plan check of #{link} failed ({type(error).__name__}); its pictures don't count.", file=sys.stderr)
            continue
        found += [c["body"] for c in comments
                  if (c.get("user") or {}).get("id") == BOT_ID and c["body"].startswith("Factory plan (v1)")]
    return "\n".join(found)


# Also in scripts/factory/review.py `screenshot_status`. The last one holds what `remaining` kept.
SHOTS = ("quick-log-screenshots", "quick-log-screenshots-screens", "quick-log-screenshots-earlier")


def since(pull):
    """(files the pull request touches that changed since its last passed round, that run's ID), or None: no round passed.
    ValueError: its version isn't in this one's history. Their patches show that change alone. A file `main` changed too, since that
    version left it, counts: merged in, also when a conflict was resolved by keeping the pull request's, or not yet (CI tests
    the merge with `main`)."""
    from scripts import ci_flow  # Here: it imports this file.

    def compared(base, head):
        [page, *_] = gh(f"compare/{base}...{head}")
        if len(page["files"]) >= COMPARE_CAP:
            raise ValueError("file list cut")
        return page
    head = pull["head"]["sha"]
    for page in gh(f"actions/workflows/ci.yml/runs?event=pull_request&branch={quote(pull['head']['ref'], safe='')}&per_page=100"):
        for run in page["workflow_runs"]:
            # This round, started again. Or an earlier pull request's: GitHub lists the one open on the branch now (#793, #795).
            if str(run["id"]) == os.environ.get("GITHUB_RUN_ID") or run["created_at"] < pull["created_at"]:
                continue
            if any(own["number"] == pull["number"] for own in run["pull_requests"]) and ci_flow.passed(run):
                later = compared(run["head_sha"], head)
                if later["status"] not in ("ahead", "identical"):
                    raise ValueError("history rewritten")
                then, now = (compared("main", side) for side in (run["head_sha"], head))
                own = {*names(then["files"]), *names(now["files"])}
                files = later["files"] + compared(run["head_sha"], "main")["files"]
                return [file for file in files if own.intersection(names([file]))], int(run["id"])
    return None


def shots(run):
    """{picture name: PNG} of a round, with those it kept from the rounds before it. Its own win, then the newest: a round
    started again leaves what its first try uploaded."""
    found = {}
    artifacts = [a for page in gh(f"actions/runs/{run}/artifacts?per_page=100") for a in page["artifacts"]
                 if a["name"] in SHOTS and not a["expired"]]
    for artifact in sorted(artifacts, key=lambda a: (SHOTS.index(a["name"]), -a["id"])):
        path = f"repos/{os.environ['GH_REPO']}/actions/artifacts/{int(artifact['id'])}/zip"
        blob = subprocess.run(["gh", "api", path], check=True, capture_output=True, timeout=300).stdout
        with zipfile.ZipFile(io.BytesIO(blob)) as archive:
            found = {match[1]: archive.read(name) for name in archive.namelist()
                     if (match := re.fullmatch(r"(?:.*/)?([a-z0-9-]+)\.png", name))} | found
    return found


def remaining(touched_areas, changed_areas, plan, have):
    """The areas a round after a passed one still runs, and the pictures it keeps: {name: PNG}. An area runs again when it
    changed, or when `have` lacks a picture it owes: expired, new in its set, or named by a plan that came later."""
    owed = {}
    for own in registry().values():
        for name in own.get("light", []) + own.get("dark", []):
            owed[name] = own["area"]
    owed |= {page: owed[first] for page in pages(plan) if (first := PAGE.sub("-1", page)) in owed}
    run = changed_areas | {area for name, area in owed.items() if area in touched_areas and name not in have}
    run |= {"Widgets"} if "WidgetEditor" in run else set()
    return run, {name: png for name, png in have.items() if owed.get(name, owed.get(PAGE.sub("-1", name), "")) not in run | {""}}


PAGE = re.compile("-[2-8]$")


def pages(plan):
    """Later pages of a long screen that a plan names. The sets require page 1 only, so the export asks for these."""
    return sorted(word for word in set(re.findall(r"[a-z0-9-]+", plan)) if PAGE.search(word))


def areas(files, plan="", sets=None):
    """Areas whose UI tests a PR round runs. No file list: every area."""
    sets = registry() if sets is None else sets
    if files is None:
        return {own["area"] for own in sets.values()}

    def owners(claims):
        return {own["area"] for name, own in sets.items() if claims(name, own)}

    words = set(re.findall(r"[a-z0-9-]+", plan))
    words |= {PAGE.sub("-1", word) for word in words}  # A set names a long screen's page 1.
    found = owners(lambda _, own: words.intersection(own.get("light", []) + own.get("dark", [])))
    pictured, reach, shared = owners(lambda _, own: own.get("light")), None, []
    for file in files:
        for path in names([file]):
            if not touches([path]):
                continue
            text = source(path)
            claimed = owners(lambda name, own: hit(path, own.get("paths", ())) or path == f"scripts/screenshot-sets/{name}")
            if path.startswith(UI_TESTS):  # The area whose tests reach what it edits; Today if none has a picture.
                reach, using = users() if reach is None else reach, set(claimed)
                for name in sorted(edited(file, text.splitlines())):
                    mine = owners(lambda _, own: reach.get(name, set()).intersection(own["tests"]))
                    using |= mine
                    if len(mine) == 1:
                        claimed |= mine
                    elif mine:
                        shared.append(mine & pictured or mine)
                if re.search(r"(?m)^-.*\boverride ", file.get("patch") or ""):  # Gone: XCTest called it in every test.
                    shared.append(pictured)
                    using |= pictured
                draws = not using & pictured
            else:
                draws = not claimed and (DRAWS.search(text) or not (text and path.startswith("App/")))
            found |= claimed
            if draws and not hit(path, NO_PICTURES):
                found.add("Today")
    minutes = {area: sum(own["minutes"] for own in sets.values() if own["area"] == area) for area in set().union(*shared)}
    for using in shared:  # A helper of several areas: one try, in the shortest. Main's full suite runs the others.
        if not using & found:
            found.add(min(using, key=lambda area: (minutes[area], area)))
    return found | ({"Widgets"} if "WidgetEditor" in found else set())  # They warm the simulator for it (#491: red 3/3).


def built(pull):
    """The Mac builder made it: its branch in this repository, opened by the factory App or the owner (ADR 0026)."""
    return (pull["head"]["ref"].startswith("mac-builder/") and author(pull)["id"] == DEFAULT_ID
            and (pull["head"]["repo"] or {}).get("full_name") == pull["base"]["repo"]["full_name"])


def about(files, plan=""):
    """`areas`, only those the change is really about (ADR 0025): a tenth of the changed lines that show on a screen, its own
    test (no helper), set or an icon it shows changed, or the plan names its picture. None: all of them."""
    touched = areas(files, plan)
    if files is None:
        return touched
    shown = [(file["changes"], found) for file in files
             if any(hit(path, CODE) for path in names([file])) and (found := areas([file]))]
    total = sum(lines for lines, _ in shown)
    tests = {name for file in files if file["filename"].startswith(UI_TESTS)
             for name in edited(file, source(file["filename"]).splitlines())}
    whole = ("scripts/screenshot-sets/", "QATour/", "App/Assets.xcassets/")  # A redrawn icon is one or two lines.
    run = areas([file for file in files if file["filename"].startswith(whole)], plan)
    run |= {own["area"] for own in registry().values() if tests.intersection(test.split("/")[-1] for test in own["tests"])}
    run |= {area for area in touched if total and 10 * sum(lines for lines, found in shown if area in found) >= total}
    if "WidgetEditor" in run:  # As in `areas`.
        run.add("Widgets")
    return run or touched


def draws(paths):
    """Whether a round runs the LAYOUT suites. No file list: yes."""
    return paths is None or any(hit(p, LAYOUT) and not hit(p, NO_LAYOUT) for p in paths)


# Minutes: build, first launch and unit tests took 15.5 (median of 8 jobs, 2026-12-26), EveryRound 0.7, the LAYOUT suites
# 5. One Mac up to LIMIT: slow ones took 1.5 times the plan, and ci.yml stops the job at 120. Every area is more (main: two).
EVERY, SETUP, SUITES, LIMIT = "EveryRound", 16.2, 5, 75


def shares(selected, sets=None, setup=SETUP):
    """(ci-ios-test areas, ci-ios-screens areas), each `none` or comma-separated."""
    minutes = {}
    for own in (registry() if sets is None else sets).values():
        if own["area"] in selected and own["area"] != EVERY:
            minutes[own["area"]] = minutes.get(own["area"], 0) + own["minutes"]
    groups = {}  # The editor follows the widget boards. The Lock Screen's stay with them: widgets alone take one Mac.
    for area in minutes:
        groups.setdefault("Widgets" if "Widget" in area else area, []).append(area)

    def length(areas):
        return sum(minutes[area] for area in areas)

    test, screens = [], []
    if setup + length(minutes) <= LIMIT or len(groups) == 1:  # A second Mac can't shorten one group.
        test = list(minutes)
    else:  # The longest first, each to the job with less so far.
        for group in sorted(groups.values(), key=length, reverse=True):
            min(screens, test, key=length).extend(group)
    return ",".join(sorted(test)) or "none", ",".join(sorted(screens)) or "none"


def files_changed():
    files = [f for page in gh(f"pulls/{int(os.environ['PR_NUMBER'])}/files?per_page=100") for f in page]
    return None if len(files) >= PR_FILES_CAP else files


def skip(paths):
    return paths is not None and not touches(paths)


def main(mode):
    if mode != "skip":  # debounce, proof, latest: scripts/ci_flow.py, outside TRIGGERS.
        raise SystemExit(f"unknown mode {mode}")
    try:
        files = files_changed()
    except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError) as error:
        print(f"::warning::ci-ios files check failed ({type(error).__name__}); running ci-ios.", file=sys.stderr)
        files = None
    paths = None if files is None else names(files)
    plan = ""
    if not skip(paths):
        try:
            plan = plans(os.environ["PR_NUMBER"])
        except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError) as error:
            print(f"::warning::Plan check failed ({type(error).__name__}); its pictures don't count.", file=sys.stderr)
    passed, changed_paths, kept, pick = None, paths, {}, areas
    if files is not None and not skip(paths):
        try:
            [pull, *_] = gh(f"pulls/{int(os.environ['PR_NUMBER'])}")
            pick = about if built(pull) else areas
            if pull["head"]["sha"] != os.environ["PR_HEAD"]:  # An old version's run started again: `files` isn't its list.
                files = paths = changed_paths = None
            elif passed := since(pull):
                changed_paths, have = names(passed[0]), shots(passed[1])
        except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError, zipfile.BadZipFile) as error:
            print(f"::warning::Last passed round unknown ({type(error).__name__}); testing all this touches.", file=sys.stderr)
            passed, changed_paths, pick = None, paths, areas
    layout = draws(changed_paths)
    try:
        run = pick(files, plan)
        if passed:
            changed_paths = list(dict.fromkeys(changed_paths))
            app = any(hit(path, APP) for path in changed_paths)  # Core draws the plan's screens too, and no area claims it.
            late = passed[0], plan if app else ""  # Of what changed since: the areas this change or all of it is about.
            run, kept = remaining(run, areas(*late) & (run | pick(*late)), plan, have)
            print(f"Run {passed[1]} passed. Changed since: {', '.join(map(ascii, changed_paths)) or 'nothing'}. Tests: "
                  f"{', '.join(sorted(run)) or 'units'}. Pictures kept: {len(kept)}.", file=sys.stderr)
        test, screens = shares(run, setup=SETUP + SUITES * layout)
    except (KeyError, OSError, TypeError, ValueError) as error:
        print(f"::warning::ci-ios area check failed ({type(error).__name__}); capturing all.", file=sys.stderr)
        test, screens, kept = "", "", {}  # ci-ios.sh then runs half of every area in each job.
    values = {"skip": skip(paths), "test_areas": test, "screens_areas": screens, "planned": ",".join(pages(plan)),
              "layout": layout}
    if kept:
        folder = Path(os.environ["RUNNER_TEMP"], "earlier-shots")
        folder.mkdir(exist_ok=True)
        for name, png in kept.items():
            (folder / f"{name}.png").write_bytes(png)
        values["earlier"] = True
    for key, value in values.items():
        print(f"{key}={value if isinstance(value, str) else 'true' if value else 'false'}")


if __name__ == "__main__":
    main(sys.argv[1])
