import base64
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
import unittest

from scripts.ci_paths import areas, shares
from tests.test_assignment_isolation import WORKFLOWS, load_workflow


IOS = "com.apple.CoreSimulator.SimRuntime.iOS-"
SCRIPT = WORKFLOWS.parent.parent / "scripts" / "ci-ios.sh"
TOUR_SCRIPT = SCRIPT.with_name("qa-tour.sh")
GROUP = ["group.com.kivarsha.changelog"]


def entitlement_dump(groups):
    """llvm-objdump --macho --section=__TEXT,__entitlements rows: arm64 little-endian words, tail as bytes."""
    plist = plistlib.dumps({"com.apple.security.application-groups": groups})
    rows = []
    for i in range(0, len(plist), 16):
        words = [plist[j:j + 4] for j in range(i, min(i + 16, len(plist)), 4)]
        hex_words = [word[::-1].hex() if len(word) == 4 else word.hex(" ") for word in words]
        rows.append(f"{i:016x}\t{' '.join(hex_words)}\n")
    return "".join(rows)


def phone(name, number, available=True):
    return {
        "name": name,
        "udid": f"00000000-0000-0000-0000-{number:012d}",
        "isAvailable": available,
    }


class CIIOSSimulatorTests(unittest.TestCase):
    def run_build(self, *inventories, capture=False, boot_fails=False, shard="test", groups=(GROUP, GROUP), **env):
        jobs = load_workflow(WORKFLOWS / "ci.yml")["jobs"]
        tour = shard == "tour"
        if not tour:
            build = next(step for step in jobs[f"ci-ios-{shard}"]["steps"]
                         if step.get("name") == "Build and test simulator")
            self.assertEqual(build["run"], f"bash scripts/ci-ios.sh {shard}")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for command, script in {
                "xcrun": """#!/usr/bin/env python3
import json
import re
import os
import sys

if sys.argv[1:] == ["simctl", "list", "runtimes"]:
    print("iOS 27.10 (fixture runtime)")
elif sys.argv[1:] == ["simctl", "list", "devices", "available", "-j"]:
    count = int(open("polls").read()) if os.path.exists("polls") else 0
    with open("polls", "w") as log:
        log.write(str(count + 1))
    inventory = json.loads(os.environ["INVENTORIES"])[count]
    if inventory is None:
        sys.exit(1)
    print(json.dumps(inventory))
elif sys.argv[1:5] == ["simctl", "ui", "00000000-0000-0000-0000-000000000001", "appearance"]:
    with open("build-args", "a") as log:
        print(f"{sys.argv[4]} {sys.argv[5]}", file=log)
elif sys.argv[1:3] == ["simctl", "boot"]:
    # Slow on purpose: tests must start only after the boot returned.
    import time
    time.sleep(0.3)
    if os.environ.get("BOOT_FAILS"):
        sys.exit(1)
    open("booted", "w").close()
elif sys.argv[1:3] == ["simctl", "spawn"] and sys.argv[4:6] == ["log", "stream"]:
    pass  # Background app log for the failure artifact.
elif os.environ.get("QA_TOUR_DIR") and sys.argv[1] == "simctl" and sys.argv[2] in (
        "create", "bootstatus", "spawn", "delete"):
    if sys.argv[2] == "create":
        print("00000000-0000-0000-0000-000000000001")
elif sys.argv[1:3] == ["llvm-objdump", "--macho"] and sys.argv[4:6] == [
        "--no-leading-headers", "--section=__TEXT,__entitlements"]:
    name = sys.argv[6].rsplit("/", 1)[1]
    with open("build-args", "a") as log:
        print(f"entitlements {name}", file=log)
    sys.stdout.write(open("widget.hex" if name == "ChangelogWidgets" else "app.hex").read())
else:
    sys.exit("Unexpected xcrun arguments")
""",
                "sleep": '#!/bin/sh\nprintf "%s\\n" "$@" >> delays\n',
                "xcodegen": '#!/bin/sh\n[ "$1" = generate ]\n',
                "xcodebuild": """#!/bin/sh
red() { echo "Test Case '-[QuickLogUITests.$1 testRed]' failed (1.0 seconds)."; }
case " $* " in *testRedactedWidgetsHidePrivateSpeech*)
    echo "redaction $TEST_RUNNER_WIDGET_FACES in ${TEST_RUNNER_QA_TOUR_DIR#"$RUNNER_TEMP/"}" >> build-args ;;
esac
case " $* " in *" test-without-building "*) [ -f booted ] || echo "tested before boot" >> build-args ;; esac
printf '%s\\n' "$@" >> build-args
case " $* " in *QuickLogUnit.xcresult*) case "$UNIT_FAILS" in "") ;; 1) red CoreAppTests; exit 65 ;; *) exit "$UNIT_FAILS" ;; esac ;; esac
case " $* " in *QuickLogDark.xcresult*) [ -z "$DARK_FAILS" ] || { red Dark; exit 65; } ;; esac
""",
                "codesign": '#!/bin/sh\n[ "$1" = --verify ] && printf "verify %s\\n" "${2##*/}" >> build-args\n',
            }.items():
                stub = root / command
                stub.write_text(script)
                stub.chmod(0o755)
            for bundle, entitlements in zip(("app", "widget"), groups):
                (root / f"{bundle}.hex").write_text(entitlement_dump(entitlements))
            result = subprocess.run(
                ["bash", str(TOUR_SCRIPT)] if tour else ["bash", str(SCRIPT), shard],
                cwd=root, text=True, capture_output=True,
                env=os.environ | {
                    "PATH": f"{root}:{os.environ['PATH']}",
                    "INVENTORIES": json.dumps(inventories),
                    "CAPTURE_QUICK_LOG": str(capture).lower(), "RUNNER_TEMP": directory,
                    "GITHUB_OUTPUT": str(root / "output"),
                    "QA_TOUR_DIR": str(root / "tour") if tour else "",
                    "QA_TOUR_TAB_TITLES_ONLY": "0",
                    **({"BOOT_FAILS": "1"} if boot_fails else {}), **env,
                },
            )
            delays = (root / "delays").read_text().splitlines() if (root / "delays").exists() else []
            args = [a.replace(directory, "/runner-temp") for a in
                    ((root / "build-args").read_text().splitlines() if (root / "build-args").exists() else [])]
            polls = int((root / "polls").read_text()) if (root / "polls").exists() else 0
            return result, polls, delays, args

    def assert_build(self, args, device):
        self.assertEqual(args[:9], [
            "-project", "Changelog.xcodeproj", "-scheme", "Changelog", "-onlyUsePackageVersionsFromResolvedFile",
            "-destination", f"platform=iOS Simulator,id={device['udid']}", "-derivedDataPath", "/runner-temp/derived",
        ])

    def test_merge_group_compiles_only(self):
        # Owner 2026-12-20: unsigned build of app, widgets and every test target; no simulator, no tests.
        result, polls, _, args = self.run_build({"devices": {IOS + "27-10": [phone("iPhone 17", 1)]}}, AREAS="Settings")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((polls, args), (0, [
            "-project", "Changelog.xcodeproj", "-scheme", "Changelog", "-onlyUsePackageVersionsFromResolvedFile",
            "-destination", "generic/platform=iOS Simulator", "CODE_SIGNING_ALLOWED=NO", "build-for-testing"]))

    def test_prefers_iphone_17_on_newest_matching_ios_runtime(self):
        preferred = phone("iPhone 17", 1)
        result, polls, delays, args = self.run_build({"devices": {
            IOS + "27-9": [phone("iPhone 17", 2)],
            IOS + "27-10": [phone("iPad Pro", 3), preferred],
            IOS + "28-0": [phone("iPhone 17", 4, available=False), phone("iPhone 18", 5)],
        }}, capture=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((polls, delays), (1, []))
        self.assert_build(args, preferred)
        self.assertIn(f"iPhone 17, iOS 27.10 ({preferred['udid']})", result.stdout)

    def capture_args(self, shard, **env):
        image = phone("iPhone 17", 1)  # The image's iPhone as is: the stub fails on `simctl create` or `delete`.
        result, _, _, args = self.run_build({"devices": {IOS + "27-10": [image]}}, capture=True, shard=shard, **env)
        self.assertEqual(result.returncode, 0, result.stderr)
        # Ad-hoc signed so the widget extension gets its App Group (#313).
        build = ["-project", "Changelog.xcodeproj", "-scheme", "Changelog", "-onlyUsePackageVersionsFromResolvedFile",
                 "-destination", f"platform=iOS Simulator,id={image['udid']}",
                 "-derivedDataPath", "/runner-temp/derived", "CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-",
                 "CODE_SIGN_STYLE=Manual", "DEVELOPMENT_TEAM="]
        checks = ["verify Changelog.app", "entitlements Changelog",
                  "verify ChangelogWidgets.appex", "entitlements ChangelogWidgets"]
        common = [*build, "-parallel-testing-enabled", "NO", "-retry-tests-on-failure", "-test-iterations", "2"]
        # Build, then boot (booting during the build slowed it 2.6 → 11.6 min, run 50590962621); retried tests start
        # once the boot returned (the stub logs "tested before boot" otherwise), before the data migration ends.
        head = [*build, "build-for-testing", *checks]
        self.assertEqual(args[:len(head)], head)
        return common, args[len(head):]

    @staticmethod
    def one(common, bundle, *tests):
        return [*common, *(f"-only-testing:{t}" for t in tests),
                "-resultBundlePath", f"/runner-temp/{bundle}.xcresult", "test-without-building"]

    def test_test_job_runs_units_then_its_areas_light_then_dark(self):
        common, args = self.capture_args("test", AREAS="Today")
        suite = "QuickLogUITests/QuickLogScreenshotTests/test"
        timer = "QuickLogUITests/TimerFailureTests/testTimerControlsPreserveFailedDiaperUntilRetry"
        # Unit tests alone first (review 2026-12-21 item 3): a Swift Testing failure ends the job before UI tests.
        unit = self.one(common, "QuickLogUnit", "CoreAppTests")
        dark = ["appearance dark", *self.one(common, "QuickLogDark", f"{suite}TodayDark"), "appearance light"]
        everything = [*unit, "appearance light", *self.one(common, "QuickLog", f"{suite}TodayLight", timer), *dark]
        self.assertEqual(args, everything)
        # No area: the unit tests and the one test every round runs.
        self.assertEqual(self.capture_args("test", AREAS="none")[1],
                         [*unit, "appearance light", *self.one(common, "QuickLog", timer), "appearance light"])
        def failed(**env):
            result, _, _, ran = self.run_build({"devices": {IOS + "27-10": [phone("iPhone 17", 1)]}}, capture=True,
                                               AREAS="Today", **env)
            return result.returncode, result.stdout, ran[-len(everything):]
        code, log, ran = failed(UNIT_FAILS="1", FAST_FAIL="true")
        self.assertNotEqual(code, 0)
        self.assertEqual(ran[-len(unit) - 1:], [*unit, "appearance light"])
        self.assertIn("later tests did not run; this shard stopped.", log)  # Red without fast fail's own stop.
        # After a pull request's first red round: a red unit pass hides neither the UI tests nor the dark ones.
        code, log, ran = failed(UNIT_FAILS="1", DARK_FAILS="1", FAST_FAIL="false")
        self.assertEqual((code, ran), (65, everything))
        self.assertIn("::error::Tests failed: CoreAppTests.testRed, Dark.testRed.\n", log)
        self.assertNotIn("this shard stopped", log)
        # Any other exit is a crash or xcfail's own limit: stop, and say that the list may be short.
        code, log, ran = failed(UNIT_FAILS="70", FAST_FAIL="false")
        self.assertEqual((code, ran[-len(unit) - 1:]), (70, [*unit, "appearance light"]))
        self.assertIn("::error::A test run ended early (exit 70), so later tests did not run; this shard stopped.", log)

    def test_screens_job_runs_only_its_areas_and_the_widget_editor_last_and_once(self):
        common, args = self.capture_args("screens", AREAS="DayLine,WidgetEditor,Widgets")
        suite, widget = "QuickLogUITests/QuickLogScreenshotTests/test", "QuickLogUITests/WidgetScreenshotTests/test"
        redaction = "QATour/ShippedFlowsTests/testRedactedWidgetsHidePrivateSpeech"
        self.assertEqual(args, [
            "appearance light", "redaction 1 in ci-ios-failure/widget-redaction",
            *self.one(common, "QuickLog", redaction, f"{suite}DayLineLight", f"{widget}LockWidgetFaces", f"{widget}WidgetBoards"),
            "appearance dark", *self.one(common, "QuickLogDark", f"{suite}DayLineDark"),
            # Its SpringBoard appearance switch left later launches light, and a retry finds the widget placed.
            "appearance light", *self.one(common[:-3], "WidgetEditor", f"{widget}QuickLogEditor"), "appearance light"])

    def test_both_jobs_run_every_ui_test_once_when_no_area_is_named(self):
        # Main, and a round whose paths GitHub couldn't tell.
        def ran(shard, **env):
            return sorted(a.removeprefix("-only-testing:") for a in self.capture_args(shard, **env)[1]
                          if a.startswith("-only-testing:") and not a.endswith("CoreAppTests"))
        listed = [t if t.startswith("QATour/") else f"QuickLogUITests/{t}"
                  for p in (SCRIPT.parent / "screenshot-sets").glob("*.json") for t in json.loads(p.read_text())["tests"]]
        self.assertEqual(sorted(ran("test") + ran("screens")), sorted(listed))
        test, screens = shares(areas(None))
        self.assertEqual((ran("test"), ran("screens")), (ran("test", AREAS=test), ran("screens", AREAS=screens)))

    def test_missing_app_group_stops_both_jobs_before_any_test(self):
        for groups, bundle, shard in (((GROUP, []), "ChangelogWidgets.appex", "screens"), (([], GROUP), "Changelog.app", "test")):
            with self.subTest(bundle=bundle):
                result, _, _, args = self.run_build({"devices": {IOS + "27-10": [phone("iPhone 17", 1)]}},
                                                    capture=True, shard=shard, groups=groups)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"{bundle} lacks the widget App Group in its simulator entitlements", result.stdout)
                self.assertNotIn("test-without-building", args)

    def test_screens_use_shared_app_group_helper(self):
        # The screen-shard tests above exercise the check; pin its shared source too.
        self.assertIn('source "$(dirname "${BASH_SOURCE[0]}")/app-group.sh"', SCRIPT.read_text())

    def test_tour_signs_and_rejects_missing_app_group_before_any_test(self):
        image = phone("iPhone 17", 1) | {"deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17"}
        inventory = {"devices": {IOS + "27-10": [image]}}
        checks = ["verify Changelog.app", "entitlements Changelog",
                  "verify ChangelogWidgets.appex", "entitlements ChangelogWidgets"]
        for groups, bundle, expected_checks in (
            (([], GROUP), "Changelog.app", checks[:2]),
            ((GROUP, []), "ChangelogWidgets.appex", checks),
        ):
            with self.subTest(bundle=bundle):
                result, _, _, args = self.run_build(inventory, shard="tour", groups=groups)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"{bundle} lacks the widget App Group in its simulator entitlements", result.stdout)
                self.assertEqual(args, [
                    "-project", "Changelog.xcodeproj", "-scheme", "Changelog",
                    "-destination", f"platform=iOS Simulator,id={image['udid']}",
                    "-onlyUsePackageVersionsFromResolvedFile", "-derivedDataPath", "/runner-temp/qa-derived",
                    "CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-", "CODE_SIGN_STYLE=Manual",
                    "DEVELOPMENT_TEAM=", "-quiet", "build-for-testing", *expected_checks,
                ])

    def test_screens_shard_never_runs_without_capture(self):
        result, _, _, args = self.run_build({"devices": {IOS + "27-10": [phone("iPhone 17", 1)]}}, shard="screens")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(args, [])

    def test_required_ci_ios_passes_only_when_both_shards_did(self):
        jobs = load_workflow(WORKFLOWS / "ci.yml")["jobs"]
        gate = jobs["ci-ios"]
        self.assertEqual(gate["needs"], ["paths", "ci-ios-test", "ci-ios-screens"])
        # Owner 2026-12-18 Mac budget: a red ci-core skips the shard but the gate still runs and fails.
        self.assertEqual(gate["if"], "${{ !cancelled() && needs.paths.outputs.skip != 'true' && "
                                     "github.ref != 'refs/heads/main' }}")
        self.assertIn("github.event_name == 'pull_request'", jobs["ci-ios-screens"]["if"])
        [step] = gate["steps"]
        for event, test, screens, ok, extra in (
            ("pull_request", "success", "success", True, {}),
            ("pull_request", "success", "skipped", False, {}),
            ("pull_request", "success", "failure", False, {}),
            ("pull_request", "failure", "success", False, {}),
            ("pull_request", "cancelled", "success", False, {}),  # Starved shard: not a pass.
            ("pull_request", "success", "skipped", True, {"SCREENS_AREAS": "none"}),  # Nothing selected: one Mac.
            ("pull_request", "success", "skipped", False, {"SCREENS_AREAS": "Timers"}),
            ("pull_request", "success", "success", False, {"SCREENS_AREAS": "none"}),
            ("pull_request", "skipped", "skipped", False, {"CORE": "failed"}),  # Red ci-core: no Mac, still red.
            ("merge_group", "success", "skipped", True, {}),
            ("merge_group", "failure", "skipped", False, {}),
        ):
            with self.subTest(event=event, test=test, screens=screens, extra=extra):
                result = subprocess.run(["bash", "-e", "-c", step["run"]], capture_output=True, text=True,
                                        env=os.environ | {"EVENT": event, "TEST": test, "SCREENS": screens, "SCREENS_AREAS": ""} | extra)
                self.assertEqual(result.returncode == 0, ok, result.stdout)

    def test_failed_boot_stops_before_any_test(self):
        result, _, _, args = self.run_build({"devices": {IOS + "27-10": [phone("iPhone 17", 1)]}}, capture=True,
                                            boot_fails=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(args[-1], "entitlements ChangelogWidgets")
        self.assertNotIn("test-without-building", args)

    def test_retries_then_uses_first_available_ios_iphone(self):
        fallback = phone("iPhone 16", 1)
        result, polls, delays, args = self.run_build(None, {"devices": {}}, {"devices": {
            "com.apple.CoreSimulator.SimRuntime.tvOS-27-0": [phone("iPhone 17", 2)],
            IOS + "27-5": [phone("iPad Pro", 3), fallback, phone("iPhone 17 Pro", 4)],
        }}, capture=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((polls, delays), (3, ["5", "10"]))
        self.assert_build(args, fallback)

    def test_fails_with_runtime_inventory_without_starting_build(self):
        result, polls, delays, args = self.run_build({}, {"devices": {}}, {
            "devices": {IOS + "27-10": [phone("iPad Pro", 1)]},
        }, capture=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((polls, delays, args), (3, ["5", "10"], []))
        self.assertIn("No available iOS 27 iPhone simulator found after 3 attempts", result.stderr)
        self.assertIn("iOS 27.10 (fixture runtime)", result.stderr)
        # Owner decision 2026-12-17: iOS 27 only; an iOS 26 iPhone never stands in.
        result, polls, _, args = self.run_build(*[{"devices": {IOS + "26-10": [phone("iPhone 17", 1)]}}] * 3, capture=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((polls, args), (3, []))


class ScreenshotExportTests(unittest.TestCase):
    AREAS = "Account,DayLine,EveryRound,FailedSave,Today,WidgetEditor,Widgets"

    def named(self, wanted):
        return [n for p in (SCRIPT.parent / "screenshot-sets").glob("*.json") if (own := json.loads(p.read_text()))["area"]
                in wanted.split(",") for n in own.get("light", []) + own.get("dark", [])]

    def export(self, names, shard="screens", stale=(), by=None, **env):
        """Runs `extract` over result bundles in which each test took its own pictures (`by`: {name: another test}):
        (exit code, output, copied PNGs)."""
        sets = [json.loads(p.read_text()) for p in (SCRIPT.parent / "screenshot-sets").glob("*.json")]
        owner = {n: own["tests"][i] for own in sets for mode, i in (("light", 0), ("dark", -1)) for n in own.get(mode, [])}
        test = lambda n: (by or {}).get(n) or owner.get(n) or owner.get(re.sub("-[2-8]$", "-1", n), "Suite/test")  # noqa: E731
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "xcrun").write_text('#!/bin/sh\n[ "$5" = "$RUNNER_TEMP/$(basename "$5")" ] && [ -d "$7" ]\n')
            (root / "xcrun").chmod(0o755)
            png = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg==")
            for bundle in ("QuickLog", "QuickLogDark", "WidgetEditor"):
                folder = root / f"quick-log-attachments-{bundle}"
                folder.mkdir()
                mine = [n for n in names if bundle == ("WidgetEditor" if test(n).endswith("/testQuickLogEditor") else
                                                      "QuickLogDark" if test(n).endswith("Dark") else "QuickLog")]
                shots = [(n, {"exportedFileName": f"{i}.png", "suggestedHumanReadableName": f"{n}_0_{i}.png",
                              "repetitionNumber": 2}) for i, n in enumerate(mine)]
                shots += [(n, {"exportedFileName": f"stale-{i}.png", "suggestedHumanReadableName": f"{n}_0_{i}.png"})
                          for i, n in enumerate(stale) if n in mine]
                for _, shot in shots:
                    (folder / shot["exportedFileName"]).write_bytes(png)
                (folder / "manifest.json").write_text(json.dumps(
                    [{"testIdentifier": f"{name}()", "attachments": [shot for n, shot in shots if test(n) == name]}
                     for name in sorted({test(n) for n, _ in shots})]))
            result = subprocess.run(["bash", str(SCRIPT), "extract", shard], capture_output=True, text=True,
                                    env=os.environ | {"PATH": f"{root}:{os.environ['PATH']}", "RUNNER_TEMP": directory,
                                                      "AREAS": self.AREAS, **env})
            return result.returncode, result.stdout + result.stderr, sorted(p.stem for p in (root / "quick-log-shots").glob("*.png"))

    def test_ships_each_named_picture_of_the_selected_areas_once(self):
        names = self.named(self.AREAS)
        self.assertGreater(len(names), 25)
        # Another area's picture and XCTest's own attachments stay behind; further pages of a named page 1 come along.
        extra = ["quick-log-light-3", "settings-dark", "growth-dark-2", "Screenshot", "quick-log-light-12"]
        self.assertEqual(self.export([*names, *extra]), (0, "", sorted([*names, "quick-log-light-3"])))
        # XCTest retry: only the last repetition counts (#401 run 50265498398).
        self.assertEqual(self.export(names, stale=names[:4]), (0, "", sorted(names)))
        self.assertEqual(self.export([], AREAS="none"), (0, "", []))

    def test_sharing_setup_requires_both_scanner_ax5_pictures(self):
        area = "SharingSetup"
        names = self.named(area)
        scanner = ("caregiver-ax-camera", "caregiver-ax-denied")
        self.assertTrue(set(scanner).issubset(names))
        self.assertEqual(self.export(names, AREAS=area), (0, "", sorted(names)))
        for lost in scanner:
            with self.subTest(lost=lost):
                code, log, copied = self.export([n for n in names if n != lost], AREAS=area)
                self.assertEqual((code, copied), (1, []))
                self.assertIn(f"::error::Screenshots (scripts/screenshot-sets): {lost} is missing.", log)

    def test_a_missing_or_repeated_picture_stops_the_job(self):
        names = self.named(self.AREAS)
        for lost in ("account-ax-delete", "quick-log-dark-1", "widget-quick-log-edit-light", "timeline-light-near-hour"):
            with self.subTest(lost=lost):
                code, log, copied = self.export([n for n in names if n != lost])
                self.assertEqual((code, copied), (1, []))
                self.assertIn(f"::error::Screenshots (scripts/screenshot-sets): {lost} is missing.", log)
        code, log, _ = self.export([*names, "account-light-signin", "quick-log-dark-2"])
        self.assertEqual(code, 1)
        self.assertIn("account-light-signin came twice, quick-log-dark-2 came twice.", log)
        # A picture another test took is no proof: a light test's dark one, or the editor's from the widget boards.
        by = {"timeline-dark-near-hour": "QuickLogScreenshotTests/testDayLineLight",
              "quick-log-dark-3": "QuickLogScreenshotTests/testTodayLight",
              "widget-quick-log-edit-light": "WidgetScreenshotTests/testWidgetBoards"}
        code, log, _ = self.export([*names, "quick-log-dark-3"], by=by)
        self.assertEqual(code, 1)
        for name, test in by.items():
            self.assertIn(f"{name} came from {test}, not ", log)
        # A gap; a page the plan names, `timeline` being another job's; a gap below one.
        for more, planned in ((["quick-log-light-4"], ""), ([], "quick-log-light-3,timeline-dark-2"),
                              (["quick-log-light-4"], "quick-log-light-4,save-failed-today-light-ax5-2")):
            code, log, _ = self.export([*names, *more], PLANNED=planned)
            self.assertEqual(code, 1)
            self.assertIn("(scripts/screenshot-sets): quick-log-light-3 is missing.", log)
        self.assertEqual(self.export([*names, "quick-log-light-3"], PLANNED="quick-log-light-3")[0], 0)

    def test_workflow_extracts_with_the_same_areas_it_ran(self):
        jobs = load_workflow(WORKFLOWS / "ci.yml")["jobs"]
        for shard in ("test", "screens"):
            steps = {step.get("name"): step for step in jobs[f"ci-ios-{shard}"]["steps"]}
            areas_from = "${{ needs.paths.outputs.%s_areas }}" % shard
            for name, command in (("Build and test simulator", shard), ("Extract synthetic screenshots", f"extract {shard}"),
                                  ("Export failure screenshots", f"failures {shard}")):
                self.assertEqual(steps[name]["run"], f"bash scripts/ci-ios.sh {command}")
                self.assertEqual(steps[name]["env"]["AREAS"], areas_from)


class QATourManifestTests(unittest.TestCase):
    def test_timer_capture_runs_in_own_path_gated_job(self):
        # Run 50480788287: capture inside ci-ios-screens hit the 70-min timeout after the full screens pass.
        jobs = load_workflow(WORKFLOWS / "ci.yml")["jobs"]
        scripts = WORKFLOWS.parent.parent / "scripts"
        tour = (scripts / "qa-tour.sh").read_text()
        self.assertNotIn("capture-feed-timer.sh", tour)
        self.assertNotIn("FRESH_TIMER_SIMULATOR", tour)
        capture = [name for name, job in jobs.items() for step in job.get("steps", [])
                   if "bash scripts/capture-feed-timer.sh" in step.get("run", "")]
        self.assertEqual(capture, ["ci-ios-timer"])
        job = jobs["ci-ios-timer"]
        self.assertIn("needs.paths.outputs.timer == 'true'", job["if"])
        self.assertIn("github.event_name == 'pull_request'", job["if"])
        self.assertEqual(job["permissions"], {"contents": "read"})
        script = (scripts / "capture-feed-timer.sh").read_text()
        self.assertIn('"${simulator_signing_args[@]}" build-for-testing', script)
        self.assertIn("check_app_group", script)
        self.assertIn('xcfail.py" 1 xcodebuild', script)  # #598: a red capture annotates its assertion.

    def test_required_ios_leaves_tour_to_dedicated_job(self):
        jobs = load_workflow(WORKFLOWS / "ci.yml")["jobs"]
        for shard in ("test", "screens"):
            build = next(step for step in jobs[f"ci-ios-{shard}"]["steps"] if step.get("name") == "Build and test simulator")
            self.assertNotIn("CAPTURE_QA_TOUR", build["env"])
        config = json.loads((WORKFLOWS.parent / "factory/qa-tour.json").read_text())
        self.assertEqual(config["modes"], ["light", "ax5"])
        self.assertEqual(config["paused"]["modes"], ["dark"])
        for job, part, modes in (("shipped", "shipped", None), ("light", "modes", "light"), ("ax5", "modes", "ax5")):
            run = next(step for step in jobs[f"qa-tour-{job}"]["steps"] if step.get("run") == "bash scripts/qa-tour.sh")
            self.assertEqual((run["env"]["QA_TOUR_PART"], run["env"].get("QA_TOUR_MODES")), (part, modes))
        self.assertNotIn("qa-tour-dark", jobs)

    def test_tour_status_bar_override_uses_values_simctl_accepts(self):
        # Main run 49973716778: `--batteryState unplugged` → "Invalid batteryState", exit 117 after a green tour.
        tour = (WORKFLOWS.parent.parent / "scripts" / "qa-tour.sh").read_text()
        states = re.findall(r"--batteryState (\S+)", tour)
        self.assertTrue(states)
        self.assertLessEqual(set(states), {"charging", "charged", "discharging"})

    def validate(self, change=lambda steps, out: None, split=False):
        steps = load_workflow(WORKFLOWS / "ci.yml")["jobs"]["qa-tour"]["steps"]
        validate = next(step for step in steps if step.get("name") == "Validate QA tour")
        merge = next(step for step in steps if step.get("name") == "Merge QA tour parts")
        repo = WORKFLOWS.parent.parent
        expected = [[s for path in sorted((repo / "QATour/steps").glob("*.json")) for s in json.loads(path.read_text())]]
        png = base64.b64decode(
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/"
            "ScLbtAAAAABJRU5ErkJggg=="
        )
        with tempfile.TemporaryDirectory() as directory:
            # Option B: the shipped and modes parts arrive as artifacts; job qa-tour merges them, then validates.
            out = Path(directory) / ("artifacts/qa-tour-shipped" if split else "qa-tour")
            out.mkdir(parents=True)
            summary = Path(directory) / "summary"
            rows = []
            for key in (key for group in expected for key in group):
                mode, name = key.split(":")
                row = {"mode": mode, "id": name, "status": "passed"}
                if name.startswith("privacy-"):
                    row.update(status="notCovered", reason="SpringBoard did not expose the card.")
                if not name.startswith("privacy-") or name == "privacy-today":
                    row["screenshot"] = f"{mode}-{name}.png"
                    (out / row["screenshot"]).write_bytes(png)
                if name.startswith("shortcut-"):
                    row["spokenReply"] = "Bottle saved."
                rows.append(row)
            change(rows, out)
            env, script = {}, validate["run"]
            if split:
                # One artifact per enabled mode (light, ax5). Only shipped flows run dark steps.
                for mode in ("light", "ax5"):
                    part = Path(directory) / f"artifacts/qa-tour-{mode}"
                    part.mkdir()
                    mine = [row for row in rows if row["mode"] == mode][::2]
                    for row in mine:
                        if row.get("screenshot"):
                            (out / row["screenshot"]).rename(part / row["screenshot"])
                    (part / "modes.json").write_text(json.dumps({"steps": mine}))
                    rows = [row for row in rows if row not in mine]
                rows = [row for row in rows if row["mode"] != "dark" or row["id"].startswith("tab-")]
                (Path(directory) / "bin").mkdir()
                gh = Path(directory) / "bin/gh"  # gh run download <run> -n <name> -D <dir>
                gh.write_text('#!/bin/sh\nmkdir -p "$7" && cp -R "$ARTIFACTS/$5/." "$7"\n')
                gh.chmod(0o755)
                env = {"PATH": f"{gh.parent}:{os.environ['PATH']}", "ARTIFACTS": str(out.parent), "RUN_ID": "1"}
                script = merge["run"] + "\n" + validate["run"]
            (out / "manifest.json").write_text(json.dumps({
                "version": 1, "caregiver": "Partner", "steps": rows,
            }))
            result = subprocess.run(
                ["bash", "-eo", "pipefail", "-c", script],
                cwd=repo, capture_output=True, text=True,
                env=os.environ | {"RUNNER_TEMP": directory, "GITHUB_STEP_SUMMARY": str(summary)} | env,
            )
            return result, summary.read_text() if summary.exists() else ""

    def test_merged_parts_validate_like_one_tour(self):
        # Coordinator 2026-12-18 option B: run 50419238343 stopped at 60 min before the modes; two parts, one validation.
        result, summary = self.validate(split=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("- passed:", summary)
        result, _ = self.validate(lambda steps, _: steps.remove(next(s for s in steps if s["mode"] == "light")), split=True)
        self.assertNotEqual(result.returncode, 0)  # An enabled mode's step went missing.
        result, _ = self.validate(lambda steps, _: steps.remove(next(s for s in steps if s["mode"] == "ax5")), split=True)
        self.assertNotEqual(result.returncode, 0)

    def test_accepts_failed_selector_with_screenshot_and_documented_privacy_gap(self):
        result, summary = self.validate(
            lambda steps, _: steps[0].update(status="failed", reason="Selector not found")
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("- failed: 1", summary)
        self.assertIn("- notCovered: 2", summary)

    def test_review_keeps_app_switcher_screenshots_for_pass_and_fail(self):
        for status, reason in (("passed", None), ("failed", "Card pixels do not match the cover.")):
            with self.subTest(status=status):
                result, _ = self.validate(
                    lambda steps, _: next(row for row in steps if row["id"] == "privacy-today").update(
                        status=status, reason=reason,
                    )
                )
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_rejects_missing_steps_evidence_and_unshipped_misclassification(self):
        for change in (
            lambda steps, _: steps.pop(),
            lambda steps, _: steps.append(steps[0]),
            lambda steps, out: (out / steps[0]["screenshot"]).unlink(),
            lambda steps, _: steps[0].update(status="notShipped", reason="Selector not found"),
            lambda steps, _: next(row for row in steps if row["id"].startswith("shortcut-")).pop("spokenReply"),
            lambda steps, _: next(row for row in steps if row["id"].startswith("privacy-")).pop("reason"),
            lambda steps, _: next(row for row in steps if row["id"] == "privacy-bottle").update(
                status="passed", reason=None,
            ),
        ):
            with self.subTest(change=change):
                result, _ = self.validate(change)
                self.assertNotEqual(result.returncode, 0)


class RequireXcodeTests(unittest.TestCase):
    def test_reads_all_version_output_so_xcodebuild_never_hits_a_closed_pipe(self):
        # Main #1488 run 50229502260: `xcodebuild -version | head -1` died on SIGPIPE (Broken pipe, exit 134).
        script = (Path(__file__).resolve().parents[1] / "scripts/require-xcode.sh").read_text()
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            developer = root / "Xcode_26.6.app/Contents/Developer"
            developer.mkdir(parents=True)
            (root / "require-xcode.sh").write_text(script.replace("/Applications/", f"{root}/"))
            for command, body in {
                "xcodebuild": "import sys, time\nprint('Xcode 26.6', flush=True)\ntime.sleep(0.3)\n"
                              "sys.stdout.write('Build version 17F00\\n' * 20000)\n",
                "xcrun": "print('26.6')\n",
            }.items():
                stub = root / command
                stub.write_text("#!/usr/bin/env python3\n" + body)
                stub.chmod(0o755)
            result = subprocess.run(["bash", str(root / "require-xcode.sh"), "26.6"], capture_output=True, text=True,
                                    env=os.environ | {"PATH": f"{root}:{os.environ['PATH']}", "DEVELOPER_DIR": str(developer)})
        self.assertEqual((result.returncode, result.stdout), (0, "Xcode 26.6, iOS SDK 26.6\n"), result.stderr)
