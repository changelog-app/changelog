import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
GROUP = "group.com.kivarsha.changelog"
# Fake xcodebuild/codesign: archive → bundles, export → IPA, codesign -d → entitlements recorded at signing
# time unless STUB_DROP names a bundle (export signed it without the App Group).
XCODEBUILD = r'''#!/usr/bin/env python3
import json, os, pathlib, sys, zipfile
args, log = sys.argv[1:], pathlib.Path(os.environ["STUB_LOG"])
with log.open("a") as f: f.write("xcodebuild " + " ".join(args) + "\n")
if "archive" in args:
    app = pathlib.Path(args[args.index("-archivePath") + 1], "Products/Applications/Changelog.app")
    (app / "PlugIns/ChangelogWidgets.appex").mkdir(parents=True)
    if os.environ.get("STUB_CONTROLS"):
        (app / "PlugIns/ChangelogControls.appex").mkdir(parents=True)
elif "-showBuildSettings" in args:
    targets = (("Changelog", "Changelog.app", {"CODE_SIGN_ENTITLEMENTS": "Shared/CareWidgets.entitlements"}),
               ("ChangelogWidgets", "ChangelogWidgets.appex", {"CODE_SIGN_ENTITLEMENTS": "Shared/CareWidgets.entitlements"}),
               ("ChangelogControls", "ChangelogControls.appex",
                {"CODE_SIGN_ENTITLEMENTS": "Shared/CareWidgets.entitlements"} if os.environ.get("STUB_CONTROLS") else {}))
    # Like Xcode: a scheme lists only its own target; embedded extensions need -alltargets (run 49663261222).
    print(json.dumps([{"target": t, "buildSettings": {"FULL_PRODUCT_NAME": n, **e}}
                      for t, n, e in (targets if "-alltargets" in args else targets[:1])]))
elif "-exportArchive" in args:
    out = pathlib.Path(args[args.index("-exportPath") + 1]); out.mkdir(parents=True)
    with zipfile.ZipFile(out / "Changelog.ipa", "w") as z:
        z.writestr("Payload/Changelog.app/PlugIns/ChangelogWidgets.appex/x", "")
        if os.environ.get("STUB_CONTROLS"):
            z.writestr("Payload/Changelog.app/PlugIns/ChangelogControls.appex/x", "")
'''
CODESIGN = r'''#!/usr/bin/env python3
import os, pathlib, sys
args, log = sys.argv[1:], pathlib.Path(os.environ["STUB_LOG"])
with log.open("a") as f: f.write("codesign " + " ".join(args) + "\n")
if "-d" in args:
    name = pathlib.Path(args[-1]).name
    if name != os.environ.get("STUB_DROP"):
        sys.stdout.write(pathlib.Path("Shared/CareWidgets.entitlements").read_text())
'''


class TestFlightUploadTests(unittest.TestCase):
    def run_upload(self, drop="", controls=False):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name, body in (("xcodebuild", XCODEBUILD), ("codesign", CODESIGN), ("xcodegen", "#!/bin/sh\n")):
                (root / name).write_text(body)
                (root / name).chmod(0o755)
            log = root / "log"
            result = subprocess.run(["bash", "scripts/testflight-upload.sh"], cwd=ROOT, capture_output=True, text=True,
                                    env=os.environ | {"PATH": f"{root}:{os.environ['PATH']}", "RUNNER_TEMP": directory,
                                                      "STUB_LOG": str(log), "STUB_DROP": drop, "ASC_KEY_ID": "ABCDEFGHIJ",
                                                      "STUB_CONTROLS": "1" if controls else "",
                                                      "ASC_ISSUER_ID": "0" * 8 + "-0000-0000-0000-" + "0" * 12,
                                                      "ASC_KEY_P8": "synthetic", "TEAM_ID": "ABCDEFGHIJ",
                                                      "BUILD_NUMBER": "7"})
            return result, log.read_text().splitlines()

    def test_archive_keeps_app_group_and_upload_checks_signed_ipa(self):
        result, calls = self.run_upload()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        signs = [c for c in calls if c.startswith("codesign --force")]
        self.assertEqual([c.rsplit("/", 1)[1] for c in signs], ["ChangelogWidgets.appex", "Changelog.app"])
        self.assertTrue(all("--entitlements Shared/CareWidgets.entitlements" in c for c in signs))
        exports = [c for c in calls if "-exportArchive" in c]
        self.assertEqual([c.rsplit("export-", 1)[1].split()[0] for c in exports], ["export", "upload"])
        self.assertIn(f"Changelog.app/PlugIns/ChangelogWidgets.appex application-groups: {GROUP}", result.stdout)

    def test_every_extension_signed_with_an_app_group_is_checked(self):
        # #267 plan: the Controls extension reads the App Group too once it has entitlements.
        result, _ = self.run_upload(controls=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"Changelog.app/PlugIns/ChangelogControls.appex application-groups: {GROUP}", result.stdout)
        result, calls = self.run_upload(drop="ChangelogControls.appex", controls=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse([c for c in calls if "export-upload" in c])

    def test_widget_without_app_group_stops_before_upload(self):
        # #266 widgets read the App Group snapshot; an unsigned archive used to drop the entitlement silently.
        for bundle in ("ChangelogWidgets.appex", "Changelog.app"):
            result, calls = self.run_upload(drop=bundle)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(f"is signed without App Group {GROUP}", result.stdout)
            self.assertFalse([c for c in calls if "export-upload" in c])


if __name__ == "__main__":
    unittest.main()
