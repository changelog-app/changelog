from datetime import datetime, timedelta, timezone
import os
from pathlib import Path
import re
import tempfile
import unittest
from unittest.mock import patch

from scripts import ci_flow, ci_paths
from scripts.factory import review
from tests.factory_fixtures import FAILED_SESSION, RESTARTED, SUCCEEDED
from tests.test_assignment_isolation import WORKFLOWS, load_workflow

ROOT = WORKFLOWS.parents[1]


class CiPathsTests(unittest.TestCase):
    def test_triggers_cover_owner_list_every_project_source_and_every_ci_ios_script(self):
        # Owner 2026-12-15: the list may grow, never shrink unnoticed.
        owner = {"App/", "Packages/", "Shared/", "AppTests/", "QuickLogUITests/",
                 "project.yml", "Package.resolved", ".github/workflows/ci.yml"}
        self.assertLessEqual(owner, set(ci_paths.TRIGGERS))
        project = load_workflow(ROOT / "project.yml")
        roots = {package["path"] for package in project["packages"].values() if "path" in package}
        for target in project["targets"].values():
            roots.update(target.get("configFiles", {}).values())
            for source in target.get("sources", []):
                roots.add(source["path"] if isinstance(source, dict) else source)
        for root in roots:
            self.assertTrue(ci_paths.touches([root.rstrip("/") + "/x"]) or ci_paths.touches([root]), root)
        jobs = load_workflow(WORKFLOWS / "ci.yml")["jobs"]
        steps = jobs["ci-ios-test"]["steps"] + jobs["ci-ios-screens"]["steps"] + jobs["build"]["steps"]
        scripts = {m for s in steps for m in re.findall(r"scripts/[\w./-]+", s.get("run", ""))}
        self.assertTrue(scripts)
        self.assertLessEqual(scripts, set(ci_paths.TRIGGERS))

    def test_app_covers_every_shipped_target_input_and_the_testflight_build_scripts(self):
        # Owner #79 comment 7904776029: TestFlight skips only merges that change nothing it ships. May grow, never shrink.
        project = load_workflow(ROOT / "project.yml")
        inputs = {package["path"] for package in project["packages"].values() if "path" in package}
        for target in project["targets"].values():
            if target["type"] not in ("application", "app-extension"):
                continue
            inputs.update(target.get("configFiles", {}).values())
            inputs.update(v for k, v in target["settings"]["base"].items()
                          if k in ("INFOPLIST_FILE", "CODE_SIGN_ENTITLEMENTS"))
            inputs.update(source["path"] if isinstance(source, dict) else source for source in target["sources"])
        self.assertIn("App/Changelog.entitlements", inputs)
        for path in inputs:
            self.assertTrue(ci_paths.hit(path.rstrip("/") + "/x", ci_paths.APP) or ci_paths.hit(path, ci_paths.APP), path)
        steps = load_workflow(WORKFLOWS / "ci.yml")["jobs"]["testflight"]["steps"]
        scripts = {m for s in steps for m in re.findall(r"scripts/[\w./-]+", s.get("run", ""))}
        # require-xcode checks the version; ci_flow picks which commit to build (owner 2026-12-22). Neither ships.
        self.assertEqual(scripts - set(ci_paths.APP), {"scripts/require-xcode.sh", "scripts/ci_flow.py"})

    def test_touches(self):
        for paths, hit in ((["docs/PRODUCT.md", "scripts/factory/admission.py", ".github/workflows/factory-controller.yml"], False),
                           (["App/QuickLogView.swift"], True), (["Packages/Core/Package.resolved"], True),
                           (["Widgets/ChangelogWidget.swift"], True), (["scripts/install-xcodegen.sh"], True),
                           (["scripts/app-group.sh"], True),
                           (["AppX/readme.md"], False), ([], False)):
            with self.subTest(paths=paths):
                self.assertIs(ci_paths.touches(paths), hit)

    def run_mode(self, mode, responses, **env):
        def gh(path):
            for prefix, value in responses.items():
                if path.startswith(prefix):
                    return value(path) if callable(value) else value
            raise ci_paths.subprocess.CalledProcessError(1, ["gh", path])
        with patch.dict(os.environ, {"GH_REPO": "o/r", **env}), patch.object(ci_paths, "gh", gh), \
                patch("builtins.print") as printed:
            (ci_flow if mode in ("debounce", "latest", "proof") else ci_paths).main(mode)
        lines = [c.args[0] for c in printed.call_args_list if "file" not in c.kwargs]
        return lines[0] if len(lines) == 1 else lines

    def test_skip_only_when_no_trigger_path_changed_and_fails_closed(self):
        docs = [[{"filename": "docs/a.md"}, {"filename": "scripts/factory/x.py"}]]
        renamed = [[{"filename": "docs/a.md", "previous_filename": "App/a.swift"}]]
        pr = {"EVENT": "pull_request", "PR_NUMBER": "7"}
        skip = lambda responses, **env: self.run_mode("skip", responses, **env)[0]  # noqa: E731
        self.assertEqual(skip({"pulls/7/files": docs}, **pr), "skip=true")
        self.assertEqual(skip({"pulls/7/files": renamed}, **pr), "skip=false")
        self.assertEqual(skip({"pulls/7/files": [[{"filename": "docs/a.md"}] * 3000]}, **pr), "skip=false")
        # Owner 2026-12-18 Mac budget: supabase-only PRs skip Mac like docs/factory-only; Core-only still runs.
        self.assertEqual(skip({"pulls/7/files": [[{"filename": "supabase/migrations/1.sql"}, {"filename": "docs/a.md"}]]}, **pr),
                         "skip=true")
        self.assertEqual(skip({"pulls/7/files": [[{"filename": "Packages/Core/Sources/Core/Feed.swift"}]]}, **pr), "skip=false")
        group = {"EVENT": "merge_group", "BASE_SHA": "b" * 40, "HEAD_SHA": "c" * 40}
        compare = f"compare/{'b' * 40}...{'c' * 40}"
        self.assertEqual(skip({compare: [{"status": "ahead", "files": docs[0]}]}, **group), "skip=true")
        self.assertEqual(skip({compare: [{"status": "ahead", "files": docs[0] * 150}]}, **group), "skip=false")
        self.assertEqual(skip({compare: [{"status": "diverged", "files": docs[0]}]}, **group), "skip=false")
        test, screens = ci_paths.shares(ci_paths.areas(None))
        self.assertEqual(self.run_mode("skip", {}, **pr),  # API error: every area, as on main.
                         ["skip=false", f"test_areas={test}", f"screens_areas={screens}", "planned=", "timer=true"])
        self.assertEqual({*test.split(","), *screens.split(",")}, ci_paths.areas(None) - {ci_paths.EVERY})

    @staticmethod
    def changed(*paths, **more):
        return [{"filename": path, **more} for path in paths]

    def test_a_round_runs_only_the_areas_its_paths_touch(self):
        # Owner 2026-12-25: 46 of 47 app PRs ran every area, two hours each.
        for paths, areas in (
                (["App/ErasePhoneButton.swift"], {"Settings"}), (["App/AccountScreen.swift"], {"Account"}),
                (["App/BackupMessages.swift"], {"BackupExport", "BackupRestore"}),
                (["App/JournalSyncFeedback.swift"], {"OfflineSync"}), (["App/EstimateBox.swift"], {"Estimates", "Today"}),
                (["App/NewerEntriesNotice.swift", "App/EntryEditor.swift"], {"Timeline"}),
                # A screen runs in every area that takes a picture of it (review of #748).
                (["App/TimelineScreen.swift"], {"DayLine", "FailedSave", "OfflineSync", "Practice", "Timeline"}),
                (["App/CaregiversScreen.swift"], {"OfflineSync", "SharingHealth", "SharingSetup", "Timeline"}),
                (["App/SettingsView.swift"], {"Account", "Estimates", "OfflineSync", "Settings", "SharingHealth", "SharingSetup"}),
                (["App/RadialNew.swift"], {"Radial"}),
                (["App/QuickLogView.swift"], {"Account", "Estimates", "FailedSave", "LogSheets", "OfflineSync", "Practice",
                                                 "Settings", "Timers", "Today"}),
                (["App/Assets.xcassets/glyph-mixed.imageset/glyph-mixed.svg"], {"LogSheets", "Today", "Widgets"}),
                # Sync, services, Core and tests: no picture shows them.
                (["App/SyncClient.swift", "App/Sync/SyncEventRecord.swift", "Packages/Core/Sources/Core/Journal.swift",
                  "AppTests/SettingsTests.swift", "QATour/PumpTour.swift", "project.yml", "docs/a.md",
                  "docs/design/pebble-tokens.json"], set()),
                (["Widgets/CareTotalsStrip.swift"], {"Widgets"}), (["App/QANewBoard.swift"], {"Widgets"}),
                (["Packages/Core/Sources/Core/NewWidgetLayout.swift"], {"Widgets"}),
                (["Widgets/QuickLogWidget.swift"], {"Widgets", "WidgetEditor"}),
                (["Widgets/FeedTimerLiveActivity.swift"], {"LiveActivity", "Widgets"}),
                (["App/QAHooks.swift"], {"LiveActivity", "Widgets"}),  # It draws their boards.
                # Nobody claims these: a new screen, a removed file, the runner itself.
                (["App/New.swift"], {"Today"}), (["App/Gone.swift"], {"Today"}), (["scripts/ci-ios.sh"], {"Today"}),
                (["scripts/screenshot-sets/estimate.json"], {"Estimates"})):
            with self.subTest(paths=paths):
                self.assertEqual(ci_paths.areas(self.changed(*paths)), areas)
        self.assertEqual(ci_paths.areas([{"filename": "docs/a.md", "previous_filename": "App/DayLine.swift"}]), {"DayLine"})
        # Whatever the widget target compiles shows on a widget or a Live Activity.
        for own in load_workflow(ROOT / "project.yml")["targets"]["ChangelogWidgets"]["sources"]:
            path = own["path"] if isinstance(own, dict) else own
            path += "" if path.endswith(".swift") else "/x"
            self.assertTrue(ci_paths.areas(self.changed(path)) & {"Widgets", "LiveActivity"}, path)
        # A plan's mapped pictures are captured whatever the paths say.
        plan = '"design_shots": {"docs/design/mockups/flat/app.png": "quick-log-light-idle", "x.png": "not-a-capture"}'
        self.assertEqual(ci_paths.areas(self.changed("App/ErasePhoneButton.swift"), plan), {"Settings", "Timers"})
        self.assertEqual(ci_paths.areas([], "`timeline-dark-2` `save-failed-today-light-ax5-2`"), {"FailedSave", "Timeline"})
        self.assertEqual(ci_paths.areas([], "`widget-quick-log-edit-dark`"), {"WidgetEditor", "Widgets"})

    def test_interrupted_erase_routes_to_settings_pair(self):
        self.assertEqual(ci_paths.areas(self.changed("App/PhoneErase.swift")), {"Settings"})
        for palette in ("light", "dark"):
            with self.subTest(palette=palette):
                self.assertEqual(ci_paths.areas([], f"`settings-erase-interrupted-{palette}`"), {"Settings"})

    @staticmethod
    def edit(text, *lines, **more):
        """A patch that rewrites these lines, as GitHub sends it for a file that now reads `text`."""
        rows = text.splitlines()
        return {"patch": "\n".join(f"@@ -{n},1 +{n},1 @@\n-old\n+{rows[n - 1]}" for n in lines), "changes": 2 * len(lines), **more}

    def test_a_ui_test_edit_runs_the_areas_that_reach_it_and_never_zero_pictures(self):
        shared, text = "QuickLogUITests/Shared.swift", """import XCTest

extension QuickLogScreenshotTests {
  static let wait = 10

  @MainActor
  func testDayLineDark() throws {
    seed(
      "x")
  }
  @available(iOS, deprecated: 28.0, message: "Use the new one (soon)")  // Why.
  func testBottleSheetHidesWhileInactive() throws {
    only()
  }  // A note.

  func seed(
    _ name: String
  ) {
    app(Self.wait, \"\"\"
      a

      b
      \"\"\")
  }

  #if os(iOS)
    func guarded() {
      #if DEBUG
        a()
      #endif
    }
  #endif

  private final class Box {
    let id = guarded("https://a.b", app.home())
  }

  @MainActor internal func testTimersLight() throws { try seed("{", Box()) }

  func only() {}

  override func setUp() {}
}

extension XCUIApplication {
  func home() {}
}
"""
        rows = text.splitlines()
        at = lambda code: next(n for n, row in enumerate(rows, 1) if code in row)  # noqa: E731
        with tempfile.TemporaryDirectory() as directory, patch.object(ci_paths, "ROOT", Path(directory)):
            for name, content in (("App/New.swift", "import Core\nimport SwiftUI\n"), ("App/NewClient.swift", "import Core\n"),
                                  (shared, text)):
                (Path(directory) / name).parent.mkdir(exist_ok=True)
                (Path(directory) / name).write_text(content)
            areas = lambda **more: ci_paths.areas(self.changed(shared, **more))  # noqa: E731
            self.assertEqual(ci_paths.areas(self.changed("App/New.swift")), {"Today"})
            self.assertEqual(ci_paths.areas(self.changed("App/NewClient.swift")), set())
            # Its own test; a helper's area, through another helper too, the shortest of several; Today without a picture. A
            # line of no function, property or type says nothing.
            both, every, today = {"DayLine"}, {"DayLine", "MainOnly", "Timers"}, {"Today"}
            for code, found in (('"x")', {"DayLine"}), ("only()", {"MainOnly", "Today"}), ("static let wait", both),
                                ("_ name: String", both), ("app(Self.wait", both), ("      b", both), ("a()", {"Timers"}),
                                ("let id", {"Timers"}), ("func only", {"MainOnly", "Today"}), ("import XCTest", today),
                                ("extension", today), ("setUp", both), ("func home", {"Timers"})):
                with self.subTest(code=code):
                    self.assertEqual(areas(**self.edit(text, at(code))), found)
            self.assertEqual(areas(**self.edit(text, at('"x")'), at("only()"))), {"DayLine", "MainOnly"})
            # A chosen area that uses the shared helper is its try.
            self.assertEqual(areas(**self.edit(text, at("a()"), at("_ name: String"))), {"Timers"})
            # Only added or only removed lines: an attribute, a blank line in a string, a line between two functions.
            def one(sign, line):
                kept = [f" {rows[n - 1]}" for n in (line - 1, line) if n != line or sign == "-"]
                lines = [kept[0], f"{sign}{rows[line - 1]}", *kept[1:]]
                return {"patch": "\n".join([f"@@ -1,{len(lines) - (sign == '+')} +{line - 1},{len(lines) - (sign == '-')} @@", *lines]),
                        "changes": 1}
            self.assertEqual(areas(**one("+", at("@available"))), {"MainOnly", "Today"})
            self.assertEqual(areas(**one("+", at("      b") - 1)), both)
            self.assertEqual(areas(**one("-", at("@available"))), {"DayLine", "MainOnly"})
            gone = {"patch": "@@ -3,2 +3,1 @@\n-  override func tearDown() {}\n extension QuickLogScreenshotTests {", "changes": 1}
            self.assertEqual(len(areas(**gone)), 1)
            # No patch, one cut short in its changes or its context, or main moved the lines: everything in the file.
            fits = self.edit(text, at('"x")'))
            for more in ({}, {**fits, "changes": 9}, {**fits, "patch": fits["patch"].replace("-9,1 +9,1", "-9,2 +9,2")},
                         self.edit("\n" + text, at('"x")') + 1)):
                self.assertEqual(areas(**more), every)

    def test_every_line_of_the_ui_tests_runs_pictures(self):
        sets = ci_paths.registry().values()
        pictures, reach = {own["area"] for own in sets if own.get("light")}, ci_paths.users()
        with patch.object(ci_paths, "users", lambda: reach):
            for file in sorted((ROOT / "QuickLogUITests").glob("*.swift")):
                path, text = f"QuickLogUITests/{file.name}", file.read_text(encoding="utf-8")
                for line in range(1, len(text.splitlines()) + 1):
                    self.assertTrue(ci_paths.areas(self.changed(path, **self.edit(text, line))) & pictures, (path, line))
        # Owner 2026-12-26: a helper of several areas runs one of them, a helper of one area only that one.
        for name, code, areas in (("CaregiverScreens", "func openCaregivers", {"OfflineSync", "SharingHealth", "SharingSetup"}),
                                  ("LogSheetEvidence", "func revealLogSheetControl", {"FailedSave", "LogSheets"}),
                                  ("SyntheticJournal", "func launchOnFreshSimulator", pictures),
                                  ("EvidenceTestCase", "override func record", pictures),
                                  ("ConcurrentTimerScreens", "func captureFailedSave", {"FailedSave"}),
                                  # #714: every `button.label` and `.tap()` counted as a use, so all 22 areas ran.
                                  ("HomeWidgetEvidence", "func label", {"WidgetEditor", "Widgets"}),
                                  ("HomeWidgetEvidence", "func tap(", {"WidgetEditor", "Widgets"})):
            path = f"QuickLogUITests/{name}.swift"
            text = (ROOT / path).read_text(encoding="utf-8")
            line = next(n for n, row in enumerate(text.splitlines(), 1) if code in row)
            found = ci_paths.areas(self.changed(path, **self.edit(text, line)))
            self.assertLessEqual(found, areas, code)
            self.assertEqual(len(found - {"WidgetEditor"}), 1, code)  # The editor brings the boards.

    def test_one_mac_until_the_selected_minutes_pass_thirty(self):
        sets = {n: {"area": n, "minutes": m} for n, m in (("A", 9), ("B", 6), ("C", 5), ("D", 1), (ci_paths.EVERY, 1.3))}
        self.assertEqual(ci_paths.shares({"A", "B"}, sets), ("A,B", "none"))  # 29.3
        self.assertEqual(ci_paths.shares({"A", "B", "D"}, sets), ("B,D", "A"))  # 30.3
        self.assertEqual(ci_paths.shares({"A", "B", "C", "D", ci_paths.EVERY}, sets), ("B,C", "A,D"))
        self.assertEqual(ci_paths.shares(set(), sets), ("none", "none"))
        # The editor stays with the widget boards, which warm its simulator, and takes no second Mac without other areas.
        sets = {n: {"area": n, "minutes": m} for n, m in (("Widgets", 9), ("WidgetEditor", 8), ("A", 6), ("B", 5))}
        self.assertEqual(ci_paths.shares({"Widgets", "WidgetEditor"}, sets), ("WidgetEditor,Widgets", "none"))
        self.assertEqual(ci_paths.shares(set(sets), sets), ("A,B", "WidgetEditor,Widgets"))
        for paths in (["App/QuickLogStore.swift"], ["App/ErasePhoneButton.swift"], ["Widgets/CareTotalsStrip.swift"],
                      ["Widgets/QuickLogWidget.swift"]):
            self.assertEqual(ci_paths.shares(ci_paths.areas(self.changed(*paths)))[1], "none", paths)

    def test_a_round_reads_its_paths_and_the_plan_it_builds(self):
        pr = {"EVENT": "pull_request", "PR_NUMBER": "7"}
        # The review also reads a line with text after the number; this copy waits for a PR that runs iPhone jobs anyway.
        lines = "- Fixes #5\nPart of #6.\nclose #7 \nIt fixes #8\nresolved #9\n"
        self.assertEqual(ci_paths.CLOSES.findall(lines), review.LINKS.findall(lines))
        bot = {"id": ci_paths.BOT}  # Anyone can comment on an issue; only the factory's plan counts.
        files = {"pulls/7/files": [self.changed("App/ErasePhoneButton.swift")], "pulls/7": [{"body": "- Fixes #5\n- Fixes #6\n"}],
                 "issues/5/comments": [[{"user": bot, "body": "timers"}, {"user": None, "body": "Factory plan (v1)"},
                                        {"user": {"id": 1}, "body": "Factory plan (v1)\n`radial-pump-large-light`"},
                                        {"user": bot, "body": "Factory plan (v1)\n`growth-dark-1` `timeline-dark-2`"}]]}
        self.assertEqual(self.run_mode("skip", files, **pr),
                         ["skip=false", "test_areas=Settings", "screens_areas=Timeline", "planned=timeline-dark-2", "timer=false"])
        with patch.object(ci_paths, "registry", side_effect=ValueError):  # Each job then runs its half of everything.
            self.assertEqual(self.run_mode("skip", files, **pr),
                             ["skip=false", "test_areas=", "screens_areas=", "planned=timeline-dark-2", "timer=false"])
        del files["issues/5/comments"]  # No answer (nor from #6 above): the paths alone.
        self.assertEqual(self.run_mode("skip", files, **pr),
                         ["skip=false", "test_areas=Settings", "screens_areas=none", "planned=", "timer=false"])
        files = {"pulls/7/files": [self.changed("QATour/FeedTimerTour.swift")]}
        self.assertEqual(self.run_mode("skip", files, **pr),
                         ["skip=false", "test_areas=none", "screens_areas=none", "planned=", "timer=true"])

    def test_every_ui_test_has_one_area_and_every_area_shows_light_and_dark(self):
        sets, names, tests, shown = ci_paths.registry(), [], [], {}
        for file, own in sets.items():
            with self.subTest(file=file):
                self.assertLessEqual({"area", "minutes", "tests"}, set(own))
                self.assertLessEqual(set(own), {"area", "minutes", "tests", "paths", "light", "dark"})
                self.assertGreater(own["minutes"], 0)
                keys = shown.setdefault(own["area"], set())
                keys.update(key for key, value in own.items() if value)
                if own.get("light") or own.get("dark"):  # The export: which test must have taken each picture.
                    first, last = own["tests"][0], own["tests"][-1]
                    pair = [first, last] == own["tests"] and first.endswith("Light") and last == first[:-5] + "Dark"
                    self.assertTrue(own["tests"] == [first] or pair, f"{file}: a set with pictures names the one test that takes "
                                    "them, or its Light and Dark pair. Give another test its own file with the same `area`.")
                for claim in own.get("paths", ()):
                    self.assertTrue(any(ROOT.glob(claim.rstrip("/"))), claim)
            names += own.get("light", []) + own.get("dark", [])
            tests += own["tests"]
        for area, keys in shown.items():
            if area not in (ci_paths.EVERY, "MainOnly"):
                self.assertLessEqual({"light", "dark", "paths"}, keys, area)
        self.assertEqual(len(names), len(set(names)))
        for name in names:
            self.assertRegex(name, r"^[a-z0-9]+(-[a-z0-9]+)*$")
        written = []
        for path in sorted((ROOT / "QuickLogUITests").glob("*.swift")):
            text = path.read_text(encoding="utf-8")
            here = {f"{kind}/{name}" for kind, name in ci_paths.members(text.splitlines()).values() if name.startswith("test")}
            self.assertEqual(len(re.findall(r"\bfunc\s+`?test", text)), len(here), path)
            written += here
        # A test no set lists would never run.
        self.assertEqual(sorted(t for t in tests if not t.startswith("QATour/")), sorted(written))

    def test_main_push_proof_accepts_a_skipped_group_only_without_trigger_changes_since_last_tested_main(self):
        sha, tested = "c" * 40, "a" * 40
        def jobs(conclusion):
            return [{"jobs": [{"name": "ci-ios", "conclusion": conclusion}]}]
        def runs(path):
            if "event=merge_group&head_sha" in path:
                return [{"workflow_runs": [{"id": 1, "head_sha": sha}]}]
            return [{"workflow_runs": [{"id": 2, "head_sha": "d" * 40}, {"id": 3, "head_sha": tested}]}]
        def responses(group, files):
            return {"actions/workflows/ci.yml/runs": runs, "actions/runs/1/": jobs(group), "actions/runs/2/": jobs("failure"),
                    "actions/runs/3/": jobs("success"), f"compare/{tested}...{sha}": [{"status": "ahead", "files": files}]}
        env = {"HEAD_SHA": sha}
        tested = lambda group, files: self.run_mode("proof", responses(group, files), **env)[0]  # noqa: E731
        self.assertEqual(tested("success", []), "tested=true")
        self.assertEqual(tested("skipped", [{"filename": "docs/a.md"}]), "tested=true")
        self.assertEqual(tested("skipped", [{"filename": "App/a.swift"}]), "tested=false")
        self.assertEqual(tested("failure", []), "tested=false")

    def test_merge_group_skips_mac_when_its_pr_head_passed_both_shards_and_no_trigger_changed_since(self):
        # Owner drain 2026-12-19: 19 groups 12-18/19 cost ~12 Mac-min each; about half only repeated a passed suite.
        base, head, group = "b" * 40, "a" * 40, "c" * 40
        def responses(delta, shards, parents=(base, head)):
            def runs(path):
                if "event=pull_request&head_sha" in path:
                    return [{"workflow_runs": [{"id": 4, "head_sha": head}]}]
                if "event=merge_group&head_sha" in path:
                    return [{"workflow_runs": [{"id": 1, "head_sha": group}]}]
                return [{"workflow_runs": []}]
            return {f"compare/{base}...{group}": [{"status": "ahead", "files": [{"filename": "App/a.swift"}]}],
                    f"commits/{group}": [{"parents": [{"sha": p} for p in parents]}],
                    f"compare/{head}...{group}": [{"status": "ahead", "files": [{"filename": f} for f in delta]}],
                    "actions/workflows/ci.yml/runs": runs,
                    "actions/runs/1/": [{"jobs": [{"name": "ci-ios", "conclusion": "skipped"}]}],
                    "actions/runs/4/": [{"jobs": [{"name": n, "conclusion": c} for n, c in shards.items()]}]}
        green = {"ci-ios-test": "success", "ci-ios-screens": "success", "ci-ios": "success"}
        env = {"EVENT": "merge_group", "BASE_SHA": base, "HEAD_SHA": group}
        skip = lambda *a, **k: self.run_mode("skip", responses(*a, **k), **env)[0]  # noqa: E731
        self.assertEqual(skip(["docs/a.md", "scripts/factory/x.py"], green), "skip=true")
        self.assertEqual(skip([], green), "skip=true")  # Tree equals the tested head.
        self.assertEqual(skip(["App/b.swift"], green), "skip=false")  # main moved app code since.
        # Owner 2026-12-20: merge groups compile only; the head's test shard compiled the tree (screens skip by design).
        self.assertEqual(skip([], green | {"ci-ios-screens": "skipped"}), "skip=true")
        self.assertEqual(skip([], green | {"ci-ios": "failure"}), "skip=false")
        self.assertEqual(skip([], green | {"ci-ios-test": "failure"}), "skip=false")
        self.assertEqual(skip([], green, parents=(base,)), "skip=false")
        # Main push of that group: proof accepts it, so the skip does not move the Mac run to main.
        self.assertEqual(self.run_mode("proof", responses([], green), HEAD_SHA=group)[0], "tested=true")
        self.assertEqual(self.run_mode("proof", responses(["App/b.swift"], green), HEAD_SHA=group)[0], "tested=false")

    def test_main_push_uploads_only_when_it_changed_the_shipped_app_and_on_any_doubt(self):
        # Owner #79 comment 7904776029: docs and factory merges ship the same binary; never guess, upload when unsure.
        before, sha = "b" * 40, "c" * 40
        def app(files, status="ahead", **env):
            responses = {f"compare/{before}...{sha}": [{"status": status, "files": files}]}
            return self.run_mode("proof", responses, HEAD_SHA=sha, **({"BEFORE_SHA": before} | env))[1]
        factory = [{"filename": f} for f in ("docs/ARCHITECTURE.md", ".github/workflows/ci.yml", "scripts/ci-ios.sh",
                                              "scripts/factory/admission.py", "QuickLogUITests/SyntheticJournal.swift",
                                              "AppTests/QuickLogStoreTests.swift", "QATour/steps/today.json")]
        self.assertEqual(app(factory), "app=false")
        for path in ("App/Info.plist", "App/Assets.xcassets/AppIcon.appiconset/Contents.json",
                     "Widgets/ChangelogWidgets.entitlements", "Shared/MinuteText.swift",
                     "Packages/Core/Sources/Core/Journal.swift", "Config/Base.xcconfig", "project.yml",
                     "Changelog.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
                     "scripts/testflight-upload.sh"):
            with self.subTest(path=path):
                self.assertEqual(app([*factory, {"filename": path}]), "app=true")
        self.assertEqual(app([{"filename": "docs/a.md", "previous_filename": "App/a.swift"}]), "app=true")
        self.assertEqual(app(factory, status="diverged"), "app=true")
        self.assertEqual(app([{"filename": f"docs/{n}.md"} for n in range(ci_paths.COMPARE_CAP)]), "app=true")
        for unsure in ("0" * 40, "", "HEAD~1"):
            with self.subTest(before=unsure):
                self.assertEqual(app(factory, BEFORE_SHA=unsure), "app=true")
        self.assertEqual(self.run_mode("proof", {}, HEAD_SHA=sha, BEFORE_SHA=before)[1], "app=true")  # API error.

    def test_testflight_builds_the_newest_tested_app_commit_and_skips_only_when_it_is_uploaded(self):
        # Owner 2026-12-22: "by the time we get [a Mac], we should just upload the latest change we have".
        own, app, docs, untested, side, old = "a" * 40, "b" * 40, "e" * 40, "c" * 40, "f" * 40, "9" * 40
        def push(n, sha):
            return {"id": n, "run_number": n, "head_sha": sha, "event": "push", "head_branch": "main"}
        def uploaded(sha, conclusion="success"):
            return [{"jobs": [{"name": "testflight", "steps": [
                {"name": "Archive, cloud-sign and upload to TestFlight", "conclusion": conclusion},
                {"name": ci_flow.UPLOADED + sha, "conclusion": conclusion}]}]}]
        def responses(group="success", records=None):
            records = records or {}
            found = {f"compare/{own}...main": [{"status": "ahead", "commits": [{"sha": s} for s in (app, side, docs, untested)]}],
                     "actions/workflows/ci.yml/runs?event=push&branch=main": [{"workflow_runs": [
                         push(13, untested), push(12, docs), push(11, app), push(10, own), push(9, old)]}]}
            for sha, run, conclusion in ((untested, 23, "failure"), (docs, 22, "success"), (app, 21, group)):
                found[f"actions/workflows/ci.yml/runs?event=merge_group&head_sha={sha}"] = [{"workflow_runs": [
                    {"id": run, "head_sha": sha}]}]
                found[f"actions/runs/{run}/jobs"] = [{"jobs": [{"name": "ci-ios", "conclusion": conclusion}]}]
            # Each push's base is the next older main push run's head: own → app, then app → docs (separate push).
            found[f"compare/{own}...{app}"] = [{"status": "ahead", "files": [{"filename": "App/a.swift"}]}]
            found[f"compare/{app}...{docs}"] = [{"status": "ahead", "files": [{"filename": "docs/a.md"}]}]
            for n in (13, 12, 11, 10, 9):
                found[f"actions/runs/{n}/jobs"] = records.get(n, [{"jobs": [{"name": "proof", "steps": []}]}])
            return found
        latest = lambda **k: self.run_mode("latest", responses(**k), HEAD_SHA=own)  # noqa: E731
        self.assertEqual(latest(), [f"sha={app}", "built="])  # Past the docs push and the untested one.
        self.assertEqual(latest(records={9: uploaded(app)}), [f"sha={app}", "built=9"])  # Superseded: skip green.
        self.assertEqual(latest(records={9: uploaded(app, "failure")}), [f"sha={app}", "built="])
        self.assertEqual(latest(records={9: uploaded(own)}), [f"sha={app}", "built="])  # Older upload: newer app wins.
        self.assertEqual(latest(group="failure"), [f"sha={own}", "built="])  # Nothing newer passed the gate.
        self.assertEqual(latest(group="failure", records={12: uploaded(own)}), [f"sha={own}", "built=12"])
        self.assertEqual(self.run_mode("latest", {}, HEAD_SHA=own), [f"sha={own}", "built="])  # Doubt: upload own.

        # Coordinator 2026-12-23, push 94ff826d..93d1b414: an app merge (`mid`) under a docs merge in one push. Its
        # first-parent delta is docs only; its whole push ships the app, so its own job runs and the older job's pick.
        mid, bundled = "4" * 40, "5" * 40
        def bundle(records=None, previous=True):
            records = records or {}
            found = {f"compare/{own}...main": [{"status": "ahead", "commits": [{"sha": mid}, {"sha": bundled}]}],
                     f"compare/{bundled}...main": [{"status": "identical", "commits": []}],
                     "actions/workflows/ci.yml/runs?event=push&branch=main": [{"workflow_runs": [
                         push(15, bundled), *([push(10, own)] if previous else [])]}],
                     f"actions/workflows/ci.yml/runs?event=merge_group&head_sha={bundled}": [{"workflow_runs": [
                         {"id": 25, "head_sha": bundled}]}],
                     "actions/runs/25/jobs": [{"jobs": [{"name": "ci-ios", "conclusion": "success"}]}],
                     f"commits/{bundled}": [{"parents": [{"sha": mid}]}],
                     f"compare/{mid}...{bundled}": [{"status": "ahead", "files": [{"filename": "docs/a.md"}]}],
                     f"compare/{own}...{bundled}": [{"status": "ahead", "files": [
                         {"filename": "scripts/testflight-upload.sh"}, {"filename": "docs/a.md"}]}]}
            for n in (15, 10):
                found[f"actions/runs/{n}/jobs"] = records.get(n, [{"jobs": [{"name": "proof", "steps": []}]}])
            return found
        self.assertEqual(self.run_mode("latest", bundle(), HEAD_SHA=own), [f"sha={bundled}", "built="])
        self.assertEqual(self.run_mode("latest", bundle({10: uploaded(bundled)}), HEAD_SHA=bundled),
                         [f"sha={bundled}", "built=10"])  # The bundled push's own job: superseded, no duplicate.
        self.assertEqual(self.run_mode("latest", bundle(previous=False), HEAD_SHA=own),
                         [f"sha={bundled}", "built="])  # No older run to bound the push: doubt counts as APP.


class DebounceTests(unittest.TestCase):
    """Retro 2026-12-17: superseded PR pushes cost 878 Mac-min in 2 days; shards wait on the cheap paths job."""

    def event(self, kind, app=ci_flow.COPILOT_APP):
        return {"event": kind, "performed_via_github_app": {"id": app}}

    def run_debounce(self, timelines):
        clock, sleeps = [0.0], []
        def sleep(seconds):
            sleeps.append(seconds)
            clock[0] += seconds
        pages = iter(timelines)
        def gh(path):
            if path.startswith("actions/workflows/ci.yml/runs?status="):
                return [{"workflow_runs": []}]  # No merge group waits for a Mac.
            self.assertEqual(path, "issues/7/timeline?per_page=100")
            page = next(pages)
            if isinstance(page, Exception):
                raise page
            return [page]
        with patch.dict(os.environ, PR_NUMBER="7", GITHUB_RUN_ID=""), patch.object(ci_paths, "gh", gh):
            ci_flow.debounce(sleep, lambda: clock[0])
        return sleeps

    def test_waits_quiet_then_while_copilot_works_capped_and_fails_open(self):
        started, finished = self.event("copilot_work_started"), self.event("copilot_work_finished")
        self.assertTrue(ci_flow.working([started]))
        self.assertFalse(ci_flow.working([started, finished]))
        self.assertFalse(ci_flow.working([self.event("copilot_work_started", app=1)]))
        self.assertFalse(ci_flow.working(FAILED_SESSION))
        self.assertTrue(ci_flow.working([*FAILED_SESSION, RESTARTED]))
        self.assertTrue(ci_flow.working([*FAILED_SESSION, RESTARTED, SUCCEEDED | {"event": "copilot_work_finished_x"}]))
        self.assertFalse(ci_flow.working([*FAILED_SESSION, RESTARTED, SUCCEEDED]))
        self.assertEqual(self.run_debounce([[]]), [240])  # Human PR or finished session: quiet window only.
        self.assertEqual(self.run_debounce([[started], [started], [started, finished]]), [240, 30, 30])
        self.assertEqual(sum(self.run_debounce([[started]] * 500)), ci_flow.SESSION_CAP)  # Never past the cap.
        self.assertEqual(self.run_debounce([ValueError("api")]), [240])  # Doubt: start ci-ios.
        job = load_workflow(WORKFLOWS / "ci.yml")["jobs"]["paths"]
        step = job["steps"][-1]
        self.assertEqual(step["run"], "python3 -I scripts/ci_flow.py debounce")
        self.assertEqual(step["if"], "github.event_name == 'pull_request' && steps.paths.outputs.skip != 'true'")
        self.assertEqual(step["id"], "debounce")
        self.assertGreater(job["timeout-minutes"] * 60, ci_flow.QUIET + ci_flow.SESSION_CAP + ci_flow.CORE_CAP
                           + ci_flow.HOLD_CAP + ci_flow.MERGE_FIRST_CAP + 60)

    def test_pr_shards_let_a_queued_merge_group_take_the_next_mac(self):
        # Coordinator 2026-12-21 (Mac queue): merge groups waited p90 16 min while PR shards held 4.4 of 5 Macs.
        def get(jobs):
            def page(path):
                if "runs?status=in_progress" in path:
                    return {"workflow_runs": [{"id": 8, "event": "pull_request"}, {"id": 9, "event": "merge_group"}]}
                if "runs?status=queued" in path:
                    return {"workflow_runs": []}
                return {"jobs": jobs[path.split("/")[2]]}
            return page
        queued = {"8": [{"name": "ci-ios-test", "status": "queued"}],
                  "9": [{"name": "ci-ios-test", "status": "queued"}, {"name": "paths", "status": "completed"}]}
        self.assertTrue(ci_flow.mac_waiting(get(queued), ("merge_group",)))
        started = queued | {"9": [{"name": "ci-ios-test", "status": "in_progress"}]}
        self.assertFalse(ci_flow.mac_waiting(get(started), ("merge_group",)))  # A PR shard queued doesn't count.
        self.assertTrue(ci_flow.mac_waiting(get(started), ("pull_request", "merge_group")))
        other = {"8": [{"name": "testflight", "status": "queued"}], "9": []}
        self.assertFalse(ci_flow.mac_waiting(get(other), ("pull_request", "merge_group")))
        def run(states):
            clock, sleeps, states, state = [0.0], [], iter(states), ["started"]
            def sleep(seconds):
                sleeps.append(seconds)
                clock[0] += seconds
            def gh(path):
                if "runs?status=queued" in path:  # Each poll starts here.
                    state[0] = next(states, "started")
                if isinstance(state[0], Exception):
                    raise state[0]
                return [get(queued if state[0] == "queued" else started)(path)]
            with patch.object(ci_paths, "gh", gh):
                ci_flow.merge_first(sleep, lambda: clock[0])
            return sleeps
        self.assertEqual(run(["queued", "queued", "started"]), [ci_flow.POLL, ci_flow.POLL])
        self.assertEqual(sum(run(["queued"] * 10_000)), ci_flow.MERGE_FIRST_CAP)  # Never past the cap.
        self.assertEqual(run([ValueError("api")]), [])  # Doubt: start the shards.

    def test_must_fix_head_holds_the_shards_for_its_fix_push(self):
        # Owner 2026-12-18: on most PRs the critic's must-fix push cost a full Mac round; now it is the first one.
        head = "a" * 40
        bot = {"user": {"id": 41898282}, "created_at": "t", "updated_at": "t"}
        asked = bot | {"body": f"<!-- factory-review-requested:v1:{head} -->"}
        verdict = lambda v, sha=head: bot | {"body": f"Factory review (v1) {sha}\n\nVerdict: {v}\n"}  # noqa: E731
        failed = bot | {"body": f"No usable verdict.\n\n<!-- factory-review-failed:v1:{head} -->"}
        def run(states, timeline=()):
            clock, sleeps, pages = [0.0], [], iter([states[0], *states])  # `waited` reads the first state too.
            def gh(path):
                if path == "issues/7/timeline?per_page=100":
                    return [list(timeline)]
                self.assertEqual(path, "issues/7/comments?per_page=100")
                state = next(pages)
                if isinstance(state, Exception):
                    raise state
                return [state]
            def sleep(seconds):
                sleeps.append(seconds)
                clock[0] += seconds
            with patch.object(ci_paths, "gh", gh), patch("builtins.print"):
                ci_flow.hold("7", head, sleep, lambda: clock[0])
            return len(sleeps)
        polls = lambda seconds: seconds // ci_flow.POLL  # noqa: E731
        self.assertEqual(run([[]]), 0)  # Never asked (later heads, human PRs): no wait.
        self.assertEqual(run([[asked], [asked], [asked, verdict("clean")]]), 2)
        self.assertEqual(run([[asked], [asked, failed]]), 1)  # Critic failed: start ci-ios now.
        self.assertEqual(run([[asked]] * 300), polls(ci_flow.CRITIC_CAP))
        self.assertEqual(run([[asked, verdict("must-fix")]] * 300), polls(ci_flow.HOLD_CAP))  # The fix push cancels it.
        self.assertEqual(run([[asked, verdict("must-fix", "b" * 40)]] + [[asked]] * 300), polls(ci_flow.CRITIC_CAP))
        self.assertEqual(run([[verdict("must-fix") | {"user": {"id": 5}}]]), 0)  # Only the bot's verdict counts.
        self.assertEqual(run([ValueError("api")]), 0)
        # Option A: request not posted yet; Copilot's session ended 2 min ago (#409's request came 17.5 min late).
        ago = (datetime.now(timezone.utc) - timedelta(minutes=2)).strftime("%Y-%m-%dT%H:%M:%SZ")
        end = {"event": "copilot_work_finished_failure", "created_at": ago, "performed_via_github_app": {"id": 1143301}}
        self.assertEqual(run([[], [], [asked], [asked, verdict("clean")]], [end]), 3)
        self.assertEqual(run([[]] * 300, [end]), polls(ci_flow.GRACE - 120))  # Never asked: start ci-ios at GRACE.
        self.assertEqual(run([[]], [end | {"performed_via_github_app": {"id": 1}}]), 0)  # Not Copilot's session.
        # Review item 2 (2026-12-21): after the owner's one fix round admission admits unreviewed; no request comes.
        fix = {"user": {"id": 49215128, "login": "kivarsha"}, "body": "@copilot Fix\n\n<!-- factory-review-fix:v1:" + "b" * 40 + " -->"}
        self.assertEqual(run([[fix]], [end]), 0)
        self.assertEqual(run([[fix | {"user": {"id": 5, "login": "someone"}}]] * 300, [end]), polls(ci_flow.GRACE - 120))
        self.assertEqual(run([[fix | {"body": f"<!-- factory-review-fix:v1:{head} -->"}]] * 300, [end]),
                         polls(ci_flow.GRACE - 120))  # The must-fix head itself waits for its fix push as before.
        # #631 bc3d5a87 (coordinator 2026-12-23): round spent on an earlier head; this head's later request and
        # must-fix can't bring a fix push, so the shards start (it waited 75 min, 138 must-fix polls).
        self.assertEqual(run([[fix, asked]] * 300), 0)
        self.assertEqual(run([[fix, asked, verdict("must-fix")]] * 300), 0)
        # Controls: the first round, and a round posted for this very head (in flight), still wait for the push.
        self.assertEqual(run([[asked, verdict("must-fix")]] * 300), polls(ci_flow.HOLD_CAP))
        mine = fix | {"body": f"@copilot Fix\n\n<!-- factory-review-fix:v1:{head} -->"}
        self.assertEqual(run([[mine, asked, verdict("must-fix")]] * 300), polls(ci_flow.HOLD_CAP))
        step = next(s for s in load_workflow(WORKFLOWS / "ci.yml")["jobs"]["paths"]["steps"] if s.get("id") == "debounce")
        self.assertEqual(step["env"]["PR_HEAD"], "${{ github.event.pull_request.head.sha }}")

    def test_sensitive_pr_gets_its_second_review_before_the_tests_and_no_later_one(self):
        # Owner request 2026-12-25: a fix push after the first must-fix waits here for its review, bounded as above.
        old, older, head, now = "b" * 40, "c" * 40, "a" * 40, datetime.now(timezone.utc)
        stamp = lambda minutes: (now - timedelta(minutes=minutes)).strftime("%Y-%m-%dT%H:%M:%SZ")  # noqa: E731
        def rows(*items):
            """A sensitive PR's bot comments: (head, verdict) with its receipt, or a head whose request is open."""
            texts = ["Note.\n\n<!-- factory-review-strict:v1 -->"]
            for item in items:
                sha, kind = item if isinstance(item, tuple) else (item, None)
                texts.append(f"<!-- factory-review-requested:v1:{sha} -->")
                if kind:
                    bullet = "- none" if kind == "clean" else "- `a.py:1`: loses a row."
                    texts += [f"Factory review (v1) {sha}\n\nVerdict: {kind}\n\nMust-fix:\n{bullet}\n\nNits:\n- none\n\n"
                              "Delivery:\n- none\n",
                              f"<!-- factory-review-result:v1:{len(texts)}:{len(texts) + (kind != 'failed')} -->"]
            return [{"id": i, "user": {"id": 41898282}, "body": text, "created_at": stamp(1), "updated_at": stamp(1)}
                    for i, text in enumerate(texts, 1)]
        def run(comments, ended=None, draft=False, shots=(), working=False, asked=()):
            """Seconds held. `asked`: the comments from 3 minutes into the hold on."""
            clock = [0.0]
            timeline = [{"event": f"copilot_work_{event}", "created_at": stamp(at), "performed_via_github_app": {"id": 1143301}}
                        for event, at in (("started", 9), ("finished", ended), ("started", 1))[:3 if working else 2]
                        if ended is not None]
            pages = {"issues/7/timeline?per_page=100": timeline, "issues/7/comments?per_page=100": comments,
                     "pulls/7": {"draft": draft, "body": "Fixes #9"}}
            def sleep(seconds):
                clock[0] += seconds
            def gh(path):
                return [asked if asked and clock[0] >= 180 and path.startswith("issues/7/comments") else pages[path]]
            with patch.object(ci_paths, "gh", gh), patch("builtins.print"), patch.dict(
                    os.environ, GH_REPO="o/r"), patch("scripts.factory.review.design_shots", side_effect=[shots]):
                ci_flow.hold("7", head, sleep, lambda: clock[0])
            return clock[0]
        first = (old, "must-fix")
        self.assertEqual(run(rows(first, head)), ci_flow.CRITIC_CAP)
        fix = {"id": 99, "user": {"id": 49215128, "login": "kivarsha"}, "body": f"@copilot Fix\n\n<!-- factory-review-fix:v1:{old} -->",
               "created_at": stamp(1), "updated_at": stamp(1)}
        self.assertEqual(run([*rows(first, head), fix]), ci_flow.CRITIC_CAP)  # A spent round no longer skips the review.
        self.assertEqual(run(rows(first, (head, "must-fix"))), ci_flow.HOLD_CAP)  # Its fix push cancels this run.
        for verdict in ("clean", "failed"):
            self.assertEqual(run(rows(first, (head, verdict))), 0, verdict)
        for retried in (rows((head, "failed"), head), rows(first, (head, "failed"), head)):
            self.assertEqual(run(retried), ci_flow.CRITIC_CAP)  # The one retry is open: wait for it.
        # Copilot answered the must-fix without a push and finished: the next review needs these tests (#684).
        def answered(comments, verdict):
            ask = fix | {"body": f"@copilot Fix: https://github.com/o/r/pull/7#issuecomment-{verdict}\n\n<!-- factory-review-fix:v1:{head} -->"}
            return [*comments, ask, fix | {"id": 100, "user": {"id": 198982749, "login": "Copilot"}, "body": "The evidence."}]
        second = rows(first, (head, "must-fix"))
        self.assertEqual(run(answered(second, 6), ended=2), 0)
        self.assertEqual(run(answered(second, 6), ended=2, working=True), ci_flow.HOLD_CAP)  # It may still push.
        self.assertEqual(run(answered(second, 3), ended=2), ci_flow.HOLD_CAP)  # That reply was for the first verdict.
        # Not asked yet: 10 minutes from now. Admission asks only after ci-core, long after Copilot's session (#684 5935834:
        # ended 02:09, green 02:18, next controller run 02:20).
        self.assertEqual(run(rows(first), ended=11, asked=rows(first, head)), ci_flow.CRITIC_CAP)
        for ended in (None, 2, 11):
            self.assertEqual(run(rows(first), ended=ended), ci_flow.GRACE)
        self.assertEqual(run(rows(first), ended=11, draft=True), ci_flow.GRACE)
        self.assertEqual(run(rows(first), draft=True), 0)
        for ended in (None, 2):  # Its review needs these screenshots.
            self.assertEqual(run(rows(first), ended=ended, shots=[("mockup.png", "today-light")]), 0)
        # The third must-fix gets its fix push too (#699, #718); without one, its last review needs these tests.
        spent = rows(first, (older, "must-fix"), (head, "must-fix"))
        self.assertEqual(run(spent, ended=2), ci_flow.HOLD_CAP)
        self.assertEqual(run(answered(spent, 9), ended=2), 0)
        # Every later review needs these tests.
        for name, comments in (("third", rows(first, (older, "must-fix"), head)), ("third, not asked", rows(first, (older, "must-fix"))),
                               ("third one's fix", rows(first, (older, "must-fix"), ("f" * 40, "must-fix"))),
                               ("last review asked", [*spent, fix | {"id": 50, "user": {"id": 41898282}, "body": (
                                   f"One last.\n\n<!-- factory-last-review-requested:v1:{head} -->")}]),
                               ("after clean", rows((old, "clean"), head)), ("after clean, not asked", rows((old, "clean")))):
            self.assertEqual(run(comments, ended=2), 0, name)
        last = rows(first)
        last.append(last[-1] | {"id": 50, "body": f"One last.\n\n<!-- factory-last-review-requested:v1:{head} -->"})
        self.assertEqual(run(last, ended=2), 0)

    def test_red_ci_core_keeps_the_shards_off_a_mac(self):
        # Owner 2026-12-18 Mac budget: 12 of 191 PR runs took a Mac with ci-core already red (171 Mac-min/day).
        clock = [0.0]
        def sleep(seconds):
            clock[0] += seconds
        def run(states, tmp, timeline=()):
            states = list(states)
            def gh(path):
                if path.startswith("issues/7/timeline"):
                    return [list(timeline)]
                if path.startswith("actions/workflows/ci.yml/runs?status="):
                    return [{"workflow_runs": []}]
                self.assertEqual(path, "actions/runs/9/attempts/2/jobs?per_page=100")
                state = states.pop(0) if len(states) > 1 else states[0]
                if isinstance(state, Exception):
                    raise state
                return [{"jobs": [{"name": "ci-core", "status": state[0], "conclusion": state[1]}, {"name": "paths"}]}]
            out = Path(tmp, "out")
            out.write_text("")
            with patch.dict(os.environ, PR_NUMBER="7", GITHUB_RUN_ID="9", GITHUB_RUN_ATTEMPT="2", GITHUB_OUTPUT=str(out)), \
                    patch.object(ci_paths, "gh", gh):
                ci_flow.debounce(sleep, lambda: clock[0])
            return out.read_text()
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(run([("in_progress", None), ("completed", "failure")], tmp), "core=failed\n")
            self.assertEqual(run([("completed", "success")], tmp), "")
            self.assertEqual(run([("in_progress", None)] * 100, tmp), "")  # Still running at CORE_CAP: run the shards.
            self.assertEqual(run([ValueError("api")], tmp), "")  # Doubt: run the shards.
            # #409: Copilot read as working for 58.5 min while ci-core was already red. Known red stops the wait.
            clock[0] = 0.0
            self.assertEqual(run([("completed", "failure")], tmp, [self.event("copilot_work_started")]), "core=failed\n")
            self.assertEqual(clock[0], ci_flow.QUIET)
        job = load_workflow(WORKFLOWS / "ci.yml")["jobs"]
        for shard in ("ci-ios-test", "ci-ios-screens"):
            self.assertIn("needs.paths.outputs.core != 'failed'", job[shard]["if"])
        self.assertIn("needs.paths.outputs.screens_areas != 'none'", job["ci-ios-screens"]["if"])
        self.assertNotIn("screens", job["ci-ios-test"]["if"])


if __name__ == "__main__":
    unittest.main()
