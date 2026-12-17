import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from tests.test_assignment_isolation import load_workflow

ROOT = Path(__file__).resolve().parents[1]
URL = "https://synthetic-project.supabase.co"
KEY = "sb_publishable_test"
APP = "Changelog.app"
WIDGET = "ChangelogWidgets.appex"
CONTROLS = "ChangelogControls.appex"
CONTROLS_ID = "com.kivarsha.changelog.controls"
APP_GROUP = "group.com.kivarsha.changelog"
GROUP = "com.apple.security.application-groups"
APPLE = "com.apple.developer.applesignin"
PUSH = "aps-environment"

# Simulate Xcode's separate archive and distribution signatures. Mutations apply only at export.
XCODEBUILD = r'''#!/usr/bin/env python3
import json, os, plistlib, sys, zipfile
from pathlib import Path
args = sys.argv[1:]
with open("calls", "a") as f: print(json.dumps(["xcodebuild", *args]), file=f)
targets = json.loads(os.environ["TARGET_ENTITLEMENTS"])
if "archive" in args:
    app = Path(args[args.index("-archivePath") + 1], "Products/Applications/Changelog.app")
    (app / "PlugIns/ChangelogWidgets.appex").mkdir(parents=True)
    if os.environ["EMBED_CONTROLS"] == "true":
        (app / "PlugIns/ChangelogControls.appex").mkdir()
elif "-showBuildSettings" in args:
    print(json.dumps([{"buildSettings": {"FULL_PRODUCT_NAME": name, "CODE_SIGN_ENTITLEMENTS": ent}}
                      for name, ent in targets.items() if "-alltargets" in args or name == "Changelog.app"]))
elif "-exportArchive" in args:
    if error := os.environ.get("EXPORT_ERROR"):
        print(error, file=sys.stderr)
        sys.exit(70)
    export = Path(args[args.index("-exportPath") + 1]); export.mkdir()
    options = plistlib.loads(Path(args[args.index("-exportOptionsPlist") + 1]).read_bytes())
    assert options["destination"] == "export" and options["testFlightInternalTestingOnly"]
    app = Path(args[args.index("-archivePath") + 1], "Products/Applications/Changelog.app")
    settings = dict(line.split(" = ") for line in Path("config-at-generation").read_text().splitlines())
    info = plistlib.loads(Path(os.environ["APP_INFO_PLIST"]).read_bytes())
    for k, v in info.items():
        if isinstance(v, str) and v.startswith("$(") and v.endswith(")"):
            info[k] = settings.get(v[2:-1], "").split("//", 1)[0].replace("$()", "")
    info.update(CFBundleIdentifier="com.kivarsha.changelog", CFBundleVersion="7", CFBundleShortVersionString="1.2.3")
    def update(d, changes):
        for k, v in changes.items():
            if v is None: d.pop(k, None)
            else: d[k] = v
    update(info, json.loads(os.environ["INFO_CHANGES"]))
    with zipfile.ZipFile(export / "Inspected.ipa", "w") as z:
        plist = plistlib.dumps(info, fmt=plistlib.FMT_BINARY)
        if os.environ.get("MALFORMED_INFO"):
            plist = b'<?xml version="1.0"?><plist><dict><' + settings["CHANGELOG_SYNC_KEY"].encode()
        z.writestr("Payload/Changelog.app/Info.plist", plist)
        for sig in app.rglob("signature"):
            if sig.parent.name == os.environ.get("OMIT_BUNDLE"): continue
            ents = plistlib.loads(sig.read_bytes())
            update(ents, json.loads(os.environ["ENT_CHANGES"]).get(sig.parent.name, {}))
            z.writestr("Payload/" + str(sig.relative_to(app.parent)), plistlib.dumps(ents))
    if os.environ.get("EXTRA_IPA"): (export / "Duplicate.ipa").touch()
'''
CODESIGN = r'''#!/usr/bin/env python3
import json, pathlib, sys
args = sys.argv[1:]
with open("calls", "a") as f: print(json.dumps(["codesign", *args]), file=f)
sig = pathlib.Path(args[-1], "signature")
if "-d" in args:
    sys.stdout.buffer.write(sig.read_bytes())
else:
    sig.write_bytes(pathlib.Path(args[args.index("--entitlements") + 1]).read_bytes())
'''
XCRUN = r'''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
with open("calls", "a") as f: print(json.dumps(["xcrun", *sys.argv[1:]]), file=f)
assert Path(os.environ["API_PRIVATE_KEYS_DIR"], "AuthKey_ABCDEFGHIJ.p8").is_file()
assert Path(sys.argv[sys.argv.index("--upload-package") + 1]).is_file()
if os.environ.get("FAIL_ALTOOL"):
    print(sys.argv, file=sys.stderr)
    print(os.environ.get("ALTOOL_ERROR", ""), file=sys.stderr)
    sys.exit(3)
'''


class TestFlightUploadTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.targets = load_workflow(ROOT / "project.yml")["targets"]

    def run_upload(self, *, ent=None, info=None, **extra):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in ("App", "Widgets", "Shared", "scripts"):
                (root / name).symlink_to(ROOT / name, target_is_directory=True)
            (root / "Config").mkdir()
            unzip = f'#!/bin/sh\nprintf "%s" "$2" > inspected-ipa\nexec "{shutil.which("unzip")}" "$@"\n'
            for name, body in (("xcodebuild", XCODEBUILD), ("codesign", CODESIGN), ("xcrun", XCRUN), ("unzip", unzip),
                               ("xcodegen", "#!/bin/sh\ncp Config/Sync.xcconfig config-at-generation\n")):
                (root / name).write_text(body)
                (root / name).chmod(0o755)
            env = os.environ | {
                "PATH": f"{root}:{os.environ['PATH']}", "RUNNER_TEMP": directory,
                "ASC_KEY_ID": "ABCDEFGHIJ", "ASC_ISSUER_ID": "00000000-0000-0000-0000-000000000000",
                "ASC_KEY_P8": "synthetic", "TEAM_ID": "ABCDEFGHIJ", "BUILD_NUMBER": "7",
                "SUPABASE_URL": URL, "SUPABASE_PUBLISHABLE_KEY": KEY, "ASC_APP_ID": "123456789",
                "ENT_CHANGES": json.dumps(ent or {}), "INFO_CHANGES": json.dumps(info or {}),
                "EMBED_CONTROLS": json.dumps(
                    {"target": "ChangelogControls", "embed": True} in self.targets["Changelog"]["dependencies"]
                ),
                "APP_INFO_PLIST": self.targets["Changelog"]["settings"]["base"]["INFOPLIST_FILE"],
                "TARGET_ENTITLEMENTS": json.dumps({
                    name: self.targets[Path(name).stem]["settings"]["base"]["CODE_SIGN_ENTITLEMENTS"]
                    for name in (APP, WIDGET, CONTROLS)
                }),
            } | extra
            (root / "calls").touch()
            result = subprocess.run(["bash", "scripts/testflight-upload.sh"], cwd=root, env=env,
                                    capture_output=True, text=True)
            output = result.stdout + result.stderr
            self.assertNotIn(KEY, output)
            calls = [json.loads(c) for c in (root / "calls").read_text().splitlines()]
            uploads = [c for c in calls if c[0] == "xcrun"]
            if result.returncode and not extra.get("FAIL_ALTOOL"):
                self.assertEqual(uploads, [], output)
            else:
                self.assertEqual(len(uploads), 1)
                self.assertEqual(uploads[0][1:], [
                    "altool", "--upload-package", (root / "inspected-ipa").read_text(), "--platform", "ios",
                    "--apple-id", "123456789", "--bundle-id", "com.kivarsha.changelog", "--bundle-version", "7",
                    "--bundle-short-version-string", "1.2.3", "--api-key", env["ASC_KEY_ID"],
                    "--api-issuer", env["ASC_ISSUER_ID"],
                ])
            config = root / "config-at-generation"
            self.assertFalse((root / "Config/Sync.xcconfig").exists())
            return result.returncode, output, calls, config.read_text() if config.exists() else None

    def test_device_free_archive_and_single_inspected_upload(self):
        config_file = self.targets["Changelog"]["configFiles"]["Release"]
        self.assertIn('#include? "Sync.xcconfig"', (ROOT / config_file).read_text().splitlines())
        status, output, calls, config = self.run_upload()
        self.assertEqual(status, 0, output)
        self.assertEqual(config, f"CHANGELOG_SYNC_URL = https:/$()/synthetic-project.supabase.co\n"
                                 f"CHANGELOG_SYNC_KEY = {KEY}\n")
        archive, = [c for c in calls if c[-1] == "archive"]
        self.assertIn("CODE_SIGNING_ALLOWED=NO", archive)
        self.assertIn("-onlyUsePackageVersionsFromResolvedFile", archive)
        self.assertEqual(len([c for c in calls if "-exportArchive" in c]), 1)
        self.assertEqual([Path(c[-1]).name for c in calls if "--force" in c], [CONTROLS, WIDGET, APP])

    def test_uploader_error_omits_authentication_arguments(self):
        status, output, _, _ = self.run_upload(FAIL_ALTOOL="1")
        self.assertNotEqual(status, 0)
        self.assertIn("altool failed with exit code 3", output)
        self.assertNotIn("--api-key", output)
        self.assertNotIn("Uploaded build", output)

    def test_controls_app_group_rejection_names_capability(self):
        error = f"Provisioning profile for {CONTROLS_ID} doesn't support the App Groups capability"
        cases = (
            {"ent": {CONTROLS: {GROUP: None}}},
            {"EXPORT_ERROR": error},
            {"FAIL_ALTOOL": "1", "ALTOOL_ERROR": error},
        )
        for inputs in cases:
            with self.subTest(inputs=inputs):
                status, output, _, _ = self.run_upload(**inputs)
                self.assertNotEqual(status, 0)
                self.assertIn(f"Enable the App Groups capability for App ID {CONTROLS_ID} and assign {APP_GROUP}", output)
                if "EXPORT_ERROR" in inputs:
                    self.assertIn(error, output)
                self.assertNotIn("--api-key", output)

    def test_unrelated_export_error_has_no_app_group_hint(self):
        error = f"error: exportArchive No signing certificate for {CONTROLS_ID}"
        status, output, _, _ = self.run_upload(EXPORT_ERROR=error)
        self.assertNotEqual(status, 0)
        self.assertIn(error, output)
        self.assertNotIn("Enable the App Groups capability", output)

    def test_missing_exported_controls_block_upload(self):
        status, output, _, _ = self.run_upload(OMIT_BUNDLE=CONTROLS)
        self.assertNotEqual(status, 0)
        self.assertIn(f"Missing exported {CONTROLS}", output)

    def test_wrong_distribution_entitlements_block_upload(self):
        for bundle, key, wrong in (
            (APP, GROUP, None), (WIDGET, GROUP, ["another.group"]),
            (APP, PUSH, "development"), (WIDGET, PUSH, None), (WIDGET, PUSH, "development"),
            (APP, APPLE, None), (APP, APPLE, ["Other"]), (WIDGET, APPLE, ["Default"]),
        ):
            with self.subTest(bundle=bundle, key=key, wrong=wrong):
                status, output, _, _ = self.run_upload(ent={bundle: {key: wrong}})
                self.assertNotEqual(status, 0)
                self.assertIn(bundle, output)

    def test_bad_release_inputs_stop_before_generation(self):
        for name, value in (
            ("SUPABASE_URL", ""), ("SUPABASE_URL", URL + "\nOTHER = more"), ("SUPABASE_URL", URL + "/$(OTHER)"),
            ("SUPABASE_PUBLISHABLE_KEY", ""), ("SUPABASE_PUBLISHABLE_KEY", "sb_secret_wrong_kind"),
            ("SUPABASE_PUBLISHABLE_KEY", KEY + "\n#include <other>"), ("SUPABASE_PUBLISHABLE_KEY", KEY + "/*"),
            ("ASC_APP_ID", ""), ("ASC_APP_ID", "12e3"),
        ):
            with self.subTest(name=name, value=value):
                status, _, calls, config = self.run_upload(**{name: value})
                self.assertNotEqual(status, 0)
                self.assertIsNone(config)
                self.assertEqual(calls, [])

    def test_wrong_exported_config_and_metadata_block_upload(self):
        for key, wrong in (
            ("ChangelogSyncURL", None), ("ChangelogSyncURL", "https:"), ("ChangelogSyncKey", ""),
            ("ChangelogSyncKey", "sb_publishable_Other"), ("CFBundleIdentifier", "wrong.app"),
            ("CFBundleVersion", "6"), ("CFBundleShortVersionString", None),
        ):
            with self.subTest(key=key, wrong=wrong):
                status, output, _, _ = self.run_upload(info={key: wrong})
                self.assertNotEqual(status, 0)
                self.assertIn("Upload stopped", output)

    def test_incomplete_or_ambiguous_export_blocks_upload(self):
        for extra in ({"OMIT_BUNDLE": WIDGET}, {"EXTRA_IPA": "1"}, {"MALFORMED_INFO": "1"}):
            with self.subTest(extra=extra):
                status, output, _, _ = self.run_upload(**extra)
                self.assertNotEqual(status, 0)
                self.assertIn("Upload stopped", output)


if __name__ == "__main__":
    unittest.main()
