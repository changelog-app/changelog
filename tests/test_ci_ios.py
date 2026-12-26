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

from scripts.ci_paths import shares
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
elif sys.argv[1:4] == ["simctl", "ui", "00000000-0000-0000-0000-000000000001"] and sys.argv[4] in (
        "appearance", "increase_contrast"):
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
if [ "$TEST_RUNNER_QUICK_LOG_INCREASED_CONTRAST" = 1 ]; then
    echo "capture increased contrast" >> build-args
fi
if [ "$TEST_RUNNER_FRESH_WIDGET_SIMULATOR" = 1 ]; then
    echo "capture widgets" >> build-args
fi
if [ "$TEST_RUNNER_WIDGET_FACES" = 1 ]; then
    echo "capture faces${TEST_RUNNER_QA_TOUR_DIR:+ and redaction in ${TEST_RUNNER_QA_TOUR_DIR#"$RUNNER_TEMP/"}}" >> build-args
fi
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
            "-destination", f"platform=iOS Simulator,id={device['udid']}", "CODE_SIGNING_ALLOWED=NO", "build-for-testing",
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
        build = ["-project", "Changelog.xcodeproj", "-scheme", "Changelog", "-onlyUsePackageVersionsFromResolvedFile",
                 "-destination", f"platform=iOS Simulator,id={image['udid']}"]
        if shard == "screens":  # Ad-hoc signed so the widget extension gets its App Group (#313).
            build += ["-derivedDataPath", "/runner-temp/derived", "CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-",
                      "CODE_SIGN_STYLE=Manual", "DEVELOPMENT_TEAM="]
            checks = ["verify Changelog.app", "entitlements Changelog",
                      "verify ChangelogWidgets.appex", "entitlements ChangelogWidgets"]
        else:
            build, checks = build + ["CODE_SIGNING_ALLOWED=NO"], []
        common = [*build, "-parallel-testing-enabled", "NO", "-retry-tests-on-failure", "-test-iterations", "2"]
        # Build, then boot (booting during the build slowed it 2.6 → 11.6 min, run 50590962621); retried tests start
        # once the boot returned (the stub logs "tested before boot" otherwise), before the data migration ends.
        head = [*build, "build-for-testing", *checks]
        self.assertEqual(args[:len(head)], head)
        return common, args[len(head):]

    @staticmethod
    def area_tests(areas, dark):
        sets = [json.loads(p.read_text()) for p in (SCRIPT.parent / "screenshot-sets").glob("*.json")]
        return sorted({t for data in sets if areas == "all" or data["area"] in areas.split(",")
                       for t in data.get("tests", []) if t.endswith("Dark") == dark})

    def dark_pass(self, common, areas):
        return [*common, *(f"-only-testing:QuickLogUITests/{t}" for t in self.area_tests(areas, True)),
                "-resultBundlePath", "/runner-temp/QuickLogDark.xcresult", "test-without-building"]

    def test_test_shard_captures_light_then_dark_and_leaves_dark_ax_and_contrast_to_screens(self):
        # #214: fresh-simulator app launch timed out, passed on rerun of the same SHA.
        common, args = self.capture_args("test")
        dark_ax = "QuickLogUITests/QuickLogScreenshotTests/testSyntheticQuickLogDarkAX"
        contrast = "QuickLogUITests/QuickLogScreenshotTests/testSyntheticQuickLogIncreasedContrast"
        units = ["CoreAppTests"]
        # Unit tests alone first (review 2026-12-21 item 3): a Swift Testing failure ends the shard before UI tests.
        unit = [*common, *(f"-only-testing:{t}" for t in units),
                "-resultBundlePath", "/runner-temp/QuickLogUnit.xcresult", "test-without-building"]
        light = [
            "appearance light", *unit, *common, *(f"-skip-testing:{t}" for t in units), f"-skip-testing:{dark_ax}",
            f"-skip-testing:{contrast}", *(f"-skip-testing:QuickLogUITests/{t}" for t in self.area_tests("all", True)),
            "-skip-testing:QATour",
            "-resultBundlePath", "/runner-temp/QuickLog.xcresult", "test-without-building",
        ]
        self.assertEqual(args, [*light, "appearance dark", *self.dark_pass(common, "all"), "appearance light"])
        _, full = self.capture_args("test", AREAS="Settings", FULL="true")
        self.assertEqual(full, [*light, "appearance dark", *self.dark_pass(common, shares("all")[0]), "appearance light"])
        image = phone("iPhone 17", 1)
        result, _, _, failed = self.run_build({"devices": {IOS + "27-10": [image]}}, capture=True, shard="test",
                                              UNIT_FAILS="1", FAST_FAIL="true")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(failed[-len(unit) - 2:], ["appearance light", *unit, "appearance light"])
        self.assertIn("later tests did not run; this shard stopped.", result.stdout)  # Red without fast fail's own stop.
        result, _, _, failed = self.run_build({"devices": {IOS + "27-10": [image]}}, capture=True, shard="test",
                                              DARK_FAILS="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(failed[failed.index("appearance dark"):],
                         ["appearance dark", *self.dark_pass(common, "all"), "appearance light"])
        # After a pull request's first red round: a red unit pass hides neither the UI tests nor the dark ones.
        result, _, _, ran = self.run_build({"devices": {IOS + "27-10": [image]}}, capture=True, shard="test",
                                           UNIT_FAILS="1", DARK_FAILS="1", FAST_FAIL="false")
        self.assertEqual((result.returncode, ran), (65, failed))
        self.assertIn("::error::Tests failed: CoreAppTests.testRed, Dark.testRed.\n", result.stdout)
        self.assertNotIn("this shard stopped", result.stdout)
        # Any other exit is a crash or xcfail's own limit: stop, and say that the list may be short.
        result, _, _, ran = self.run_build({"devices": {IOS + "27-10": [image]}}, capture=True, shard="test",
                                           UNIT_FAILS="70", FAST_FAIL="false")
        self.assertEqual((result.returncode, ran[-len(unit) - 2:]), (70, ["appearance light", *unit, "appearance light"]))
        self.assertIn("::error::A test run ended early (exit 70), so later tests did not run; this shard stopped.", result.stdout)

    def test_pull_request_round_skips_the_tests_of_areas_its_paths_leave_out(self):
        # Owner test-time plan A (coordinator 2026-12-19): unit and app tests always; only changed areas capture.
        common, args = self.capture_args("test", AREAS="Backup,Settings")
        others = sorted((set(self.area_tests("all", False)) - set(self.area_tests("Backup,Settings", False)))
                        | set(self.area_tests("all", True)))
        self.assertIn("QuickLogScreenshotTests/testTodayLight", others)
        self.assertIn("TimerFailureTests/testTimerControlsPreserveFailedDiaperUntilRetry", others)
        skips = [a.removeprefix("-skip-testing:QuickLogUITests/") for a in args if a.startswith("-skip-testing:")]
        self.assertEqual(skips[-len(others) - 1:], [*others, "-skip-testing:QATour"])
        self.assertNotIn("QuickLogScreenshotTests/testSettingsLight", skips)
        self.assertIn("QuickLogScreenshotTests/testBackupExportDark", skips)
        self.assertEqual(args[args.index("appearance dark"):],
                         ["appearance dark", *self.dark_pass(common, "Backup,Settings"), "appearance light"])
        self.assertEqual(self.capture_args("test", AREAS="all"), self.capture_args("test"))
        self.assertNotIn("appearance dark", self.capture_args("test", AREAS="none")[1])

    def test_screens_shard_captures_dark_ax_then_dark_then_increased_contrast_then_widgets(self):
        # PR rounds when widget paths changed and no screens area ran: widgets first on a fresh simulator went red 3/3
        # on #491. Main full suite: the same without contrast (owner, #79 comment 7904776029).
        common, args = self.capture_args("screens", AREAS="none")
        dark_ax = "QuickLogUITests/QuickLogScreenshotTests/testSyntheticQuickLogDarkAX"
        contrast = "QuickLogUITests/QuickLogScreenshotTests/testSyntheticQuickLogIncreasedContrast"
        # Lock Screen face labels first (review 2026-12-21 item 1; #509), retried for a fresh-simulator launch
        # timeout (#214). Widgets last and once, never retried (a retry finds them placed); their SpringBoard
        # appearance switch left later launches light.
        self.assertEqual(args, [
            "appearance light", *self.faces(common), "appearance dark", *common, f"-only-testing:{dark_ax}",
            "-resultBundlePath", "/runner-temp/QuickLogDarkAX.xcresult", "test-without-building",
            *self.dark_pass(common, shares("all")[1]),
            "increase_contrast enabled", "capture increased contrast", *common, f"-only-testing:{contrast}",
            "-resultBundlePath", "/runner-temp/QuickLogContrast.xcresult", "test-without-building",
            "increase_contrast disabled", "appearance light",
            "capture widgets", *common[:-3], "-only-testing:QuickLogUITests/WidgetScreenshotTests/testSyntheticWidgets",
            "-resultBundlePath", "/runner-temp/Widget.xcresult", "test-without-building", "appearance light",
        ])
        start = args.index("increase_contrast enabled")
        contrast_pass = args[start:args.index("increase_contrast disabled") + 1]
        self.assertEqual(self.capture_args("screens", FULL="true"), (common, args[:start] + args[start + len(contrast_pass):]))

    @staticmethod
    def faces(common):
        # The tour's redaction steps skip without a folder (#631: nothing on a PR checked what hidden widgets speak).
        return ["capture faces and redaction in ci-ios-failure/widget-redaction", *common,
                "-only-testing:QuickLogUITests/WidgetScreenshotTests/testLockWidgetFaces",
                "-only-testing:QATour/ShippedFlowsTests/testRedactedWidgetsHidePrivateSpeech",
                "-resultBundlePath", "/runner-temp/WidgetFaces.xcresult", "test-without-building"]

    def test_pull_request_screens_shard_runs_its_area_share_then_widgets(self):
        # Balance (#491 round 4: 54 min of UI tests on ci-ios-test): its areas first, which also warm the simulator.
        common, args = self.capture_args("screens", AREAS="Backup,Settings")
        mine = self.area_tests("Backup,Settings", False)
        self.assertIn("QuickLogScreenshotTests/testSettingsLight", mine)
        self.assertIn("QuickLogScreenshotTests/testSettingsDark", self.area_tests("Backup,Settings", True))
        areas = [*common, *(f"-only-testing:QuickLogUITests/{t}" for t in mine),
                 "-resultBundlePath", "/runner-temp/QuickLog.xcresult", "test-without-building",
                 "appearance dark", *self.dark_pass(common, "Backup,Settings")]
        self.assertEqual(args, ["appearance light", *self.faces(common), *areas, "appearance light", "capture widgets",
                                *common[:-3], "-only-testing:QuickLogUITests/WidgetScreenshotTests/testSyntheticWidgets",
                                "-resultBundlePath", "/runner-temp/Widget.xcresult", "test-without-building", "appearance light"])
        self.assertEqual(self.capture_args("screens", AREAS="Backup,Settings", WIDGETS="false"),
                         (common, ["appearance light", *areas, "appearance light"]))

    def test_settings_run_on_the_test_shard_when_a_pull_request_runs_every_area_and_widgets(self):
        # 2026-12-25: only the shard changes. Each listed test still runs once, light and dark; widgets stay last.
        test, screens = shares("all", wide=True)
        _, one = self.capture_args("test", AREAS=test)
        _, two = self.capture_args("screens", AREAS=screens)
        def only(args):
            return [a.removeprefix("-only-testing:QuickLogUITests/") for a in args if a.startswith("-only-testing:QuickLogUITests/")]
        settings = [t for dark in (False, True) for t in self.area_tests("Settings", dark)]
        self.assertEqual(len(settings), 4)
        skipped = {a.removeprefix("-skip-testing:QuickLogUITests/") for a in one if a.startswith("-skip-testing:")}
        light = [t for t in self.area_tests("all", False) if t not in skipped]  # The test shard runs what it doesn't skip.
        self.assertEqual(sorted([*light, *only(one), *(t for t in only(two) if "Widget" not in t)]),
                         sorted([*self.area_tests("all", False), *self.area_tests("all", True)]))
        self.assertLessEqual(set(settings), {*light, *only(one)})
        self.assertEqual(only(two)[-1], "WidgetScreenshotTests/testSyntheticWidgets")

    def test_touched_ui_tests_run_first_in_their_own_pass(self):
        # Coordinator 2026-12-23: red UI rounds failed ~38 min into the shard. The test shard runs the touched tests it
        # owns right after the unit tests; dark ones and other areas' keep their place or stay skipped.
        ids = "QuickLogUITests/QuickLogScreenshotTests/"
        timer = "QuickLogUITests/TimerFailureTests/testTimerControlsPreserveFailedDiaperUntilRetry"
        first = f"{ids}testSettingsLight,{ids}testSettingsDark,{timer},{ids}testTodayLight"
        common, args = self.capture_args("test", AREAS="Backup,Settings", FIRST=first)
        unit, early = args.index("/runner-temp/QuickLogUnit.xcresult"), args.index("/runner-temp/QuickLogFirst.xcresult")
        # The timer test belongs to an area this round leaves out: skipped as before, never run first.
        self.assertEqual([a for a in args[unit:early] if a.startswith("-only-testing:")],
                         [f"-only-testing:{ids}testSettingsLight"])
        rest = args[early:args.index("/runner-temp/QuickLog.xcresult")]
        self.assertIn(f"-skip-testing:{ids}testSettingsLight", rest)
        self.assertIn(f"-skip-testing:{timer}", rest)
        self.assertEqual(self.capture_args("test", AREAS="Backup,Settings", FIRST=""),
                         self.capture_args("test", AREAS="Backup,Settings"))
        # Screens: touched light tests of its share first, the rest after; all touched → one call as before.
        mine = self.area_tests("Backup,Settings", False)
        common, args = self.capture_args("screens", AREAS="Backup,Settings", WIDGETS="false", FIRST=f"{ids}testSettingsLight")
        self.assertEqual(args[1:args.index("appearance dark")], [
            *common, f"-only-testing:{ids}testSettingsLight", "-resultBundlePath", "/runner-temp/QuickLogFirst.xcresult",
            "test-without-building", *common,
            *(f"-only-testing:QuickLogUITests/{t}" for t in mine if t != "QuickLogScreenshotTests/testSettingsLight"),
            "-resultBundlePath", "/runner-temp/QuickLog.xcresult", "test-without-building"])
        everything = ",".join(f"QuickLogUITests/{t}" for t in mine)
        self.assertEqual(self.capture_args("screens", AREAS="Backup,Settings", WIDGETS="false", FIRST=everything),
                         self.capture_args("screens", AREAS="Backup,Settings", WIDGETS="false"))

    def test_missing_app_group_stops_screens_before_any_test(self):
        for groups, bundle in (((GROUP, []), "ChangelogWidgets.appex"), (([], GROUP), "Changelog.app")):
            with self.subTest(bundle=bundle):
                result, _, _, args = self.run_build({"devices": {IOS + "27-10": [phone("iPhone 17", 1)]}},
                                                    capture=True, shard="screens", groups=groups)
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
            ("pull_request", "success", "skipped", True, {"WANT_SCREENS": "false"}),  # No screens area or widget path.
            ("pull_request", "success", "success", False, {"WANT_SCREENS": "false"}),
            ("pull_request", "skipped", "skipped", False, {"CORE": "failed"}),  # Red ci-core: no Mac, still red.
            ("merge_group", "success", "skipped", True, {}),
            ("merge_group", "failure", "skipped", False, {}),
        ):
            with self.subTest(event=event, test=test, screens=screens, extra=extra):
                result = subprocess.run(["bash", "-e", "-c", step["run"]], capture_output=True, text=True,
                                        env=os.environ | {"EVENT": event, "TEST": test, "SCREENS": screens} | extra)
                self.assertEqual(result.returncode == 0, ok, result.stdout)

    def test_failed_boot_stops_before_any_test(self):
        result, _, _, args = self.run_build({"devices": {IOS + "27-10": [phone("iPhone 17", 1)]}}, capture=True,
                                            boot_fails=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(args[-1], "build-for-testing")
        self.assertNotIn("test-without-building", args)
        result, _, _, args = self.run_build({"devices": {IOS + "27-10": [phone("iPhone 17", 1)]}}, capture=True,
                                            boot_fails=True, shard="screens")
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


class QuickLogScreenshotExportTests(unittest.TestCase):
    shots = [f"{screen}-{mode}-1" for screen in ("quick-log", "timeline", "growth")
             for mode in ("light", "dark", "ax")]
    shots += ["growth-light-2", "growth-dark-2"]
    shots += [f"quick-log-{mode}-{state}" for mode in ("light", "dark") for state in
              ("idle", "nursing", "pumping", "pumping-bottom", "both", "both-bottom",
               "bottle-sheet", "pump-sheet", "pump-after-stop")]
    shots += [f"quick-log-{mode}-save-failed" for mode in ("light", "dark")]
    shots += ["quick-log-ax-nursing", "quick-log-ax-both-bottom"]
    shots += ["quick-log-dark-ax-1", "timeline-dark-ax-1", "growth-dark-ax-1"]
    shots += ["quick-log-dark-ax-both-bottom", "quick-log-dark-ax-idle-bottom"]
    shots += [f"backup-{mode}-{screen}" for mode in ("light", "dark") for screen in ("export", "restore", "huckleberry")]
    # Named sets (#366 run 50159071357 dropped every Settings capture): scripts/screenshot-sets/*.json, name → mode.
    registry, areas = {}, {}
    for path in sorted((SCRIPT.parent / "screenshot-sets").glob("*.json")):
        data = json.loads(path.read_text())
        for mode, names in data.items():
            if mode not in ("area", "paths", "tests"):
                registry |= dict.fromkeys(names, mode)
                areas |= dict.fromkeys(names, data["area"])
    shots += sorted(registry)
    shots += ["quick-log-contrast-light-1", "quick-log-contrast-dark-1"]
    shots += [f"widget-{source}-{size}-{state}-{mode}" for source in ("home", "face")
              for size in ("small", "medium", "large")
              for state in ("idle", "running") for mode in ("light", "dark")]
    shots += [f"widget-home-small-volume-{mode}" for mode in ("light", "dark")]
    shots += ["widget-face-medium-dense-light", "widget-face-large-dense-dark"]
    shots += ["widget-face-small-redacted-light"]
    shots += [f"widget-{face}-redacted-{mode}" for face in ("face-large", "quick-log-small", "quick-log-medium")
              for mode in ("light", "dark")]
    shots += [f"widget-face-lock-{state}-{mode}"
              for state in ("idle", "running", "practice") for mode in ("light", "dark")]
    lock_compositions = [
        "widget-face-lock-gallery-light", "widget-face-lock-gallery-dark",
        "widget-face-lock-rows-light", "widget-face-lock-rows-dark",
        "widget-face-lock-placed-light", "widget-face-lock-placed-dark", "widget-face-lock-placed-ax5",
    ]
    small_hero_sizes = [f"widget-face-small-xxl-{length}-{mode}"
                        for length in ("short", "long") for mode in ("light", "dark")]
    care_times_boards = [f"widget-care-times-{state}-{mode}"
                         for state in ("short", "long") for mode in ("light", "dark")]
    shots += lock_compositions + small_hero_sizes + care_times_boards
    shots += [f"widget-quick-log-{size}-{state}-{mode}" for size in ("small", "medium")
              for state in ("idle", "running", "both", "two", "four") for mode in ("light", "dark")]
    shots += [f"widget-quick-log-{kind}-{mode}" for kind in ("edit", "board")
              for mode in ("light", "dark")]
    shots += [f"{screen}-{mode}-practice" for screen in ("quick-log", "timeline")
              for mode in ("light", "dark", "ax")]

    def area(self, name):
        """The per-area test that captures a light, AX or dark shot."""
        if name in self.areas:
            return self.areas[name]
        if name.endswith("-practice"):
            return "Practice"
        if name.endswith("-save-failed"):
            return "FailedSave"
        if name.startswith(("timeline-", "growth-")):
            return "Timeline"
        if name.startswith("backup-"):
            return "Backup"
        return "Today" if re.fullmatch(r"quick-log-(?:light|dark|ax)-\d+|quick-log-ax-.+", name) else "Timers"

    def bundle(self, name):
        if name in self.registry:
            mode = self.registry[name]
            return {"dark": "-QuickLogDark", "dark-ax": "-QuickLogDarkAX"}.get(
                mode, "-QuickLogContrast" if mode.startswith("contrast-") else "-QuickLog")
        if name in self.lock_compositions + self.small_hero_sizes + self.care_times_boards:
            return "-WidgetFaces"
        if name.startswith("widget-"):
            return "-Widget"
        if name.startswith(("quick-log-contrast-", "timeline-contrast-", "account-contrast-")):
            return "-QuickLogContrast"
        if "-dark-ax-" in name:
            return "-QuickLogDarkAX"
        if "-dark-" in name + "-":
            return "-QuickLogDark"
        return "-QuickLog"

    def export(self, names, script=SCRIPT, retry=False, screens=None, first=(), **env):
        jobs = load_workflow(WORKFLOWS / "ci.yml")["jobs"]
        for shard in ("test", "screens"):
            export = next(step for step in jobs[f"ci-ios-{shard}"]["steps"] if step.get("name") == "Extract synthetic screenshots")
            self.assertEqual(export["run"], f"bash scripts/ci-ios.sh extract {shard}")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            stub = root / "xcrun"
            stub.write_text("""#!/bin/sh
case "$5:$7" in
    "$RUNNER_TEMP/QuickLog.xcresult:$RUNNER_TEMP/quick-log-attachments-QuickLog"|\
"$RUNNER_TEMP/QuickLogDark.xcresult:$RUNNER_TEMP/quick-log-attachments-QuickLogDark"|\
"$RUNNER_TEMP/QuickLogContrast.xcresult:$RUNNER_TEMP/quick-log-attachments-QuickLogContrast"|\
"$RUNNER_TEMP/QuickLogDarkAX.xcresult:$RUNNER_TEMP/quick-log-attachments-QuickLogDarkAX"|\
"$RUNNER_TEMP/Widget.xcresult:$RUNNER_TEMP/quick-log-attachments-Widget"|\
"$RUNNER_TEMP/WidgetFaces.xcresult:$RUNNER_TEMP/quick-log-attachments-WidgetFaces"|\
"$RUNNER_TEMP/QuickLogFirst.xcresult:$RUNNER_TEMP/quick-log-attachments-QuickLogFirst") exit 0 ;;
    *) exit 1 ;;
esac
""")
            stub.chmod(0o755)
            png = base64.b64decode(
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/"
                "ScLbtAAAAABJRU5ErkJggg=="
            )
            def bundle(name):  # Touched tests ran first (coordinator 2026-12-23): their own result bundle.
                return "-QuickLogFirst" if name in first and self.bundle(name) == "-QuickLog" else self.bundle(name)
            if first:
                (root / "QuickLogFirst.xcresult").mkdir()
            for suffix in ("-QuickLog", "-QuickLogDarkAX", "-QuickLogDark", "-QuickLogContrast", "-Widget",
                           "-WidgetFaces", "-QuickLogFirst"):
                attachments = root / f"quick-log-attachments{suffix}"
                attachments.mkdir()
                by_test = {}
                selected = [name for name in names if bundle(name) == suffix]
                for index, name in enumerate(selected):
                    filename = f"{index}.png"
                    (attachments / filename).write_bytes(png)
                    test = {
                        "-QuickLogDark": f"test{self.area(name)}Dark",
                        "-QuickLogContrast": "testSyntheticQuickLogIncreasedContrast",
                        "-QuickLog": f"test{self.area(name)}Light",
                        "-QuickLogFirst": f"test{self.area(name)}Light",
                        "-QuickLogDarkAX": "testSyntheticQuickLogDarkAX",
                        "-Widget": "testSyntheticWidgets",
                        "-WidgetFaces": "testLockWidgetFaces",
                    }[suffix]
                    if name.startswith("backup-"):
                        _, mode, screen, *_ = name.split("-")
                        test = f"testBackup{screen.title()}{mode.title()}"
                    if name.startswith("caregiver-real-ax-"):
                        test = "testRealJournalSharingAX5Light"
                    if name in ("caregiver-ax-camera", "caregiver-ax-denied"):
                        test = "testCaregiverScannerAX5Light"
                    by_test.setdefault(test, []).append({
                        "exportedFileName": filename, "suggestedHumanReadableName": f"{name}_0_{index}.png",
                    })
                if retry:  # Iteration 1 failed after capturing; iteration 2 passed (#401 run 50265498398).
                    for entries in by_test.values():
                        stale = [{**e, "exportedFileName": f"stale-{e['exportedFileName']}", "repetitionNumber": 1}
                                 for e in entries]
                        for e in stale:
                            (attachments / e["exportedFileName"]).write_bytes(png)
                        entries[:] = stale + [{**e, "repetitionNumber": 2} for e in entries]
                (attachments / "manifest.json").write_text(json.dumps([
                    {"testIdentifier": f"{'WidgetScreenshotTests' if 'Widget' in test else 'QuickLogScreenshotTests'}/{test}()",
                     "attachments": entries}
                    for test, entries in by_test.items()
                ]))
            results = [subprocess.run(
                ["bash", str(script), "extract", shard],
                capture_output=True, text=True, env=os.environ | {
                    "PATH": f"{root}:{os.environ['PATH']}", "RUNNER_TEMP": directory, "FULL": "true", **env,
                    **(screens or {} if shard == "screens" else {}),
                },
            ) for shard in ("test", "screens")]
            result = next((r for r in results if r.returncode), results[0])
            return result, sorted(path.name for path in (root / "quick-log-shots").glob("*.png"))

    # Screens as a PR widget round with no area: dark-AX, screens share dark, contrast, widgets. With FULL on the test
    # shard every set is expected, contrast included (the main full suite drops contrast: test_full_suite_skips_contrast).
    WARM = {"FULL": "", "AREAS": "none", "WIDGETS": "true"}

    def test_full_suite_skips_contrast(self):
        # Owner, #79 comment 7904776029: no contrast captures in the main full suite; stray ones are ignored.
        contrast = [n for n in self.shots if self.bundle(n) == "-QuickLogContrast"]
        self.assertEqual(len(contrast), 4)
        rest = [n for n in self.shots if n not in contrast]
        for names in (rest, self.shots):
            result, exported = self.export(names)
            self.assertEqual((result.returncode, exported), (0, sorted(f"{n}.png" for n in rest)))

    def test_pages_of_touched_tests_run_first_still_ship(self):
        # Coordinator 2026-12-23: the QuickLogFirst pass merges into the QuickLog pages; the sets still demand each one.
        names = [n for n in self.shots if self.bundle(n) != "-QuickLogContrast"]
        first = [n for n in names if self.bundle(n) == "-QuickLog" and self.area(n) == "Today"]
        self.assertGreater(len(first), 3)
        result, exported = self.export(names, first=first)
        self.assertEqual((result.returncode, exported), (0, sorted(f"{n}.png" for n in names)), result.stderr)
        result, _ = self.export([n for n in names if n != first[0]], first=first[1:])
        self.assertNotEqual(result.returncode, 0)  # A page lost in either pass blocks.

    def test_exports_all_numbered_pages_and_excludes_automatic_attachments(self):
        names = [*self.shots, "quick-log-dark-2", "timeline-ax-2", "growth-dark-3"]
        result, exported = self.export([
            *reversed(names), "Screenshot", "quick-log-dark-10", "timeline-dark-19", "growth-light-idle",
        ], screens=self.WARM)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(exported, sorted(f"{name}.png" for name in names))

    def test_a_new_set_is_one_file_and_bad_sets_block(self):
        # Owner 2026-12-18: 10 of 14 merge-main conflicts hit this file or ci-ios.sh; a set is now one file.
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            shutil.copy(SCRIPT, root / "ci-ios.sh")
            shutil.copy(SCRIPT.with_name("app-group.sh"), root)
            shutil.copy(SCRIPT.with_name("ci_paths.py"), root)
            shutil.copytree(SCRIPT.parent / "screenshot-sets", root / "screenshot-sets")
            new = root / "screenshot-sets" / "caregivers.json"
            new.write_text(json.dumps({"area": "Settings", "light": ["caregiver-invite"], "dark": ["caregiver-invite-dark"]}))
            self.registry = {**type(self).registry, "caregiver-invite": "light", "caregiver-invite-dark": "dark"}
            self.areas = {**type(self).areas, "caregiver-invite": "Settings", "caregiver-invite-dark": "Settings"}
            result, exported = self.export([*self.shots, "caregiver-invite", "caregiver-invite-dark"], script=root / "ci-ios.sh",
                                           screens=self.WARM)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("caregiver-invite-dark.png", exported)
            result, _ = self.export([*self.shots, "caregiver-invite"], script=root / "ci-ios.sh")  # Dark capture missing.
            self.assertNotEqual(result.returncode, 0)
            for bad in ({"area": "Settings", "sepia": ["caregiver-invite"]}, {"area": "Settings", "light": ["settings-gear"]},
                        {"area": "Settings", "light": ["Caregiver Invite"]}, {"light": ["caregiver-invite"]},
                        {"area": "Settings", "paths": "App/"},
                        # A new area names its light and dark captures, else a selected area could ship none.
                        {"area": "Caregivers", "tests": ["QuickLogScreenshotTests/testCaregiversLight"]},
                        {"area": "Caregivers", "light": ["caregiver-invite"]}):
                with self.subTest(bad=bad):
                    new.write_text(json.dumps(bad))
                    result, _ = self.export(self.shots, script=root / "ci-ios.sh")
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("scripts/screenshot-sets", result.stdout)

    def test_retried_test_ships_only_its_passing_iteration(self):
        result, exported = self.export(self.shots, retry=True, screens=self.WARM)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(exported, sorted(f"{name}.png" for name in self.shots))

    def test_rejects_missing_or_duplicate_pages(self):
        for missing in self.shots:
            with self.subTest(missing=missing):
                result, _ = self.export([name for name in self.shots if name != missing], screens=self.WARM)
                self.assertNotEqual(result.returncode, 0)
        for invalid in ("quick-log-dark-3", "timeline-dark-1", "growth-ax-3",
                        "quick-log-light-both-bottom", "quick-log-dark-pumping-bottom",
                        "quick-log-light-both", "quick-log-dark-pumping", "quick-log-dark-save-failed",
                        "quick-log-contrast-light-1", "quick-log-contrast-dark-2", "backup-dark-export", "account-ax-delete",
                        "settings-dark", "widget-home-medium-running-dark", "widget-face-large-dense-dark",
                        "widget-home-small-practice-light", "widget-home-medium-practice-dark",
                        "widget-face-medium-dense-dark", "widget-quick-log-medium-both-dark",
                        "widget-quick-log-large-idle-light"):
            with self.subTest(invalid=invalid):
                result, _ = self.export([*self.shots, invalid], screens=self.WARM)
                self.assertNotEqual(result.returncode, 0)

    def test_bands_screen_sets_pair_light_and_dark_in_the_same_area(self):
        for prefix in ("settings-customize-", "estimate-light-details-", "caregiver-", "log-sheets-"):
            light = [name for name, mode in self.registry.items() if mode == "light" and name.startswith(prefix)]
            self.assertTrue(light, prefix)
            for name in light:
                with self.subTest(name=name):
                    dark = name.replace("-light", "-dark")
                    self.assertEqual(self.registry.get(dark), "dark")
                    self.assertEqual(self.areas[dark], self.areas[name])

    def test_pull_request_round_expects_each_shards_area_share_and_widgets(self):
        # PR rounds capture changed areas light + dark, each shard its share. Widgets follow areas or the warm-up.
        def selected(*areas):
            return [n for n in self.shots if self.bundle(n) in ("-QuickLog", "-QuickLogDark") and self.area(n) in areas]
        mine, today = selected("Settings", "Backup"), selected("Today")
        widgets = [n for n in self.shots if n.startswith("widget-")]
        warm = [n for n in self.shots if self.bundle(n) in ("-QuickLogDarkAX", "-QuickLogContrast")
                or (self.bundle(n) == "-QuickLogDark" and self.area(n) in shares("all")[1].split(","))]
        self.assertTrue(any(n.startswith("account-ax-") for n in mine) and any("-dark" in n for n in mine))
        self.assertTrue(today and warm and widgets)
        pr = {"FULL": "", "AREAS": "Today", "screens": {"AREAS": "Backup,Settings", "WIDGETS": "true"}}
        result, exported = self.export([*mine, *today, *widgets], **pr)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(exported, sorted(f"{name}.png" for name in mine + today + widgets))
        result, exported = self.export([*self.shots], **pr)  # Other areas' and warm-up captures are ignored.
        self.assertEqual((result.returncode, exported), (0, sorted(f"{name}.png" for name in mine + today + widgets)))
        for missing in ("settings-dark", "account-ax-signin", "backup-light-restore", today[0], widgets[0],
                        "widget-quick-log-medium-redacted-dark", *self.lock_compositions,
                        *self.small_hero_sizes, *self.care_times_boards):
            with self.subTest(missing=missing):
                result, _ = self.export([n for n in mine + today + widgets if n != missing], **pr)
                self.assertNotEqual(result.returncode, 0)
        # Every area plus widgets: Settings moves to the test shard, and every light, dark and AX capture still ships.
        test, screens = shares("all", wide=True)
        everything = [n for n in self.shots if self.bundle(n) in ("-QuickLog", "-QuickLogDark")] + widgets
        moved = {"FULL": "", "AREAS": test, "screens": {"AREAS": screens, "WIDGETS": "true"}}
        result, exported = self.export(self.shots, **moved)
        self.assertEqual((result.returncode, exported), (0, sorted(f"{name}.png" for name in everything)))
        result, _ = self.export([n for n in self.shots if n != "settings-dark"], **moved)
        self.assertNotEqual(result.returncode, 0)
        no_widgets = {**pr, "screens": {"AREAS": "Backup,Settings", "WIDGETS": "false"}}
        result, exported = self.export([*mine, *today], **no_widgets)
        self.assertEqual((result.returncode, exported), (0, sorted(f"{name}.png" for name in mine + today)))
        widget_only = {"FULL": "", "AREAS": "none", "screens": {"AREAS": "none", "WIDGETS": "true"}}
        result, exported = self.export([*warm, *widgets], **widget_only)
        self.assertEqual((result.returncode, exported), (0, sorted(f"{name}.png" for name in warm + widgets)))
        result, _ = self.export(widgets, **widget_only)
        self.assertNotEqual(result.returncode, 0)

    def test_rejects_duplicate_ax_both_running_screenshot(self):
        result, _ = self.export([*self.shots, "quick-log-ax-both-bottom"])
        self.assertNotEqual(result.returncode, 0)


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
        self.assertEqual(SCRIPT.read_text().count("-skip-testing:QATour"), 1)  # Merge groups compile only.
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
