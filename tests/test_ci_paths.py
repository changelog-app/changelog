from datetime import datetime, timedelta, timezone
import io
import os
from pathlib import Path
import re
import tempfile
import unittest
from unittest.mock import patch
import zipfile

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
        pr = {"PR_NUMBER": "7"}
        skip = lambda responses, **env: self.run_mode("skip", responses, **env)[0]  # noqa: E731
        self.assertEqual(skip({"pulls/7/files": docs}, **pr), "skip=true")
        self.assertEqual(skip({"pulls/7/files": renamed}, **pr), "skip=false")
        self.assertEqual(skip({"pulls/7/files": [[{"filename": "docs/a.md"}] * 3000]}, **pr), "skip=false")
        # Owner 2026-12-18 Mac budget: supabase-only PRs skip Mac like docs/factory-only; Core-only still runs.
        self.assertEqual(skip({"pulls/7/files": [[{"filename": "supabase/migrations/1.sql"}, {"filename": "docs/a.md"}]]}, **pr),
                         "skip=true")
        self.assertEqual(skip({"pulls/7/files": [[{"filename": "Packages/Core/Sources/Core/Feed.swift"}]]}, **pr), "skip=false")
        test, screens = ci_paths.shares(ci_paths.areas(None))
        self.assertEqual(self.run_mode("skip", {}, **pr),  # API error: every area, as on main.
                         ["skip=false", f"test_areas={test}", f"screens_areas={screens}", "planned=", "layout=true"])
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
                # A screen's file runs its own area, not every area that takes a picture of it (ADR 0025).
                (["App/TimelineScreen.swift"], {"Timeline"}), (["App/CaregiversScreen.swift"], {"SharingSetup"}),
                (["App/SettingsView.swift"], {"Settings"}),
                (["App/RadialNew.swift"], {"Radial"}),
                (["App/QuickLogView.swift"], {"FailedSave", "Today"}),
                (["App/Assets.xcassets/glyph-mixed.imageset/glyph-mixed.svg"],
                 {"LockWidgets", "LogSheets", "Today", "Widgets"}),
                # Sync, services, Core and tests: no picture shows them.
                (["App/SyncClient.swift", "App/Sync/SyncEventRecord.swift", "Packages/Core/Sources/Core/Journal.swift",
                  "AppTests/SettingsTests.swift", "QATour/PumpTour.swift", "project.yml", "docs/a.md",
                  "docs/design/pebble-tokens.json"], set()),
                (["Widgets/CareTotalsStrip.swift"], {"LockWidgets", "Widgets"}), (["App/QANewBoard.swift"], {"Widgets"}),
                (["Packages/Core/Sources/Core/NewWidgetLayout.swift"], {"Widgets"}),
                (["Widgets/QuickLogWidget.swift"], {"Widgets", "WidgetEditor"}),
                (["Widgets/FeedTimerLiveActivity.swift"], {"LiveActivity", "Widgets"}),
                (["App/QAHooks.swift"], {"LockWidgets", "Widgets"}),  # It draws their faces and only opens the Live Activity's board.
                # Only the Live Activity draws these (#780), and the Lock Screen test draws nothing of Quick log's (#813).
                (["Shared/FeedTimerAttributes.swift", "Shared/FeedTimerFaces.swift"], {"LiveActivity"}),
                (["Shared/CareWidgetFile.swift", "Widgets/QuickLogFace.swift", "App/QuickLogIntent.swift",
                  "Packages/Core/Sources/Core/QuickLogWidgetLayout.swift"], {"Widgets"}),
                # The selector runs on Linux. ci.yml exports and uploads pictures: a short area with light and dark.
                (["scripts/ci_paths.py", "tests/test_ci_paths.py"], set()),
                ([".github/workflows/ci.yml", "scripts/ci_paths.py"], {"DayLine"}),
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
        # What the Lock Screen test doesn't draw. A new file has to be in its `paths` or here.
        lock = ci_paths.registry()["lock-widgets.json"]["paths"]
        self.assertEqual({p.name for folder in ("Shared", "Widgets") for p in (ROOT / folder).glob("*.swift")
                          if not ci_paths.hit(f"{folder}/{p.name}", lock)},
                         {"CareWidgetFile.swift", "ChangelogWidget.swift", "FeedTimerAttributes.swift", "FeedTimerFaces.swift",
                          "FeedTimerLiveActivity.swift", "LogButtonDefaults.swift", "OpenQuickLogAppIntent.swift",
                          "QuickLogFace.swift", "QuickLogWidget.swift", "WidgetCredentials.swift"})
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
  func testDayLine() throws {
    seed(
      "x")
  }
  @available(iOS, deprecated: 28.0, message: "Use the new one (soon)")  // Why.
  func testReturningKeepsContentAndScroll() throws {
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

  @MainActor internal func testTimers() throws { try seed("{", Box()) }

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
        # Owner 2026-12-25, changed files only: a helper of several areas runs one of them, a helper of one area only that one.
        for name, code, areas in (("CaregiverScreens", "func openCaregivers", {"OfflineSync", "SharingHealth", "SharingSetup"}),
                                  ("LogSheetEvidence", "func revealLogSheetControl", {"FailedSave", "LogSheets"}),
                                  ("SyntheticJournal", "func launchOnFreshSimulator", pictures),
                                  ("EvidenceTestCase", "override func record", pictures),
                                  ("ConcurrentTimerScreens", "func captureFailedSave", {"FailedSave"}),
                                  # #714: every `button.label` and `.tap()` counted as a use, so all 22 areas ran.
                                  # `XCTWaiter.wait(` counted too, so an edit of our `wait` tried an area that never calls it.
                                  ("Waits", "func wait<Value", pictures - {"Practice"}),
                                  ("HomeWidgetEvidence", "func label", {"WidgetEditor", "Widgets"}),
                                  ("HomeWidgetEvidence", "func tap(", {"WidgetEditor", "Widgets"})):
            path = f"QuickLogUITests/{name}.swift"
            text = (ROOT / path).read_text(encoding="utf-8")
            line = next(n for n, row in enumerate(text.splitlines(), 1) if code in row)
            found = ci_paths.areas(self.changed(path, **self.edit(text, line)))
            self.assertLessEqual(found, areas, code)
            self.assertEqual(len(found - {"WidgetEditor"}), 1, code)  # The editor brings the boards.

    def test_one_mac_unless_it_could_run_into_the_jobs_limit(self):
        for job in ("ci-ios-test", "ci-ios-screens"):  # Slow Macs took 1.5 times the planned minutes.
            self.assertLessEqual(1.5 * ci_paths.LIMIT, load_workflow(WORKFLOWS / "ci.yml")["jobs"][job]["timeout-minutes"])
        self.assertNotIn("none", ci_paths.shares(ci_paths.areas(None)))  # Main's full suite needs both.
        sets = {n: {"area": n, "minutes": m} for n, m in (("A", 32), ("B", 26), ("C", 25), ("D", 1), (ci_paths.EVERY, 1.3))}
        self.assertEqual(ci_paths.shares({"A", "B"}, sets), ("A,B", "none"))  # 74.2
        self.assertEqual(ci_paths.shares({"A", "B", "D"}, sets), ("B,D", "A"))  # 75.2
        self.assertEqual(ci_paths.shares({"A", "B", "C", "D", ci_paths.EVERY}, sets), ("B,C", "A,D"))
        self.assertEqual(ci_paths.shares(set(), sets), ("none", "none"))
        # The editor stays with the widget boards, which warm its simulator, and the Lock Screen's do too: widgets alone take
        # no second Mac.
        sets = {n: {"area": n, "minutes": m} for n, m in (("Widgets", 30), ("LockWidgets", 9), ("WidgetEditor", 28), ("A", 6), ("B", 5))}
        self.assertEqual(ci_paths.shares({"Widgets", "LockWidgets", "WidgetEditor"}, sets), ("LockWidgets,WidgetEditor,Widgets", "none"))
        self.assertEqual(ci_paths.shares(set(sets), sets), ("A,B", "LockWidgets,WidgetEditor,Widgets"))
        for paths in (["App/QuickLogStore.swift"], ["App/ErasePhoneButton.swift"], ["Widgets/CareTotalsStrip.swift"],
                      ["Widgets/QuickLogWidget.swift"]):
            self.assertEqual(ci_paths.shares(ci_paths.areas(self.changed(*paths)))[1], "none", paths)

    def test_a_round_reads_its_paths_and_the_plan_it_builds(self):
        pr = {"PR_NUMBER": "7"}
        bot = {"id": ci_paths.BOT_ID}  # Anyone can comment on an issue; only the factory's plan counts.
        files = {"pulls/7/files": [self.changed("App/ErasePhoneButton.swift")], "pulls/7": [{"body": "- Fixes #5. The plan's two pictures.\n- Fixes #6\n"}],
                 "issues/5/comments": [[{"user": bot, "body": "timers"}, {"user": None, "body": "Factory plan (v1)"},
                                        {"user": {"id": 1}, "body": "Factory plan (v1)\n`radial-pump-large-light`"},
                                        {"user": bot, "body": "Factory plan (v1)\n`growth-dark-1` `timeline-dark-2`"}]]}
        self.assertEqual(self.run_mode("skip", files, **pr),
                         ["skip=false", "test_areas=Settings,Timeline", "screens_areas=none", "planned=timeline-dark-2", "layout=false"])
        with patch.object(ci_paths, "registry", side_effect=ValueError):  # Each job then runs its half of everything.
            self.assertEqual(self.run_mode("skip", files, **pr),
                             ["skip=false", "test_areas=", "screens_areas=", "planned=timeline-dark-2", "layout=false"])
        del files["issues/5/comments"]  # No answer (nor from #6 above): the paths alone.
        self.assertEqual(self.run_mode("skip", files, **pr),
                         ["skip=false", "test_areas=Settings", "screens_areas=none", "planned=", "layout=false"])

    def test_a_mac_builders_pull_request_runs_the_areas_it_is_really_about(self):
        # ADR 0025: #815 ran twelve areas, seven of them for 3 to 28 of its 418 lines.
        def about(*sizes, plan="", more=()):
            return ci_paths.about([f for n, *paths in sizes for f in self.changed(*paths, changes=n)] + list(more), plan)
        timeline, settings, account = "App/TimelineScreen.swift", "App/SettingsView.swift", "App/AccountScreen.swift"
        self.assertEqual(about((91, timeline), (9, settings)), {"Timeline"})
        self.assertEqual(about((90, timeline), (10, settings)), {"Settings", "Timeline"})
        self.assertEqual(about((91, "Packages/Core/Sources/Core/NursingSplit.swift"), (9, settings)), {"Timeline"})
        # Only lines that show somewhere count: no service, Core model, test or doc hides a small change on a screen.
        self.assertEqual(about((9, settings), (500, "App/SyncClient.swift", "Packages/Core/Sources/Core/Journal.swift", "docs/a.md",
                                               "AppTests/SettingsTests.swift", "Packages/Core/Tests/CoreTests/A.swift")), {"Settings"})
        self.assertEqual(about((9, "App/New.swift"), (5, timeline)), {"Timeline", "Today"})  # A new screen counts as Today's.
        # Small, but its picture is in the plan, its list changed, or its test: the test itself, not a helper of it.
        big = (99, timeline)
        self.assertEqual(about(big, (1, settings), plan="`settings-dark`"), {"Settings", "Timeline"})
        self.assertEqual(about(big, (1, settings, "scripts/screenshot-sets/account.json")), {"Account", "Timeline"})
        self.assertEqual(about(big, (1, "QATour/WidgetRedactionTests.swift", "QATour/PumpTour.swift")), {"Timeline", "Widgets"})
        for file, code, found in (("AreaScreenshotTests", "func testSettings()", {"Settings", "Timeline"}),
                                  ("EstimateScreens", "func launchEstimateDetails", {"Timeline"})):
            path = f"QuickLogUITests/{file}.swift"
            text = (ROOT / path).read_text(encoding="utf-8")
            line = next(n for n, row in enumerate(text.splitlines(), 1) if code in row)
            helper = self.changed(path, **self.edit(text, line))
            self.assertEqual(about(big, more=helper), found, code)
        # An icon is a line or two, a picture none. The editor's test needs the widget boards before it.
        self.assertEqual(about(big, (2, "App/Assets.xcassets/glyph-mixed.imageset/glyph-mixed.svg")),
                         {"LockWidgets", "LogSheets", "Timeline", "Today", "Widgets"})
        path = "QuickLogUITests/WidgetScreenshotTests.swift"
        text = (ROOT / path).read_text(encoding="utf-8")
        line = next(n for n, row in enumerate(text.splitlines(), 1) if "func testQuickLogEditor()" in row)
        self.assertEqual(about(big, more=self.changed(path, **self.edit(text, line))), {"Timeline", "WidgetEditor", "Widgets"})
        # Never none: only a helper changed, or no area has a tenth.
        self.assertEqual(ci_paths.about(helper), {"Estimates"})
        many = [f"App/{name}.swift" for name in (
            "AccountScreen", "BackupShareSheet", "CaregiverCamera", "CaregiverSyncStatus", "DayLine", "EstimateDetailsSheet",
            "HuckleberryImportSheet", "JournalSyncFeedback", "LogPicker", "PracticeLaunch", "QALiveActivity", "SettingsView")]
        self.assertEqual(len(about((5, *many))), len(many))
        self.assertEqual((ci_paths.about([]), ci_paths.about(None)), (set(), ci_paths.areas(None)))

    def test_only_a_mac_builders_pull_request_leaves_touched_areas_out(self):
        files = [*self.changed("App/TimelineScreen.swift", changes=99), *self.changed("App/SettingsView.swift", changes=1)]
        app, owner = {"id": 368122559, "type": "Bot"}, {"id": 49215128, "type": "User"}
        def picked(ref="mac-builder/5-1", user=app, repo="o/r", **more):
            pull = {"number": 7, "body": "", "created_at": "2026-12-28T10:00:00Z", "user": user, "base": {"repo": {"full_name": "o/r"}},
                    "head": {"sha": "b" * 40, "ref": ref, "repo": repo and {"full_name": repo}}}
            return self.run_mode("skip", {"pulls/7/files": [files], "pulls/7": [pull], **more}, PR_NUMBER="7", PR_HEAD="b" * 40)[1]
        runs = {"actions/workflows/ci.yml/runs": [{"workflow_runs": []}]}
        for user in (app, owner):
            self.assertEqual(picked(user=user, **runs), "test_areas=Timeline")
        for more in ({"ref": "copilot/fix"}, {"ref": "fix/mac-builder/5-1"}, {"user": {"id": 5, "type": "User"}}, {"repo": "x/r"},
                     {"repo": None}):
            self.assertEqual(picked(**more, **runs), "test_areas=Settings,Timeline", more)
        # After a passed round: an area changed since runs if that change alone, or all of the pull request, is about it. So a
        # small fix is tested, and `main`'s own lines in a shared file don't hide the pull request's.
        old, both = "a" * 40, [{"files": files, "status": "diverged"}]
        shots = {n: b"" for own in ci_paths.registry().values() for n in own.get("light", []) + own.get("dark", [])}
        def later(since, main=(), status="ahead", **more):
            with patch.object(ci_paths, "shots", return_value=shots), tempfile.TemporaryDirectory() as folder, \
                    patch.dict(os.environ, RUNNER_TEMP=folder):
                return picked(**{
                    "actions/workflows/ci.yml/runs": [{"workflow_runs": [{"id": 3, "head_sha": old, "pull_requests": [{"number": 7}],
                                                                           "created_at": "2026-12-28T10:00:03Z"}]}],
                    "actions/runs/3/jobs": [{"jobs": [{"name": n, "conclusion": "success"} for n in ("ci-ios-test", "ci-ios")]}],
                    f"compare/{old}...{'b' * 40}": [{"files": since, "status": status}],
                    f"compare/{old}...main": [{"files": list(main), "status": "diverged"}],
                    f"compare/main...{old}": both, f"compare/main...{'b' * 40}": both, **more})
        self.assertEqual(later([files[1]]), "test_areas=Settings")
        self.assertEqual(later([files[0] | {"changes": 2}], self.changed("App/SettingsView.swift", changes=300)),
                         "test_areas=Settings,Timeline")
        self.assertEqual(later([files[0] | {"changes": 50}, files[1]]), "test_areas=Timeline")
        # Any doubt about that round: everything it touches.
        for doubt in ({"status": "diverged"}, {f"compare/main...{old}": None}, {"actions/workflows/ci.yml/runs": None}):
            self.assertEqual(later([files[1]], **doubt), "test_areas=Settings,Timeline", doubt)

    def later_round(self, then, now, since, plan="", had=None, passed=("success", "success"), expired=False, status="ahead",
                    live="b" * 40, merged=(), opened="2026-12-27T10:00:00Z", **more):
        """A pull request changes `then` at the version an earlier round tested and `now` at this one; `since` lies between.
        `main` changed `merged` since that version left it. That round took the pictures `had`, by default all. Returns this
        round's areas, outputs and the pictures it keeps."""
        sets = ci_paths.registry().values()
        had = [n for own in sets for n in own.get("light", []) + own.get("dark", [])] if had is None else had
        blob = io.BytesIO()
        with zipfile.ZipFile(blob, "w") as archive:
            for name in had:
                archive.writestr(f"{name}.png", name)
        old, new = "a" * 40, "b" * 40
        run = {"id": 3, "head_sha": old, "pull_requests": [{"number": 7}], "created_at": "2026-12-27T10:00:03Z"}
        gate = lambda *jobs: [{"jobs": [{"name": n, "conclusion": c} for n, c in zip(("ci-ios-test", "ci-ios"), jobs)]}]  # noqa: E731
        responses = {"pulls/7/files": [now], "pulls/7": [{"number": 7, "body": "Fixes #5", "created_at": opened,
                                                                 "head": {"sha": live, "ref": "fix/a b"}}],
                     "issues/5/comments": [[{"user": {"id": ci_paths.BOT_ID}, "body": "Factory plan (v1)\n" + plan}]],
                     # The newest belongs to another pull request, the next one failed.
                     "actions/workflows/ci.yml/runs?event=pull_request&branch=fix%2Fa%20b&": [{"workflow_runs": [
                         {**run, "id": 5, "pull_requests": [{"number": 6}]}, {**run, "id": 4}, run]}],
                     "actions/runs/5/jobs": gate("success", "success"), "actions/runs/4/jobs": gate("success", "failure"),
                     "actions/runs/3/jobs": gate(*passed),
                     "actions/runs/3/artifacts": [{"artifacts": [{"id": 9, "name": "quick-log-screenshots", "expired": expired},
                                                                 {"id": 8, "name": "ci-ios-failure", "expired": False}]}],
                     f"compare/{old}...{new}": [{"files": since, "status": status}],
                     f"compare/{old}...main": [{"files": list(merged), "status": "diverged"}],
                     **{f"compare/main...{side}": [{"files": files, "status": "diverged"}]
                        for side, files in ((old, then), (new, now))}}
        responses = more | {path: answer for path, answer in responses.items() if path not in more}
        with tempfile.TemporaryDirectory() as folder, patch.object(ci_paths.subprocess, "run") as gh:
            gh.return_value.stdout = blob.getvalue()
            lines = self.run_mode("skip", responses, PR_NUMBER="7", PR_HEAD=new, RUNNER_TEMP=folder)
            kept = {path.stem for path in Path(folder).glob("earlier-shots/*.png")}
        self.assertEqual("earlier=true" in lines, bool(kept))
        out = dict(line.split("=", 1) for line in lines)
        return {x for key in ("test_areas", "screens_areas") for x in out[key].split(",")} - {"none"}, out, kept

    def test_a_round_after_a_passed_one_tests_what_changed_since_and_keeps_the_other_pictures(self):
        # Owner 2026-12-27: 104 of 419 rounds came after a passed one and repeated all of it.
        timeline, erase, other = (self.changed(f"App/{name}.swift") for name in ("TimelineScreen", "ErasePhoneButton", "BackupMessages"))
        areas, _, kept = self.later_round(timeline + erase, timeline + erase, erase)
        self.assertEqual(areas, {"Settings"})
        self.assertIn("timeline-light-1", kept)
        self.assertFalse({name for name in kept if name.startswith("settings-")})  # Retaken: never the old one.
        # `main` merged in, other files only: nothing to test again. The Mac still builds and runs the unit tests.
        areas, out, kept = self.later_round(timeline + erase, timeline + erase, other)
        self.assertEqual((areas, out["skip"], out["test_areas"], out["layout"]), (set(), "false", "none", "false"))
        self.assertIn("settings-light", kept)
        # A file `main` changed too; one the pull request no longer changes, or only now; a new name.
        self.assertEqual(self.later_round(timeline + erase, timeline + erase, timeline + other)[0], {"Timeline"})
        self.assertEqual(self.later_round(timeline + erase, erase, timeline)[0], {"Timeline"})
        self.assertEqual(self.later_round(erase, timeline + erase, timeline)[0], {"Timeline"})
        moved = self.changed("docs/a.md", previous_filename="App/TimelineScreen.swift")
        self.assertEqual(self.later_round(timeline, moved, moved)[0], {"Timeline"})
        # Both changed it and the conflict kept the pull request's: the same file as before, among others of `main`. Or the
        # branch hasn't merged `main` yet, but CI's merge has.
        for between in (other, []):
            self.assertEqual(self.later_round(timeline + erase, timeline + erase, between, merged=timeline + other)[0], {"Timeline"})
        # The suites that draw every widget state follow the same rule.
        face = self.changed("Widgets/QuickLogFace.swift")
        self.assertEqual([self.later_round(face, face, since)[1]["layout"] for since in ([], face)], ["false", "true"])

    def test_a_round_after_a_passed_one_reads_a_ui_test_edit_from_what_changed_since(self):
        path = "QuickLogUITests/AreaScreenshotTests.swift"
        lines = (ROOT / path).read_text(encoding="utf-8").splitlines()

        def edit(test):
            at = next(n for n, line in enumerate(lines, 1) if f"func {test}()" in line) + 1
            return self.changed(path, changes=1, patch=f"@@ -{at},0 +{at},1 @@\n+{lines[at - 1]}")
        # The passed version had changed both tests. Taking one change back edits that test again.
        self.assertEqual(self.later_round(edit("testTimeline"), edit("testTimeline"), edit("testTimers"))[0], {"Timers"})
        # `main` changed the other one: the file the pull request changed again doesn't hide that.
        self.assertEqual(self.later_round(edit("testTimeline"), edit("testTimeline"), edit("testTimers"),
                                          merged=edit("testTimeline"))[0], {"Timeline", "Timers"})

    def test_a_round_after_a_passed_one_takes_every_picture_the_review_would_miss(self):
        timeline = self.changed("App/TimelineScreen.swift")
        self.assertEqual(self.later_round(timeline, timeline, [], expired=True)[0], {"Timeline"})
        self.assertEqual(self.later_round(timeline, timeline, [], had=["timeline-light-1"])[0], {"Timeline"})
        widget = self.changed("Widgets/QuickLogWidget.swift")
        had = [n for own in ci_paths.registry().values() if own["area"] != "WidgetEditor" for n in own.get("light", []) + own.get("dark", [])]
        self.assertEqual(self.later_round(widget, widget, [], had=had)[0], {"WidgetEditor", "Widgets"})  # They warm its simulator.
        # A plan that came after that round.
        had = [n for own in ci_paths.registry().values() if own["area"] != "Radial" for n in own.get("light", []) + own.get("dark", [])]
        self.assertEqual(self.later_round(timeline, timeline, [], plan="`radial-pump-large-light`", had=had)[0], {"Radial"})
        self.assertEqual(self.later_round(timeline, timeline, [], plan="`timeline-dark-2`")[0], {"Timeline"})
        # Core draws the screens the plan names, and no area claims it: retaken when app code changed, kept when it didn't.
        core, doc = self.changed("Packages/Core/Sources/Core/Feed.swift"), self.changed("docs/a.md")
        for since, taken in ((core, {"Timeline"}), (doc, set())):
            with self.subTest(since=since):
                areas, _, kept = self.later_round(core, core + doc, since, plan="`timeline-light-1`")
                self.assertEqual((areas, "timeline-light-1" in kept), (taken, not taken))

    def test_a_round_started_again_is_never_its_own_passed_round_and_leaves_no_old_picture(self):
        timeline = self.changed("App/TimelineScreen.swift")
        with patch.dict(os.environ, GITHUB_RUN_ID="3"):
            self.assertEqual(self.later_round(timeline, timeline, [])[0], {"Timeline"})
        # Its first try carried a picture on, the second one retook it, twice.
        pictures = {"9": ("quick-log-screenshots-earlier", b"old"), "7": ("quick-log-screenshots", b"first"),
                    "8": ("quick-log-screenshots", b"second")}

        def download(command, **_):
            blob = io.BytesIO()
            with zipfile.ZipFile(blob, "w") as archive:
                archive.writestr("timeline-light-1.png", pictures[command[2].split("/")[-2]][1])
            return unittest.mock.Mock(stdout=blob.getvalue())
        listed = [{"artifacts": [{"id": int(n), "name": name, "expired": False} for n, (name, _) in pictures.items()]}]
        for artifacts in (listed, [{"artifacts": listed[0]["artifacts"][::-1]}]):
            with patch.object(ci_paths, "gh", return_value=artifacts), patch.dict(os.environ, GH_REPO="o/r"), \
                    patch.object(ci_paths.subprocess, "run", side_effect=download):
                self.assertEqual(ci_paths.shots(3), {"timeline-light-1": b"second"})

    def test_the_pictures_of_the_passed_round_reach_the_review(self):
        job = load_workflow(WORKFLOWS / "ci.yml")["jobs"]["paths"]
        find, wait, upload = job["steps"][1:]  # The wait first: a failed upload must not cut it short.
        self.assertEqual((find["id"], wait["id"]), ("paths", "debounce"))
        self.assertEqual(find["env"]["PR_HEAD"], "${{ github.event.pull_request.head.sha }}")
        self.assertEqual(upload["if"], "steps.paths.outputs.earlier == 'true'")
        self.assertEqual({key: upload["with"][key] for key in ("name", "path", "overwrite")},
                         {"name": ci_paths.SHOTS[-1], "path": "${{ runner.temp }}/earlier-shots/*.png", "overwrite": True})
        with patch.object(review, "api") as api:
            api.side_effect = lambda path: {"artifacts": []} if "/artifacts?" in path else {"workflow_runs": [
                {"id": 3, "head_sha": "b" * 40, "pull_requests": [{"number": 7}], "status": "completed", "conclusion": "success"}]}
            review.screenshot_status("o/r", 7, "b" * 40)
            self.assertEqual([c.args[0].split("name=")[1] for c in api.call_args_list if "name=" in c.args[0]], list(ci_paths.SHOTS))

    def test_without_a_known_passed_round_everything_the_pull_request_touches_runs(self):
        timeline = self.changed("App/TimelineScreen.swift")
        for case in ({"passed": ("success", "failure")}, {"passed": ("cancelled", "success")}, {"status": "diverged"},
                     {"since": timeline * 300}, {"then": timeline * 300}, {"merged": timeline * 300},
                     {"actions/runs/3/artifacts": None}, {"actions/workflows/ci.yml/runs": None},
                     # That round belongs to an earlier pull request of the branch: GitHub lists it under the open one.
                     {"opened": "2026-12-27T11:00:00Z"}):
            with self.subTest(case=str(case)[:60]):
                areas, _, kept = self.later_round(**({"then": timeline, "now": timeline, "since": []} | case))
                self.assertEqual((areas, kept), ({"Timeline"}, set()))
        with patch.object(ci_paths, "shots", side_effect=zipfile.BadZipFile):
            self.assertEqual(self.later_round(timeline, timeline, [])[0], {"Timeline"})
        # An old version's run started again: GitHub's file list belongs to the newest one.
        areas, out, _ = self.later_round(timeline, timeline, [], live="c" * 40)
        self.assertEqual((areas, out["layout"]), (ci_paths.areas(None) - {ci_paths.EVERY}, "true"))

    def test_layout_suites_run_when_something_they_draw_changed(self):
        for path in ("Widgets/QuickLogFace.swift", "Widgets/NewFace.swift", "Shared/CareDayLine.swift", "Shared/MinuteText.swift",
                     "App/Pebble/PebbleWidgetTokens.swift", "Packages/Core/Sources/Core/DayLineWindow.swift",
                     "Shared/CareWidgetFile.swift", "Packages/Core/Sources/Core/WidgetSnapshot+Shared.swift",
                     "docs/design/pebble-tokens.json", "AppTests/WidgetTextLayoutTests.swift", ".github/workflows/ci.yml"):
            self.assertTrue(ci_paths.draws(["App/QuickLogStore.swift", path]), path)
        self.assertTrue(ci_paths.draws(None))
        # Their 5 minutes count: with them this round needs a second Mac.
        sets = {"a.json": {"area": "A", "minutes": 28}, "b.json": {"area": "B", "minutes": 27}}
        self.assertEqual(ci_paths.shares({"A", "B"}, sets), ("A,B", "none"))
        self.assertEqual(ci_paths.shares({"A", "B"}, sets, ci_paths.SETUP + ci_paths.SUITES), ("B", "A"))

    def test_layout_suites_stay_out_of_every_other_round(self):
        self.assertFalse(ci_paths.draws(["App/QuickLogStore.swift", "App/QAHooks.swift", "project.yml", "AppTests/WidgetProviderTests.swift",
                                         "Packages/Core/Sources/Core/Journal.swift", *ci_paths.NO_LAYOUT[:3],
                                         "Widgets/ChangelogWidgets.entitlements", *ci_paths.NO_LAYOUT[4:]]))
        for path in ci_paths.NO_LAYOUT:  # Really there, and nothing to draw.
            for file in ci_paths.ROOT.glob(path):
                self.assertNotIn("import SwiftUI", file.read_text(encoding="utf-8"), path)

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
                    self.assertEqual(len(own["tests"]), 1, f"{file}: a set with pictures names the one test that takes them, "
                                     "light and dark. Give another test its own file with the same `area`.")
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

    GREEN = {"ci-ios-test": "success", "ci-ios-screens": "success", "ci-ios": "success"}

    def merged(self, *merges, base="b" * 40):
        """Responses for a push of queue merges, oldest first: (sha, changed paths, the PR head's CI jobs or None)."""
        found = {}
        for n, (sha, paths, jobs) in enumerate(merges, 40):
            head = sha[:20] + "9" * 20
            found |= {f"commits/{sha}": [{"parents": [{"sha": base}, {"sha": head}]}],
                      f"compare/{base}...{sha}": [{"status": "ahead", "files": [{"filename": f} for f in paths]}],
                      f"actions/workflows/ci.yml/runs?event=pull_request&head_sha={head}": [
                          {"workflow_runs": [] if jobs is None else [{"id": n, "head_sha": head}]}],
                      f"actions/runs/{n}/jobs": [{"jobs": [{"name": k, "conclusion": v} for k, v in (jobs or {}).items()]}]}
            base = sha
        return found

    def test_testflight_proof_needs_the_own_round_of_every_pr_the_push_merged(self):
        # Owner 2026-12-26: merge groups start no Mac job, so the PR's round is the only one before TestFlight.
        before, low, top, app, docs = "b" * 40, "c" * 40, "d" * 40, ["App/a.swift"], ["docs/a.md"]
        def tested(*merges, **env):
            responses = {k: v for k, v in self.merged(*merges).items() if k not in env.pop("drop", ())}
            return self.run_mode("proof", responses, HEAD_SHA=merges[-1][0], **({"BEFORE_SHA": before} | env))[0]
        for merges, passed in (([(low, app, self.GREEN)], True), ([(low, docs, None)], True),
                               ([(low, app, self.GREEN | {"ci-ios-screens": "skipped"})], True),  # One Mac was enough.
                               ([(low, app, None)], False),
                               ([(low, app, self.GREEN | {"ci-ios-test": "cancelled", "ci-ios": "skipped"})], False),
                               ([(low, app, self.GREEN | {"ci-ios-test": "failure", "ci-ios": "failure"})], False),
                               ([(low, app, self.GREEN | {"ci-ios": "failure"})], False),  # The second Mac was red.
                               ([(low, app, self.GREEN), (top, docs, None)], True),
                               ([(low, app, None), (top, docs, None)], False),  # Hidden under a docs merge.
                               ([(low, app, None), (top, app, self.GREEN)], False),
                               ([(low, docs * ci_paths.COMPARE_CAP, self.GREEN)], True),  # Too many files to list: its round.
                               ([(low, docs * ci_paths.COMPARE_CAP, None)], False)):
            with self.subTest(merges=[(m[0][0], m[1][0], m[2]) for m in merges]):
                self.assertEqual(tested(*merges), f"tested={'true' if passed else 'false'}")
        for before_sha in ("0" * 40, "", "e" * 40):  # Unknown start: the rest of the push is unproven.
            self.assertEqual(tested((low, app, self.GREEN), BEFORE_SHA=before_sha), "tested=false")
        direct = self.merged((low, app, self.GREEN)) | {f"commits/{low}": [{"parents": [{"sha": before}]}]}
        self.assertEqual(self.run_mode("proof", direct, HEAD_SHA=low, BEFORE_SHA=before)[0], "tested=false")  # No queue merge.
        self.assertEqual(self.run_mode("proof", {}, HEAD_SHA=low, BEFORE_SHA=before)[0], "tested=false")  # API error.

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
        def responses(round=self.GREEN, records=None):
            records = records or {}
            found = {f"compare/{own}...main": [{"status": "ahead", "commits": [{"sha": s} for s in (app, side, docs, untested)]}],
                     "actions/workflows/ci.yml/runs?event=push&branch=main": [{"workflow_runs": [
                         push(13, untested), push(12, docs), push(11, app), push(10, own), push(9, old)]}]}
            # Each push's base is the next older main push run's head: own → app, then app → docs (separate push).
            found |= self.merged((app, ["App/a.swift"], round), (docs, ["docs/a.md"], None), (untested, ["App/b.swift"], None),
                                 base=own)
            for n in (13, 12, 11, 10, 9):
                found[f"actions/runs/{n}/jobs"] = records.get(n, [{"jobs": [{"name": "proof", "steps": []}]}])
            return found
        latest = lambda **k: self.run_mode("latest", responses(**k), HEAD_SHA=own)  # noqa: E731
        self.assertEqual(latest(), [f"sha={app}", "built="])  # Past the docs push and the untested one.
        self.assertEqual(latest(records={9: uploaded(app)}), [f"sha={app}", "built=9"])  # Superseded: skip green.
        self.assertEqual(latest(records={9: uploaded(app, "failure")}), [f"sha={app}", "built="])
        self.assertEqual(latest(records={9: uploaded(own)}), [f"sha={app}", "built="])  # Older upload: newer app wins.
        self.assertEqual(latest(round=None), [f"sha={own}", "built="])  # Nothing newer passed its round.
        self.assertEqual(latest(round=None, records={12: uploaded(own)}), [f"sha={own}", "built=12"])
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
                     **self.merged((mid, ["scripts/testflight-upload.sh"], None), (bundled, ["docs/a.md"], None), base=own),
                     f"compare/{own}...{bundled}": [{"status": "ahead", "files": [
                         {"filename": "scripts/testflight-upload.sh"}, {"filename": "docs/a.md"}]}]}
            for n in (15, 10):
                found[f"actions/runs/{n}/jobs"] = records.get(n, [{"jobs": [{"name": "proof", "steps": []}]}])
            return found
        self.assertEqual(self.run_mode("latest", bundle(), HEAD_SHA=own), [f"sha={bundled}", "built="])
        self.assertEqual(self.run_mode("latest", bundle({10: uploaded(bundled)}), HEAD_SHA=bundled),
                         [f"sha={bundled}", "built=10"])  # The bundled push's own job: superseded, no duplicate.
        self.assertEqual(self.run_mode("latest", bundle(previous=False), HEAD_SHA=own),
                         [f"sha={own}", "built="])  # No older run to bound the push: nothing proves all of it.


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
        step = job["steps"][-2]
        self.assertEqual(step["run"], "python3 -I scripts/ci_flow.py debounce")
        self.assertEqual((job["if"], step["if"]), ("github.event_name == 'pull_request'", "steps.paths.outputs.skip != 'true'"))
        self.assertEqual(step["id"], "debounce")
        self.assertGreater(job["timeout-minutes"] * 60, ci_flow.QUIET + ci_flow.SESSION_CAP + ci_flow.CORE_CAP
                           + ci_flow.HOLD_CAP + 60)

    def test_only_a_queued_pr_shard_holds_the_full_suite(self):
        def waiting(jobs, event="pull_request"):
            return ci_flow.mac_waiting(lambda path: {"workflow_runs": [{"id": 8, "event": event}] if "=in_progress" in path else []}
                                       if "runs?" in path else {"jobs": jobs})
        shard = {"name": "ci-ios-test", "status": "queued"}
        self.assertTrue(waiting([shard]))
        self.assertFalse(waiting([shard], "workflow_dispatch"))
        self.assertFalse(waiting([shard | {"status": "in_progress"}]))
        self.assertFalse(waiting([shard | {"name": "testflight"}]))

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
