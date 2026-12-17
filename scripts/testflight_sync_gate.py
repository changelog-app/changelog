"""Write sync settings, then check the signed export before handing it to altool."""

import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
from xml.parsers.expat import ExpatError

APP_GROUP = "group.com.kivarsha.changelog"
CONTROLS = "ChangelogControls.appex"
CONTROLS_ID = "com.kivarsha.changelog.controls"
CONTROLS_GROUP_HINT = f"Enable the App Groups capability for App ID {CONTROLS_ID} and assign {APP_GROUP}"


def stop(reason):
    sys.exit(f"::error::{reason}. Upload stopped.")


def check_controls_group_error(log):
    if (re.search(rf"{re.escape(CONTROLS_ID)}(?![\w.-])|{re.escape(CONTROLS)}", log, re.I)
            and re.search(r"App Groups?\b|com\.apple\.security\.application-groups\b", log, re.I)):
        stop(CONTROLS_GROUP_HINT)


def sync_settings():
    url = os.environ.get("SUPABASE_URL", "")
    key = os.environ.get("SUPABASE_PUBLISHABLE_KEY", "")
    if not re.fullmatch(r"https://[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.supabase\.co/?", url):
        stop("Invalid SUPABASE_URL")
    if not re.fullmatch(r"sb_publishable_[A-Za-z0-9_-]+", key):
        stop("Invalid SUPABASE_PUBLISHABLE_KEY")
    return url, key


def write_config():
    url, key = sync_settings()
    # xcconfig treats // as a comment. The empty build setting expands away in the plist.
    url = url.replace("://", ":/$()/")
    with Path("Config/Sync.xcconfig").open("x", encoding="ascii") as config:
        config.write(f"CHANGELOG_SYNC_URL = {url}\nCHANGELOG_SYNC_KEY = {key}\n")


def check_signature(bundle, *, push=False, apple=False):
    if not bundle.is_dir():
        stop(f"Missing exported {bundle.name}")
    result = subprocess.run(
        ["codesign", "-d", "--entitlements", "-", "--xml", bundle],
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
    )
    if result.returncode:
        stop(f"Cannot read signature for {bundle.name}")
    entitlements = plistlib.loads(result.stdout)
    if entitlements.get("com.apple.security.application-groups") != [APP_GROUP]:
        hint = f". {CONTROLS_GROUP_HINT}" if bundle.name == CONTROLS else ""
        stop(f"{bundle.name} lacks the expected App Group{hint}")
    if push and entitlements.get("aps-environment") != "production":
        stop(f"{bundle.name} lacks production push")
    entitlement = "com.apple.developer.applesignin"
    if apple and entitlements.get(entitlement) != ["Default"]:
        stop(f"{bundle.name} lacks Default Sign in with Apple")
    if not apple and entitlement in entitlements:
        stop(f"{bundle.name} unexpectedly requests Sign in with Apple")


def upload(ipa, payload):
    app = payload / "Changelog.app"
    check_signature(app, push=True, apple=True)
    widget = app / "PlugIns/ChangelogWidgets.appex"
    check_signature(widget, push=True)
    controls = app / "PlugIns" / CONTROLS
    check_signature(controls)
    for extension in (app / "PlugIns").glob("*.appex"):
        if extension not in (widget, controls):
            check_signature(extension)

    with (app / "Info.plist").open("rb") as file:
        info = plistlib.load(file)
    if (info.get("ChangelogSyncURL"), info.get("ChangelogSyncKey")) != sync_settings():
        stop("Exported sync configuration does not match the testflight environment")
    bundle = info.get("CFBundleIdentifier")
    build = info.get("CFBundleVersion")
    version = info.get("CFBundleShortVersionString")
    if (bundle != "com.kivarsha.changelog" or build != os.environ["BUILD_NUMBER"]
            or not isinstance(version, str) or not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", version)):
        stop("Unexpected exported app identity or version")
    result = subprocess.run([
        "xcrun", "altool", "--upload-package", ipa, "--platform", "ios",
        "--apple-id", os.environ["ASC_APP_ID"], "--bundle-id", bundle,
        "--bundle-version", build, "--bundle-short-version-string", version,
        "--api-key", os.environ["ASC_KEY_ID"], "--api-issuer", os.environ["ASC_ISSUER_ID"],
    ], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    if result.returncode:
        check_controls_group_error(result.stdout)
        stop(f"altool failed with exit code {result.returncode}")


if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["write-config"]:
            write_config()
        elif sys.argv[1:] == ["export-error"]:
            check_controls_group_error(sys.stdin.read())
        elif len(sys.argv) == 4 and sys.argv[1] == "upload":
            upload(Path(sys.argv[2]), Path(sys.argv[3]))
        else:
            stop("Invalid TestFlight gate invocation")
    except (OSError, ValueError, plistlib.InvalidFileException, AttributeError, ExpatError):
        stop("Cannot write config or read exported metadata")
