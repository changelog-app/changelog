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


def stop(reason):
    sys.exit(f"::error::{reason}. Upload stopped.")


def sync_settings():
    url = os.environ.get("SUPABASE_URL", "")
    key = os.environ.get("SUPABASE_PUBLISHABLE_KEY", "")
    if not re.fullmatch(r"https://[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.supabase\.co/?", url):
        stop("Invalid SUPABASE_URL")
    if not re.fullmatch(r"sb_publishable_[A-Za-z0-9_-]+", key):
        stop("Invalid SUPABASE_PUBLISHABLE_KEY")
    return url, key


def reports_address():
    """Sentry's DSN, optional and no secret (ADR 0029). Anything else turns crash reports off, never the release."""
    dsn = os.environ.get("SENTRY_DSN", "")
    valid = re.fullmatch(r"https://[0-9a-f]{32}@o[0-9]{1,20}\.ingest\.(?:(?:us|de)\.)?sentry\.io/[0-9]{1,20}", dsn)
    if dsn and not valid:
        print("::warning::SENTRY_DSN is not an address of Sentry. This build sends no crash reports.")
    return dsn if valid else ""


def write_config():
    url, key = sync_settings()
    dsn = reports_address().replace("://", ":/$()/")
    # xcconfig treats // as a comment. The empty build setting expands away in the plist.
    url = url.replace("://", ":/$()/")
    with Path("Config/Sync.xcconfig").open("x", encoding="ascii") as config:
        config.write(f"CHANGELOG_SYNC_URL = {url}\nCHANGELOG_SYNC_KEY = {key}\n"
                     + (f"CHANGELOG_SENTRY_DSN = {dsn}\n" if dsn else ""))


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
        stop(f"{bundle.name} lacks the expected App Group")
    if push and entitlements.get("aps-environment") != "production":
        stop(f"{bundle.name} lacks production push")
    entitlement = "com.apple.developer.applesignin"
    if apple and entitlements.get(entitlement) != ["Default"]:
        stop(f"{bundle.name} lacks Default Sign in with Apple")
    if not apple and entitlement in entitlements:
        stop(f"{bundle.name} unexpectedly requests Sign in with Apple")
    return entitlements


def check_keychain(entitlements, info):
    # iOS allows the signature's Keychain groups, then its application identifier, then App Groups. A call that names
    # no group uses the first. Any other name is refused: builds up to 3634 named theirs without the team prefix.
    own = entitlements.get("application-identifier")
    if not isinstance(own, str) or not re.fullmatch(r"[A-Z0-9]{10}\." + re.escape(BUNDLE_ID), own):
        stop("Changelog.app is signed without its own Keychain group")
    if [*entitlements.get("keychain-access-groups", []), own][0] != own:
        stop("Changelog.app is signed with another default Keychain group")
    if info.get("ChangelogKeychainGroup", own) != own:
        stop("Changelog.app names a Keychain group its signature doesn't allow")
    print(f"Keychain: the signature allows the app's own group, <team>.{BUNDLE_ID}, and iOS uses it by default.")


def upload(ipa, payload):
    app = payload / "Changelog.app"
    entitlements = check_signature(app, push=True, apple=True)
    widget = app / "PlugIns/ChangelogWidgets.appex"
    check_signature(widget, push=True)
    for extension in (app / "PlugIns").glob("*.appex"):
        if extension != widget:
            check_signature(extension)

    with (app / "Info.plist").open("rb") as file:
        info = plistlib.load(file)
    check_keychain(entitlements, info)
    if (info.get("ChangelogSyncURL"), info.get("ChangelogSyncKey")) != sync_settings():
        stop("Exported sync configuration does not match the testflight environment")
    print("Crash reports in this build: " + ("on, after a yes" if info.get("ChangelogReportsAddress") else "off"))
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
    ], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if result.returncode:
        stop(f"altool failed with exit code {result.returncode}")


if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["write-config"]:
            write_config()
        elif len(sys.argv) == 3 and sys.argv[1] == "app-id":
            print(app_id(sys.argv[2]))
        elif len(sys.argv) == 4 and sys.argv[1] == "upload":
            upload(Path(sys.argv[2]), Path(sys.argv[3]))
        else:
            stop("Invalid TestFlight gate invocation")
    except (OSError, ValueError, plistlib.InvalidFileException, AttributeError, ExpatError):
        stop("Cannot write config or read exported metadata")
