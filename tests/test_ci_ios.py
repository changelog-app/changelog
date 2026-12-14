import base64
import json
import os
from pathlib import Path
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
    def run_build(self, *inventories):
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
else:
    sys.exit("Unexpected xcrun arguments")
""",
                "sleep": '#!/bin/sh\nprintf "%s\\n" "$@" >> delays\n',
                "xcodebuild": '#!/bin/sh\nprintf "%s\\n" "$@" > build-args\n',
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
                },
            )
            delays = (root / "delays").read_text().splitlines() if (root / "delays").exists() else []
            args = (root / "build-args").read_text().splitlines() if (root / "build-args").exists() else []
            return result, int((root / "polls").read_text()), delays, args

    def assert_build(self, args, device):
        self.assertEqual(args, [
            "-project", "Changelog.xcodeproj", "-scheme", "Changelog",
            "-destination", f"platform=iOS Simulator,id={device['udid']}",
            "CODE_SIGNING_ALLOWED=NO", "build", "test",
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
    def export(self, names):
        steps = load_workflow(WORKFLOWS / "ci.yml")["jobs"]["ci-ios"]["steps"]
        export = next(step for step in steps if step.get("name") == "Extract synthetic quick-log screenshots")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            attachments = root / "quick-log-attachments"
            attachments.mkdir()
            stub = root / "xcrun"
            stub.write_text("#!/bin/sh\nexit 0\n")
            stub.chmod(0o755)
            png = base64.b64decode(
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/"
                "ScLbtAAAAABJRU5ErkJggg=="
            )
            manifest = []
            for index, name in enumerate(names):
                filename = f"{index}.png"
                (attachments / filename).write_bytes(png)
                manifest.append({"exportedFileName": filename, "suggestedHumanReadableName": f"{name}_0_{index}.png"})
            (attachments / "manifest.json").write_text(json.dumps([{
                "testIdentifier": "QuickLogScreenshotTests/testSyntheticQuickLog()",
                "attachments": manifest,
            }]))
            result = subprocess.run(
                ["bash", "-eo", "pipefail", "-c", export["run"]],
                capture_output=True, text=True, env=os.environ | {
                    "PATH": f"{root}:{os.environ['PATH']}", "RUNNER_TEMP": directory,
                },
            )
            return result, sorted(path.stem for path in (root / "quick-log-screenshots").glob("*.png"))

    def test_exports_all_numbered_pages_and_excludes_automatic_attachments(self):
        names = ["quick-log-light-01", "quick-log-dark-01", "quick-log-dark-02", "quick-log-accessibility-01"]
        result, exported = self.export([*reversed(names), "Screenshot"])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(exported, sorted(names))

    def test_rejects_missing_or_duplicate_pages(self):
        for dark_pages in ([], ["quick-log-dark-02"], ["quick-log-dark-01"] * 2):
            with self.subTest(dark_pages=dark_pages):
                result, _ = self.export(["quick-log-light-01", "quick-log-accessibility-01", *dark_pages])
                self.assertNotEqual(result.returncode, 0)
