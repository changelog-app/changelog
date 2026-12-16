import base64
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest

from tests.test_assignment_isolation import WORKFLOWS, load_workflow


IOS = "com.apple.CoreSimulator.SimRuntime.iOS-"


def phone(name, number, available=True):
    return {
        "name": name,
        "udid": f"00000000-0000-0000-0000-{number:012d}",
        "isAvailable": available,
    }


class CIIOSSimulatorTests(unittest.TestCase):
    def run_build(self, *inventories, capture=False, boot_fails=False):
        steps = load_workflow(WORKFLOWS / "ci.yml")["jobs"]["ci-ios"]["steps"]
        build = next(step for step in steps if step.get("name") == "Build and test simulator")
        self.assertEqual(build["shell"], "bash")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for command, script in {
                "xcrun": """#!/usr/bin/env python3
import json
import os
import sys

if sys.argv[1:] == ["simctl", "list", "runtimes"]:
    print("iOS 26.10 (fixture runtime)")
elif sys.argv[1:] == ["simctl", "list", "devices", "available", "-j"]:
    count = int(open("polls").read()) if os.path.exists("polls") else 0
    with open("polls", "w") as log:
        log.write(str(count + 1))
    inventory = json.loads(os.environ["INVENTORIES"])[count]
    if inventory is None:
        sys.exit(1)
    print(json.dumps(inventory))
elif sys.argv[1:3] == ["simctl", "create"]:
    print("FRESH-UDID")
elif sys.argv[1:5] == ["simctl", "ui", "FRESH-UDID", "appearance"]:
    with open("build-args", "a") as log:
        print(f"appearance {sys.argv[5]}", file=log)
elif sys.argv[1:3] == ["simctl", "bootstatus"]:
    sys.exit(1 if os.environ.get("BOOT_FAILS") else 0)
elif sys.argv[1:3] == ["simctl", "delete"]:
    pass
else:
    sys.exit("Unexpected xcrun arguments")
""",
                "sleep": '#!/bin/sh\nprintf "%s\\n" "$@" >> delays\n',
                "xcodebuild": '#!/bin/sh\nprintf "%s\\n" "$@" >> build-args\n',
            }.items():
                stub = root / command
                stub.write_text(script)
                stub.chmod(0o755)
            result = subprocess.run(
                ["bash", "-eo", "pipefail", "-c", build["run"]],
                cwd=root, text=True, capture_output=True,
                env=os.environ | {
                    "PATH": f"{root}:{os.environ['PATH']}",
                    "INVENTORIES": json.dumps(inventories),
                    "CAPTURE_QUICK_LOG": str(capture).lower(), "RUNNER_TEMP": directory,
                    "GITHUB_OUTPUT": str(root / "output"),
                    **({"BOOT_FAILS": "1"} if boot_fails else {}),
                },
            )
            delays = (root / "delays").read_text().splitlines() if (root / "delays").exists() else []
            args = [a.replace(directory, "/runner-temp") for a in
                    ((root / "build-args").read_text().splitlines() if (root / "build-args").exists() else [])]
            return result, int((root / "polls").read_text()), delays, args

    def assert_build(self, args, device):
        self.assertEqual(args, [
            "-project", "Changelog.xcodeproj", "-scheme", "Changelog",
            "-destination", f"platform=iOS Simulator,id={device['udid']}",
            "CODE_SIGNING_ALLOWED=NO", "-skip-testing:QATour", "build", "test",
        ])

    def test_prefers_iphone_17_on_newest_matching_ios_runtime(self):
        preferred = phone("iPhone 17", 1)
        result, polls, delays, args = self.run_build({"devices": {
            IOS + "26-9": [phone("iPhone 17", 2)],
            IOS + "26-10": [phone("iPad Pro", 3), preferred],
            IOS + "27-0": [phone("iPhone 17", 4, available=False), phone("iPhone 18", 5)],
        }})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((polls, delays), (1, []))
        self.assert_build(args, preferred)
        self.assertIn(f"iPhone 17, iOS 26.10 ({preferred['udid']})", result.stdout)

    def test_pull_request_sets_simulator_appearance_before_each_capture_run(self):
        # #214: fresh-simulator app launch timed out, passed on rerun of the same SHA.
        result, _, _, args = self.run_build({"devices": {IOS + "26-10": [phone("iPhone 17", 1)]}}, capture=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        common = [
            "-project", "Changelog.xcodeproj", "-scheme", "Changelog", "-destination", "platform=iOS Simulator,id=FRESH-UDID",
            "CODE_SIGNING_ALLOWED=NO", "-parallel-testing-enabled", "NO", "-retry-tests-on-failure", "-test-iterations", "2",
        ]
        test = "QuickLogUITests/QuickLogScreenshotTests/testSyntheticQuickLogDark"
        # Build while the fresh simulator's first boot migrates data (~6 min, run 49653330748); test after boot.
        self.assertEqual(args, [
            *common[:7], "build-for-testing",
            "appearance light", *common, f"-skip-testing:{test}", "-skip-testing:QATour",
            "-resultBundlePath", "/runner-temp/QuickLog.xcresult", "test-without-building",
            "appearance dark", *common, f"-only-testing:{test}",
            "-resultBundlePath", "/runner-temp/QuickLogDark.xcresult", "test-without-building",
        ])

    def test_failed_background_boot_stops_before_any_test(self):
        result, _, _, args = self.run_build({"devices": {IOS + "26-10": [phone("iPhone 17", 1)]}}, capture=True,
                                            boot_fails=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(args[-1], "build-for-testing")

    def test_retries_then_uses_first_available_ios_iphone(self):
        fallback = phone("iPhone 16", 1)
        result, polls, delays, args = self.run_build(None, {"devices": {}}, {"devices": {
            "com.apple.CoreSimulator.SimRuntime.tvOS-27-0": [phone("iPhone 17", 2)],
            IOS + "26-5": [phone("iPad Pro", 3), fallback, phone("iPhone 17 Pro", 4)],
        }})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((polls, delays), (3, ["5", "10"]))
        self.assert_build(args, fallback)

    def test_fails_with_runtime_inventory_without_starting_build(self):
        result, polls, delays, args = self.run_build({}, {"devices": {}}, {
            "devices": {IOS + "26-10": [phone("iPad Pro", 1)]},
        })
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((polls, delays, args), (3, ["5", "10"], []))
        self.assertIn("No available iPhone simulator found after 3 attempts", result.stderr)
        self.assertIn("iOS 26.10 (fixture runtime)", result.stderr)


class QuickLogScreenshotExportTests(unittest.TestCase):
    shots = [f"{screen}-{mode}-1" for screen in ("quick-log", "timeline", "growth")
             for mode in ("light", "dark", "night", "ax")]
    shots += [f"quick-log-{mode}-{state}" for mode in ("light", "night") for state in
              ("idle", "nursing", "pumping", "both", "bottle-sheet", "pump-sheet", "pump-after-stop")]

    def export(self, names):
        steps = load_workflow(WORKFLOWS / "ci.yml")["jobs"]["ci-ios"]["steps"]
        export = next(step for step in steps if step.get("name") == "Extract synthetic Today, Timeline and Growth screenshots")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            stub = root / "xcrun"
            stub.write_text("""#!/bin/sh
case "$5:$7" in
    "$RUNNER_TEMP/QuickLog.xcresult:$RUNNER_TEMP/quick-log-attachments"|\
"$RUNNER_TEMP/QuickLogDark.xcresult:$RUNNER_TEMP/quick-log-attachments-dark") exit 0 ;;
    *) exit 1 ;;
esac
""")
            stub.chmod(0o755)
            png = base64.b64decode(
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/"
                "ScLbtAAAAABJRU5ErkJggg=="
            )
            for dark in (False, True):
                attachments = root / ("quick-log-attachments-dark" if dark else "quick-log-attachments")
                attachments.mkdir()
                by_test = {}
                selected = [name for name in names if ("-dark-" in name) == dark]
                for index, name in enumerate(selected):
                    filename = f"{index}.png"
                    (attachments / filename).write_bytes(png)
                    test = "testSyntheticQuickLogDark" if dark else "testSyntheticQuickLog"
                    if "-night-" in name:
                        test = "testSyntheticQuickLogNight"
                    by_test.setdefault(test, []).append({
                        "exportedFileName": filename, "suggestedHumanReadableName": f"{name}_0_{index}.png",
                    })
                (attachments / "manifest.json").write_text(json.dumps([
                    {"testIdentifier": f"QuickLogScreenshotTests/{test}()", "attachments": entries}
                    for test, entries in by_test.items()
                ]))
            result = subprocess.run(
                ["bash", "-eo", "pipefail", "-c", export["run"]],
                capture_output=True, text=True, env=os.environ | {
                    "PATH": f"{root}:{os.environ['PATH']}", "RUNNER_TEMP": directory,
                },
            )
            return result, sorted(path.name for path in (root / "quick-log-shots").glob("*.png"))

    def test_exports_all_numbered_pages_and_excludes_automatic_attachments(self):
        names = [*self.shots, "quick-log-dark-2", "timeline-ax-2", "growth-night-2"]
        result, exported = self.export([
            *reversed(names), "Screenshot", "quick-log-dark-10", "timeline-night-19", "growth-light-idle",
        ])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(exported, sorted(f"{name}.png" for name in names))

    def test_rejects_missing_or_duplicate_pages(self):
        for missing in self.shots:
            with self.subTest(missing=missing):
                result, _ = self.export([name for name in self.shots if name != missing])
                self.assertNotEqual(result.returncode, 0)
        for invalid in ("quick-log-night-3", "timeline-night-1", "growth-ax-3",
                        "quick-log-light-both", "quick-log-dark-pumping"):
            with self.subTest(invalid=invalid):
                result, _ = self.export([*self.shots, invalid])
                self.assertNotEqual(result.returncode, 0)


class WidgetSimulatorTests(unittest.TestCase):
    def run_widgets(self, groups):
        steps = load_workflow(WORKFLOWS / "ci.yml")["jobs"]["ci-ios"]["steps"]
        build = next(step for step in steps if step.get("id") == "widget-tests")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for command, script in {
                "xcrun": """#!/bin/sh
case "$2" in
    create) printf '%s\\n' "$3" ;;
    bootstatus) ;;
    ui|delete) printf '%s\\n' "$*" >> calls ;;
    --macho)
        [ "$1" = llvm-objdump ] && [ "$3" = "--arch=$(uname -m)" ] &&
            [ "$4 $5" = "--no-leading-headers --section=__TEXT,__entitlements" ] || exit 1
        printf '%s\\n' "$*" >> calls
        case "$6" in
            *.appex/ChangelogWidgets) cat widget.hex ;;
            *.app/Changelog) cat app.hex ;;
            *) exit 1 ;;
        esac ;;
    *) exit 1 ;;
esac
""",
                "xcodebuild": '#!/bin/sh\nprintf "%s %s\\n" "$TEST_RUNNER_WIDGET_APPEARANCE" "$*" >> calls\n',
                "codesign": '#!/bin/sh\n[ "$1" = --verify ] && printf "verify %s\\n" "$2" >> calls\n',
            }.items():
                stub = root / command
                stub.write_text(script)
                stub.chmod(0o755)
            for bundle, entitlements in zip(("app", "widget"), groups):
                plist = plistlib.dumps({
                    "com.apple.security.application-groups": entitlements,
                })
                rows = []
                for i in range(0, len(plist), 16):
                    words = [plist[j:j + 4] for j in range(i, min(i + 16, len(plist)), 4)]
                    hex_words = [word[::-1].hex() if len(word) == 4 else word.hex(" ") for word in words]
                    rows.append(f"{i:016x}\t{' '.join(hex_words)}\n")
                (root / f"{bundle}.hex").write_text("".join(rows))
            result = subprocess.run(
                ["bash", "-eo", "pipefail", "-c", build["run"]],
                cwd=root, capture_output=True, text=True, env=os.environ | {
                    "PATH": f"{root}:{os.environ['PATH']}", "RUNNER_TEMP": directory,
                    "SIM_TYPE": "fixture-phone", "SIM_RUNTIME": IOS + "26-10",
                    "GITHUB_STEP_SUMMARY": str(root / "summary"),
                },
            )
            return result, (root / "calls").read_text().splitlines()

    def test_builds_signed_once_and_uses_a_fresh_device_and_bundle_per_mode(self):
        self.assertEqual(
            next(step for step in load_workflow(WORKFLOWS / "ci.yml")["jobs"]["ci-ios"]["steps"]
                 if step.get("id") == "widget-tests")["env"]["TEST_RUNNER_FRESH_WIDGET_SIMULATOR"], "1"
        )
        group = ["group.com.kivarsha.changelog"]
        result, calls = self.run_widgets([group, group])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=", calls[0])
        self.assertTrue(calls[0].endswith("build-for-testing"))
        for i, bundle in enumerate(("Changelog.app", "Changelog.app/PlugIns/ChangelogWidgets.appex")):
            verify, embedded = calls[1 + i * 2:3 + i * 2]
            self.assertTrue(verify.startswith("verify "))
            self.assertTrue(verify.endswith(bundle))
            self.assertTrue(embedded.endswith(f"{bundle}/{Path(bundle).stem}"))
        for i, (mode, title) in enumerate((("light", "Light"), ("dark", "Dark"))):
            self.assertEqual(calls[5 + i * 2], f"simctl ui WidgetEvidence{title} appearance {mode}")
            test = calls[6 + i * 2]
            self.assertTrue(test.startswith(f"{mode} "))
            self.assertIn(f"id=WidgetEvidence{title}", test)
            self.assertIn("-only-testing:QuickLogUITests/WidgetScreenshotTests", test)
            self.assertTrue(test.endswith(f"/Widget{title}.xcresult test-without-building"))
        self.assertEqual(calls[-2:], ["simctl delete WidgetEvidenceLight", "simctl delete WidgetEvidenceDark"])

    def test_missing_app_group_stops_before_capture_and_deletes_both_devices(self):
        result, calls = self.run_widgets([["group.com.kivarsha.changelog"], []])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("ChangelogWidgets.appex lacks the widget App Group in its simulator entitlements", result.stdout)
        self.assertFalse(any("test-without-building" in call for call in calls))
        self.assertEqual(calls[-2:], ["simctl delete WidgetEvidenceLight", "simctl delete WidgetEvidenceDark"])


class WidgetScreenshotExportTests(unittest.TestCase):
    shots = {mode: [f"widget-home-{mode}", f"widget-lock-{mode}"] for mode in ("light", "dark")}

    def export(self, light, dark):
        steps = load_workflow(WORKFLOWS / "ci.yml")["jobs"]["ci-ios"]["steps"]
        export = next(step for step in steps if step.get("name") == "Extract synthetic Home and Lock Screen widget screenshots")
        artifact = next(step for step in steps if step.get("with", {}).get("name") == "widget-screenshots")
        self.assertEqual(artifact["with"]["if-no-files-found"], "error")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            stub = root / "xcrun"
            stub.write_text("""#!/bin/sh
case "$5:$7" in
    "$RUNNER_TEMP/WidgetLight.xcresult:$RUNNER_TEMP/widget-attachments-light"|\
"$RUNNER_TEMP/WidgetDark.xcresult:$RUNNER_TEMP/widget-attachments-dark") exit 0 ;;
    *) exit 1 ;;
esac
""")
            stub.chmod(0o755)
            png = base64.b64decode(
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/"
                "ScLbtAAAAABJRU5ErkJggg=="
            )
            for mode, names in (("light", light), ("dark", dark)):
                if names is None:
                    continue
                attachments = root / f"widget-attachments-{mode}"
                attachments.mkdir()
                rows = []
                for index, name in enumerate(names):
                    filename = f"{index}.png"
                    (attachments / filename).write_bytes(png)
                    rows.append({"exportedFileName": filename, "suggestedHumanReadableName": f"{name}_0_{index}.png"})
                (attachments / "manifest.json").write_text(json.dumps([
                    {"testIdentifier": "WidgetScreenshotTests/testSyntheticWidgets()", "attachments": rows},
                ]))
            result = subprocess.run(
                ["bash", "-eo", "pipefail", "-c", export["run"]],
                capture_output=True, text=True, env=os.environ | {
                    "PATH": f"{root}:{os.environ['PATH']}", "RUNNER_TEMP": directory,
                },
            )
            return result, sorted(path.name for path in (root / "widget-shots").glob("*.png"))

    def test_exports_only_four_named_pngs(self):
        result, exported = self.export(["Screenshot", *self.shots["light"]], self.shots["dark"])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(exported, sorted(f"{name}.png" for names in self.shots.values() for name in names))

    def test_rejects_missing_duplicate_or_wrong_appearance(self):
        dark = self.shots["dark"]
        for names in (None, [], dark[:-1], [*dark, dark[0]], [*dark, self.shots["light"][0]]):
            with self.subTest(names=names):
                result, _ = self.export(self.shots["light"], names)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Widget evidence blocked: WidgetDark", result.stdout)


class QATourManifestTests(unittest.TestCase):
    def test_required_ios_leaves_tour_to_dedicated_job(self):
        jobs = load_workflow(WORKFLOWS / "ci.yml")["jobs"]
        build = next(step for step in jobs["ci-ios"]["steps"] if step.get("name") == "Build and test simulator")
        self.assertEqual(build["run"].count("-skip-testing:QATour"), 2)
        self.assertNotIn("CAPTURE_QA_TOUR", build["env"])
        self.assertTrue(any(step.get("run") == "bash scripts/qa-tour.sh" for step in jobs["qa-tour"]["steps"]))

    def validate(self, change=lambda steps, out: None):
        steps = load_workflow(WORKFLOWS / "ci.yml")["jobs"]["qa-tour"]["steps"]
        validate = next(step for step in steps if step.get("name") == "Validate QA tour")
        repo = WORKFLOWS.parent.parent
        expected = json.loads((repo / "QATour/qa-tour-steps.json").read_text())
        png = base64.b64decode(
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/"
            "ScLbtAAAAABJRU5ErkJggg=="
        )
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "qa-tour"
            out.mkdir()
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
                    row["spokenReply"] = "Saved on this iPhone."
                rows.append(row)
            change(rows, out)
            (out / "manifest.json").write_text(json.dumps({
                "version": 1, "caregiver": "Partner", "steps": rows,
            }))
            result = subprocess.run(
                ["bash", "-eo", "pipefail", "-c", validate["run"]],
                cwd=repo, capture_output=True, text=True,
                env=os.environ | {"RUNNER_TEMP": directory, "GITHUB_STEP_SUMMARY": str(summary)},
            )
            return result, summary.read_text() if summary.exists() else ""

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
