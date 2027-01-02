import base64
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

from scripts import testflight_sync_gate as gate
from tests.test_assignment_isolation import load_workflow

ROOT = Path(__file__).resolve().parents[1]
URL = "https://synthetic-project.supabase.co"
KEY = "sb_publishable_test"
APP = "Changelog.app"
WIDGET = "ChangelogWidgets.appex"
APP_GROUP = "group.com.kivarsha.changelog"
GROUP = "com.apple.security.application-groups"
APPLE = "com.apple.developer.applesignin"
PUSH = "aps-environment"
KEYCHAIN = "keychain-access-groups"
IDENTIFIER = "application-identifier"
OWN = "ABCDEFGHIJ.com.kivarsha.changelog"
APP_ID = "987654321"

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
    if os.environ.get("FRAMEWORK"):
        (app / "Frameworks/Library.framework").mkdir(parents=True)
elif "-showBuildSettings" in args:
    print(json.dumps([{"buildSettings": {"FULL_PRODUCT_NAME": name, "CODE_SIGN_ENTITLEMENTS": ent}}
                      for name, ent in targets.items() if "-alltargets" in args or name == "Changelog.app"]))
elif "-exportArchive" in args:
    if error := os.environ.get("EXPORT_ERROR"):
        print(error, file=sys.stderr)
        sys.exit(70)
    export = Path(args[args.index("-exportPath") + 1]); export.mkdir()
    options = plistlib.loads(Path(args[args.index("-exportOptionsPlist") + 1]).read_bytes())
    assert options["destination"] == "export" and options["testFlightInternalTestingOnly"] is False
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
            if sig.parent == app: ents["application-identifier"] = f"{options['teamID']}.com.kivarsha.changelog"
            update(ents, json.loads(os.environ["ENT_CHANGES"]).get(sig.parent.name, {}))
            z.writestr("Payload/" + str(sig.relative_to(app.parent)), plistlib.dumps(ents))
        if os.environ.get("EXTRA_EXTENSION"):
            z.writestr("Payload/Changelog.app/PlugIns/Unexpected.appex/signature", plistlib.dumps({}))
    if os.environ.get("EXTRA_IPA"): (export / "Duplicate.ipa").touch()
'''
CODESIGN = r'''#!/usr/bin/env python3
import json, pathlib, sys
args = sys.argv[1:]
with open("calls", "a") as f: print(json.dumps(["codesign", *args]), file=f)
sig = pathlib.Path(args[-1], "signature")
if "-d" in args:
    sys.stdout.buffer.write(sig.read_bytes())
elif "--entitlements" in args:
    sig.write_bytes(pathlib.Path(args[args.index("--entitlements") + 1]).read_bytes())
'''
XCRUN = r'''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
with open("calls", "a") as f: print(json.dumps(["xcrun", *sys.argv[1:]]), file=f)
if sys.argv[1] == "strip": sys.exit(int(os.environ.get("STRIP_EXIT", "0")))
assert Path(os.environ["API_PRIVATE_KEYS_DIR"], "AuthKey_ABCDEFGHIJ.p8").is_file()
assert Path(sys.argv[sys.argv.index("--upload-package") + 1]).is_file()
if os.environ.get("FAIL_ALTOOL"):
    print(sys.argv, file=sys.stderr)
    sys.exit(3)
'''
CURL = r'''#!/usr/bin/env python3
import json, os, sys
with open("calls", "a") as f: print(json.dumps(["curl", *sys.argv[1:]]), file=f)
open("curl-config", "w").write(sys.stdin.read())
if code := int(os.environ.get("CURL_EXIT", "0")): sys.exit(code)
print(os.environ.get("ASC_APPS", ""))
'''


def p256_key():
    return subprocess.run(["openssl", "genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-256"],
                          check=True, capture_output=True, text=True).stdout


def verify_es256(test, pem, token):
    # Rebuild the DER signature openssl expects from the JWT's r || s.
    signed, _, signature = token.rpartition(".")
    raw = base64.urlsafe_b64decode(signature + "=" * (-len(signature) % 4))
    test.assertEqual(len(raw), 64)
    def integer(value):
        value = value.lstrip(b"\0") or b"\0"
        value = b"\0" + value if value[0] & 0x80 else value
        return bytes([2, len(value)]) + value
    body = integer(raw[:32]) + integer(raw[32:])
    with tempfile.TemporaryDirectory() as directory:
        key, sig = Path(directory, "key.pem"), Path(directory, "sig.der")
        key.write_text(subprocess.run(["openssl", "pkey", "-pubout"], input=pem, check=True,
                                      capture_output=True, text=True).stdout)
        sig.write_bytes(bytes([0x30, len(body)]) + body)
        subprocess.run(["openssl", "dgst", "-sha256", "-verify", key, "-signature", sig],
                       input=signed.encode(), check=True, capture_output=True)
    header, claims = (json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))
                      for part in signed.split("."))
    return header, claims


def apps(*pairs):
    return json.dumps({"data": [{"type": "apps", "id": i, "attributes": {"bundleId": b}} for i, b in pairs]})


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
                               ("curl", CURL),
                               ("xcodegen", "#!/bin/sh\ncp Config/Sync.xcconfig config-at-generation\n")):
                (root / name).write_text(body)
                (root / name).chmod(0o755)
            env = os.environ | {
                "PATH": f"{root}:{os.environ['PATH']}", "RUNNER_TEMP": directory,
                "ASC_KEY_ID": "ABCDEFGHIJ", "ASC_ISSUER_ID": "00000000-0000-0000-0000-000000000000",
                "ASC_KEY_P8": "synthetic", "TEAM_ID": "ABCDEFGHIJ", "BUILD_NUMBER": "7",
                "SUPABASE_URL": URL, "SUPABASE_PUBLISHABLE_KEY": KEY, "ASC_APP_ID": "123456789",
                "ENT_CHANGES": json.dumps(ent or {}), "INFO_CHANGES": json.dumps(info or {}),
                "APP_INFO_PLIST": self.targets["Changelog"]["settings"]["base"]["INFOPLIST_FILE"],
                "TARGET_ENTITLEMENTS": json.dumps({
                    name: self.targets[Path(name).stem]["settings"]["base"]["CODE_SIGN_ENTITLEMENTS"]
                    for name in (APP, WIDGET)
                }),
            } | extra
            (root / "calls").touch()
            result = subprocess.run(["bash", "scripts/testflight-upload.sh"], cwd=root, env=env,
                                    capture_output=True, text=True)
            output = result.stdout + result.stderr
            self.assertNotIn(KEY, output)
            self.assertNotIn("PRIVATE KEY", output)
            curl_config = root / "curl-config"
            self.curl_config = curl_config.read_text() if curl_config.exists() else None
            if self.curl_config:
                self.assertNotIn(self.curl_config.split("Bearer ")[1].split('"')[0], output)
            calls = [json.loads(c) for c in (root / "calls").read_text().splitlines()]
            uploads = [c for c in calls if c[0] == "xcrun" and c[1] != "strip"]
            if result.returncode and not extra.get("FAIL_ALTOOL") or extra.get("SUPERSEDED_BY"):
                self.assertEqual(uploads, [], output)
            else:
                self.assertEqual(len(uploads), 1)
                self.assertEqual(uploads[0][1:], [
                    "altool", "--upload-package", (root / "inspected-ipa").read_text(), "--platform", "ios",
                    "--apple-id", env["ASC_APP_ID"] or APP_ID, "--bundle-id", "com.kivarsha.changelog", "--bundle-version", "7",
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
        self.assertEqual([Path(c[-1]).name for c in calls if "--force" in c], [WIDGET, APP])

    def test_framework_loses_its_merge_data_before_it_is_signed(self):
        for code in ("0", "1"):
            with self.subTest(code=code):
                status, output, calls, _ = self.run_upload(FRAMEWORK="yes", STRIP_EXIT=code)
                self.assertEqual(status, 0, output)
                steps = [(c[0], Path(c[-1]).name) for c in calls if c[1:2] == ["strip"] or "--force" in c]
                self.assertEqual(steps[:2], [("xcrun", "Library"), ("codesign", "Library.framework")])
                self.assertEqual("::warning::Library.framework" in output, code == "1")

    def test_address_for_crash_reports_is_optional_and_never_stops_a_release(self):
        # ADR 0029: empty or wrong → a build without crash reports, as before.
        dsn = "https://0123456789abcdef0123456789abcdef@o1.ingest.us.sentry.io/2"
        line = "CHANGELOG_SENTRY_DSN = https:/$()/0123456789abcdef0123456789abcdef@o1.ingest.us.sentry.io/2"
        for value, on, warns in ((dsn, True, False), ("", False, False), ("https://example.com/2", False, True),
                                 (dsn + "\nOTHER = more", False, True), (dsn + "/$(OTHER)", False, True)):
            with self.subTest(value=value):
                status, output, _, config = self.run_upload(SENTRY_DSN=value)
                self.assertEqual(status, 0, output)
                self.assertEqual(config.splitlines()[2:], [line] if on else [])
                self.assertIn(f"Crash reports in this build: {'on, after a yes' if on else 'off'}", output)
                self.assertEqual("::warning::SENTRY_DSN" in output, warns)

    def test_uploader_error_omits_authentication_arguments(self):
        status, output, _, _ = self.run_upload(FAIL_ALTOOL="1")
        self.assertNotEqual(status, 0)
        self.assertIn("altool failed with exit code 3", output)
        self.assertNotIn("--api-key", output)
        self.assertNotIn("Uploaded build", output)

    def test_export_error_blocks_upload(self):
        error = "error: exportArchive No signing certificate"
        status, output, _, _ = self.run_upload(EXPORT_ERROR=error)
        self.assertNotEqual(status, 0)
        self.assertIn(error, output)

    def test_missing_exported_widget_blocks_upload(self):
        status, output, _, _ = self.run_upload(OMIT_BUNDLE=WIDGET)
        self.assertNotEqual(status, 0)
        self.assertIn(f"Missing exported {WIDGET}", output)

    def test_extra_extension_with_wrong_entitlements_blocks_upload(self):
        status, output, _, _ = self.run_upload(EXTRA_EXTENSION="true")
        self.assertNotEqual(status, 0)
        self.assertIn("Unexpected.appex lacks the expected App Group", output)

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

    def test_keychain_group_outside_the_signature_blocks_upload(self):
        # Builds up to 3634: the unsigned archive left the team prefix out, and iOS refused every Keychain call.
        for ent, info in (
            ({}, {"ChangelogKeychainGroup": "com.kivarsha.changelog"}), ({}, {"ChangelogKeychainGroup": ""}),
            ({IDENTIFIER: None}, {}), ({IDENTIFIER: "com.kivarsha.changelog"}, {}),
            ({IDENTIFIER: "ABCDEFGHIJ.com.kivarsha.changelog.other"}, {}),
            ({KEYCHAIN: ["ABCDEFGHIJ.shared", OWN]}, {}),
        ):
            with self.subTest(ent=ent, info=info):
                status, output, _, _ = self.run_upload(ent={APP: ent}, info=info)
                self.assertNotEqual(status, 0)
                self.assertRegex(output, "::error::Changelog.app .* Keychain group.* Upload stopped")
        for ent, info in (({}, {}), ({KEYCHAIN: [OWN, "ABCDEFGHIJ.shared"]}, {"ChangelogKeychainGroup": OWN})):
            with self.subTest(ent=ent, info=info):
                status, output, _, _ = self.run_upload(ent={APP: ent}, info=info)
                self.assertEqual(status, 0, output)
                self.assertIn("Keychain: the signature allows the app's own group, <team>.com.kivarsha.changelog,", output)
                self.assertNotIn("ABCDEFGHIJ", output)

    def test_bad_release_inputs_stop_before_generation(self):
        for name, value in (
            ("SUPABASE_URL", ""), ("SUPABASE_URL", URL + "\nOTHER = more"), ("SUPABASE_URL", URL + "/$(OTHER)"),
            ("SUPABASE_PUBLISHABLE_KEY", ""), ("SUPABASE_PUBLISHABLE_KEY", "sb_secret_wrong_kind"),
            ("SUPABASE_PUBLISHABLE_KEY", KEY + "\n#include <other>"), ("SUPABASE_PUBLISHABLE_KEY", KEY + "/*"),
            ("ASC_APP_ID", "12e3"), ("ASC_APP_ID", "0123"),
        ):
            with self.subTest(name=name, value=value):
                status, _, calls, config = self.run_upload(**{name: value})
                self.assertNotEqual(status, 0)
                self.assertIsNone(config)
                self.assertEqual(calls, [])

    def test_missing_settings_fail_red_naming_only_settings(self):
        # #338 outage: an unset setting skipped every upload with a green job.
        for name, shown in (("ASC_KEY_P8", "ASC_KEY_P8"), ("TEAM_ID", "APPLE_TEAM_ID"),
                            ("SUPABASE_URL", "SUPABASE_URL"), ("ASC_ISSUER_ID", "ASC_ISSUER_ID")):
            with self.subTest(name=name):
                status, output, calls, config = self.run_upload(**{name: ""})
                self.assertNotEqual(status, 0)
                self.assertIn(f"::error::TestFlight upload needs these testflight environment settings: {shown}.",
                              output)
                self.assertNotIn("synthetic", output)
                self.assertEqual((calls, config), ([], None))

    def test_superseded_job_skips_green_only_after_the_settings_check(self):
        # Owner 2026-12-22: an earlier job that got a Mac already uploaded this commit or a newer one.
        status, output, calls, config = self.run_upload(SUPERSEDED_BY="41")
        self.assertEqual((status, calls, config), (0, [], None))
        self.assertIn("Superseded by TestFlight build 41,", output)
        status, output, calls, _ = self.run_upload(SUPERSEDED_BY="41", ASC_KEY_P8="")
        self.assertNotEqual(status, 0)  # #338: missing settings still fail red.
        self.assertIn("::error::TestFlight upload needs these testflight environment settings: ASC_KEY_P8.", output)
        status, output, calls, _ = self.run_upload(SUPERSEDED_BY="41; x")
        self.assertEqual((status != 0, calls), (True, []))

    def test_unset_app_id_resolves_bundle_through_app_store_connect(self):
        pem = p256_key()
        status, output, calls, _ = self.run_upload(
            ASC_APP_ID="", ASC_KEY_P8=pem,
            ASC_APPS=apps((APP_ID, "com.kivarsha.changelog"), ("111", "com.kivarsha.changelog.other")))
        self.assertEqual(status, 0, output)
        curl, = [c for c in calls if c[0] == "curl"]
        self.assertEqual(curl[-2:], ["--config", "-"])
        self.assertLess(calls.index(curl), next(i for i, c in enumerate(calls) if c[-1] == "archive"))
        url, header = self.curl_config.splitlines()
        self.assertEqual(url, 'url = "https://api.appstoreconnect.apple.com/v1/apps?'
                              'filter%5BbundleId%5D=com.kivarsha.changelog&fields%5Bapps%5D=bundleId&limit=200"')
        jwt_header, claims = verify_es256(self, pem, header.removeprefix('header = "Authorization: Bearer ')[:-1])
        self.assertEqual(jwt_header, {"alg": "ES256", "kid": "ABCDEFGHIJ", "typ": "JWT"})
        self.assertEqual((claims["iss"], claims["aud"], claims["exp"] - claims["iat"]),
                         ("00000000-0000-0000-0000-000000000000", "appstoreconnect-v1", 600))

    def test_app_lookup_without_exactly_one_app_stops_before_archive(self):
        pem = p256_key()
        for extra, reason in (
            ({"ASC_APPS": apps()}, "found 0"),
            ({"ASC_APPS": apps(("111", "com.kivarsha.changelog.other"))}, "found 0"),
            ({"ASC_APPS": apps((APP_ID, "com.kivarsha.changelog"), ("222", "com.kivarsha.changelog"))}, "found 2"),
            ({"ASC_APPS": apps(("12e3", "com.kivarsha.changelog"))}, "non-numeric app ID"),
            ({"ASC_APPS": "<html>"}, "lookup failed"),
            ({"CURL_EXIT": "22"}, "lookup failed (curl exit 22)"),
            ({"ASC_KEY_P8": "synthetic"}, "lookup failed"),
        ):
            with self.subTest(extra=extra):
                status, output, calls, config = self.run_upload(**({"ASC_APP_ID": "", "ASC_KEY_P8": pem} | extra))
                self.assertNotEqual(status, 0)
                self.assertIn(reason, output)
                self.assertEqual(([c[0] for c in calls if c[0] != "curl"], config), ([], None))

    def test_es256_signature_is_fixed_width_raw_r_and_s(self):
        pem = p256_key()
        with tempfile.NamedTemporaryFile("w", suffix=".p8") as key, \
                mock.patch.dict(os.environ, {"ASC_KEY_ID": "ABCDEFGHIJ", "ASC_ISSUER_ID": "issuer"}):
            key.write(pem)
            key.flush()
            for now in range(12):
                _, claims = verify_es256(self, pem, gate.asc_token(key.name, now=now))
                self.assertEqual((claims["iat"], claims["exp"]), (now, now + 600))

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
