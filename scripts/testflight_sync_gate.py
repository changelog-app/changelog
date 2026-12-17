"""Write sync settings, then check the signed export before handing it to altool."""

import base64
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import time
from urllib.parse import urlencode
from xml.parsers.expat import ExpatError

BUNDLE_ID = "com.kivarsha.changelog"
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


def b64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def es256(key, message):
    # openssl returns DER ECDSA-Sig-Value: SEQUENCE { INTEGER r, INTEGER s }. JWT wants r || s, 32 bytes each.
    der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", key], input=message,
                         stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True).stdout
    if len(der) < 8 or der[0] != 0x30 or der[1] != len(der) - 2:
        raise ValueError("signature")
    parts, i = [], 2
    for _ in range(2):
        size = der[i + 1]
        if der[i] != 0x02 or not 0 < size <= 33 or i + 2 + size > len(der):
            raise ValueError("signature")
        parts.append(int.from_bytes(der[i + 2:i + 2 + size], "big").to_bytes(32, "big"))
        i += 2 + size
    if i != len(der):
        raise ValueError("signature")
    return b"".join(parts)


def asc_token(key, now=None):
    now = int(time.time() if now is None else now)
    header = {"alg": "ES256", "kid": os.environ["ASC_KEY_ID"], "typ": "JWT"}
    claims = {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"}
    signed = ".".join(b64url(json.dumps(part, separators=(",", ":")).encode()) for part in (header, claims))
    return f"{signed}.{b64url(es256(key, signed.encode()))}"


def app_id(key):
    # The numeric Apple ID altool needs. curl reads the bearer token from stdin, never argv.
    try:
        query = urlencode({"filter[bundleId]": BUNDLE_ID, "fields[apps]": "bundleId", "limit": 200})
        config = (f'url = "https://api.appstoreconnect.apple.com/v1/apps?{query}"\n'
                  f'header = "Authorization: Bearer {asc_token(key)}"\n')
        result = subprocess.run(["curl", "--silent", "--fail", "--max-time", "60", "--config", "-"],
                                input=config, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        if result.returncode:
            stop(f"App Store Connect app lookup failed (curl exit {result.returncode})")
        apps = json.loads(result.stdout)["data"]
        ids = [app["id"] for app in apps if app.get("attributes", {}).get("bundleId") == BUNDLE_ID]
    except (OSError, ValueError, OverflowError, KeyError, TypeError, AttributeError,
            subprocess.CalledProcessError):
        stop("App Store Connect app lookup failed")
    if len(ids) != 1:
        stop(f"Expected one App Store Connect app for {BUNDLE_ID}, found {len(ids)}")
    if not re.fullmatch(r"[1-9][0-9]*", str(ids[0])):
        stop("App Store Connect returned a non-numeric app ID")
    return ids[0]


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
    if (bundle != BUNDLE_ID or build != os.environ["BUILD_NUMBER"]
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
        elif len(sys.argv) == 3 and sys.argv[1] == "app-id":
            print(app_id(sys.argv[2]))
        elif sys.argv[1:] == ["export-error"]:
            check_controls_group_error(sys.stdin.read())
        elif len(sys.argv) == 4 and sys.argv[1] == "upload":
            upload(Path(sys.argv[2]), Path(sys.argv[3]))
        else:
            stop("Invalid TestFlight gate invocation")
    except (OSError, ValueError, plistlib.InvalidFileException, AttributeError, ExpatError):
        stop("Cannot write config or read exported metadata")
