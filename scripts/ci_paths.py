"""ci-ios path rule. Owner 2026-12-15: factory/docs-only PRs skip ci-ios. Every doubt runs ci-ios.

skip:  pull_request / merge_group → `skip=true` only when no changed path is in TRIGGERS.
areas: a PR round runs only the UI tests of the areas its paths touch (scripts/screenshot-sets/*.json), light and dark,
       plus EveryRound's one test (owner 2026-12-25: a round took two hours). Pictures its approved plan maps count as
       touched. An edit in the UI tests runs the area whose tests use it; a helper of several areas gets one try, in the
       shortest, and main's full suite runs the rest (owner 2026-12-26: rounds took 83 min). What nobody claims runs
       Today, so a new screen never gets zero pictures. `shares`: one Mac when setup and tests fit LIMIT minutes, else
       two. Main full suite: every area.
tested: merge_group → `skip=true` also when the group's PR head passed its iOS round (ci-ios-test + the ci-ios gate)
       and nothing in TRIGGERS changed from that head to the group commit (owner drain 2026-12-19; owner 2026-12-20:
       merge groups compile only, and that head's test shard compiled the same tree). main push `proof` accepts it.
Waits, holds, `proof` and the TestFlight pick: scripts/ci_flow.py.
Never exits non-zero: a failed job would count as a red CI round.
"""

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
# No picture shows these, nor an app file that imports no UI framework; unit tests cover them. An area's `paths` win.
NO_PICTURES = ("AppTests/", "QATour/", "Packages/", "Config/", "project.yml", "Package.resolved",
               "docs/design/pebble-tokens.json", "App/Info.plist", "App/PrivacyInfo.xcprivacy", "App/*.entitlements")
DRAWS = re.compile(r"(?m)^\s*(?:@\w+\s+)?import\s.*\b(?:SwiftUI|UIKit|WidgetKit)\b")
# #288 the path-gated ci-ios-timer job (25 min, not required): only what iOS itself runs. LiveActivity draws the faces.
TIMER = ("App/FeedTimers.swift", "Shared/FeedTimerAttributes.swift", "App/FeedTimerIntents.swift",
         "Widgets/FeedTimerLiveActivity.swift", "QATour/FeedTimerTour.swift", "scripts/capture-feed-timer.sh",
         "scripts/ocr-lines.swift")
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
    lines right above it (attributes, comments). Read from the indentation, which `swift format lint --strict` holds."""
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
    for path in sorted((ROOT / UI_TESTS).glob("*.swift")):
        lines = source(path).splitlines()
        for number, (kind, name) in members(lines).items():
            code = re.sub(r"(^|\s)//.*", "", lines[number - 1])
            for owner, dot, word, call in USE.findall(code):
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


BOT = 41898282  # github-actions[bot] posts the plans.
# scripts/factory/review.py LINKS: the review reads the same plans.
CLOSES = re.compile(r"(?im)^\s*(?:- )?(?:fix(?:es|ed)?|clos(?:e|es|ed)|resolv(?:e|es|ed)|part of) +#([1-9]\d*)[. \t]*$")


def plans(number):
    """The published plans a PR builds. The review compares the pictures they name, so the round captures those too."""
    [pull, *_] = gh(f"pulls/{int(number)}")
    links = list(dict.fromkeys(CLOSES.findall(pull["body"] or "")))[:3]
    found = []
    for link in links:
        try:
            comments = [c for page in gh(f"issues/{link}/comments?per_page=100") for c in page]
        except (OSError, ValueError, subprocess.SubprocessError) as error:  # The other plans still count.
            print(f"::warning::Plan check of #{link} failed ({type(error).__name__}); its pictures don't count.", file=sys.stderr)
            continue
        found += [c["body"] for c in comments
                  if (c.get("user") or {}).get("id") == BOT and c["body"].startswith("Factory plan (v1)")]
    return "\n".join(found)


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


# Minutes: build, first launch and unit tests take 13, EveryRound 1.3. One Mac up to the owner's 30 (2026-12-25).
EVERY, SETUP, LIMIT = "EveryRound", 14.3, 30


def shares(selected, sets=None):
    """(ci-ios-test areas, ci-ios-screens areas), each `none` or comma-separated."""
    minutes = {}
    for own in (registry() if sets is None else sets).values():
        if own["area"] in selected and own["area"] != EVERY:
            minutes[own["area"]] = minutes.get(own["area"], 0) + own["minutes"]
    groups = {}  # The editor follows the widget boards.
    for area in minutes:
        groups.setdefault("Widgets" if area == "WidgetEditor" else area, []).append(area)

    def length(areas):
        return sum(minutes[area] for area in areas)

    test, screens = [], []
    if SETUP + length(minutes) <= LIMIT or len(groups) == 1:  # A second Mac can't shorten one group.
        test = list(minutes)
    else:  # The longest first, each to the job with less so far.
        for group in sorted(groups.values(), key=length, reverse=True):
            min(screens, test, key=length).extend(group)
    return ",".join(sorted(test)) or "none", ",".join(sorted(screens)) or "none"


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
    plan = ""
    if os.environ.get("EVENT") == "pull_request" and not skip(paths):
        try:
            plan = plans(os.environ["PR_NUMBER"])
        except (KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError) as error:
            print(f"::warning::Plan check failed ({type(error).__name__}); its pictures don't count.", file=sys.stderr)
    try:
        test, screens = shares(areas(files, plan))
    except (KeyError, OSError, TypeError, ValueError) as error:
        print(f"::warning::ci-ios area check failed ({type(error).__name__}); capturing all.", file=sys.stderr)
        test = screens = ""  # ci-ios.sh then runs half of every area in each job.
    values = {"skip": skip(paths), "test_areas": test, "screens_areas": screens, "planned": ",".join(pages(plan)),
              "timer": paths is None or any(p in TIMER for p in paths)}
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
