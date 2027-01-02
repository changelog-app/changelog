#!/usr/bin/env bash
# Archive unsigned, then sign at export with a cloud-managed Apple Distribution certificate
# (App Store Connect API key) and upload to TestFlight. App Store profiles need no devices;
# archive-time automatic signing wants a Development profile and fails on a team without devices.
set -euo pipefail
set +x
# Main pushes must upload: missing settings fail red, naming only the setting.
missing=""
for name in ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_P8 TEAM_ID:APPLE_TEAM_ID SUPABASE_URL SUPABASE_PUBLISHABLE_KEY BUILD_NUMBER; do
  [[ -n "$(printenv "${name%%:*}" || true)" ]] || missing+=" ${name##*:}"
done
[[ -z "$missing" ]] || { echo "::error::TestFlight upload needs these testflight environment settings:$missing."; exit 1; }
[[ "$ASC_KEY_ID" =~ ^[A-Z0-9]{10}$ && "$TEAM_ID" =~ ^[A-Z0-9]{10}$ && "$BUILD_NUMBER" =~ ^[1-9][0-9]*$ &&
   "$ASC_ISSUER_ID" =~ ^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$ &&
   "${ASC_APP_ID:-1}" =~ ^[1-9][0-9]*$ ]] || { echo "::error::Invalid TestFlight configuration format."; exit 1; }
# Settings checked first: a superseded job still fails red on missing settings. Owner 2026-12-22: an earlier job
# that got a Mac already uploaded this commit (ci_paths.py latest), so skip green.
if [[ -n "${SUPERSEDED_BY:-}" ]]; then
  [[ "$SUPERSEDED_BY" =~ ^[1-9][0-9]*$ ]] || { echo "::error::Invalid superseding build number."; exit 1; }
  echo "Superseded by TestFlight build $SUPERSEDED_BY, which already has this commit or a newer one."
  exit 0
fi

umask 077
dir="$RUNNER_TEMP/asc"
mkdir "$dir"
trap 'rm -rf "$dir"' EXIT
key="$dir/AuthKey_$ASC_KEY_ID.p8"
printf '%s\n' "$ASC_KEY_P8" > "$key"
unset ASC_KEY_P8
# Optional vars.ASC_APP_ID override; otherwise App Store Connect resolves the bundle ID to exactly one app.
if [[ -z "${ASC_APP_ID:-}" ]]; then
  ASC_APP_ID="$(python3 -I scripts/testflight_sync_gate.py app-id "$key")"
  export ASC_APP_ID
fi
auth=(-allowProvisioningUpdates -authenticationKeyPath "$key"
      -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")

python3 -I scripts/testflight_sync_gate.py write-config
trap 'rm -rf "$dir"; rm -f Config/Sync.xcconfig' EXIT
xcodegen generate
archive="$dir/Changelog.xcarchive"
xcodebuild -project Changelog.xcodeproj -scheme Changelog -configuration Release \
  -onlyUsePackageVersionsFromResolvedFile -hideShellScriptEnvironment -quiet \
  -destination 'generic/platform=iOS' -archivePath "$archive" \
  DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGNING_ALLOWED=NO \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" archive

# Unsigned archives carry no entitlements, and export re-signs with only what the archived signature
# requests (sync-design §14). Ad-hoc sign each bundle with its target's entitlements (App Group, #266).
# -alltargets: a -scheme listing names only the app; the embedded widget came back with no entitlements (run 49663261222).
settings="$(xcodebuild -project Changelog.xcodeproj -alltargets -configuration Release -sdk iphoneos \
  -onlyUsePackageVersionsFromResolvedFile -showBuildSettings -json)"
apps="$archive/Products/Applications"
app="$apps/Changelog.app"
for bundle in "$app"/Frameworks/* "$app"/PlugIns/*.appex "$app"; do
  [[ -e "$bundle" ]] || continue
  # Sentry's library carries 8 MB for merging it into another binary, and Xcode copies them along (ADR 0029).
  if [[ "$bundle" == *.framework ]]; then
    library="${bundle##*/}"
    xcrun strip -no_atom_info -x "$bundle/${library%.framework}" || echo "::warning::$library stays bigger than needed."
  fi
  file="$(jq -r --arg name "${bundle##*/}" \
    'first(.[].buildSettings | select(.FULL_PRODUCT_NAME == $name) | .CODE_SIGN_ENTITLEMENTS // "") // ""' <<< "$settings")"
  codesign --force --sign - --timestamp=none ${file:+--entitlements "$file"} "$bundle"
done

cat > "$dir/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>export</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>signingStyle</key><string>automatic</string>
  <key>testFlightInternalTestingOnly</key><false/>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>uploadSymbols</key><true/>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -archivePath "$archive" \
  -exportOptionsPlist "$dir/ExportOptions.plist" -exportPath "$dir/export" "${auth[@]}" \
  2>&1 | tee "$dir/export.log"

shopt -s nullglob
ipa=("$dir"/export/*.ipa)
[[ ${#ipa[@]} == 1 ]] || { echo "::error::Expected one exported IPA. Upload stopped."; exit 1; }
unzip -q "${ipa[0]}" -d "$dir/inspected"
API_PRIVATE_KEYS_DIR="$dir" python3 -I scripts/testflight_sync_gate.py upload "${ipa[0]}" "$dir/inspected/Payload"
echo "Uploaded build $BUILD_NUMBER to TestFlight."
# For scripts/upload-symbols.sh. The build is out: nothing here may fail the job.
mv "$archive/dSYMs" "$RUNNER_TEMP/symbols" 2>/dev/null || true
