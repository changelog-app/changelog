#!/usr/bin/env bash
# Archive unsigned, then sign at export with a cloud-managed Apple Distribution certificate
# (App Store Connect API key) and upload for internal TestFlight. App Store profiles need no devices;
# archive-time automatic signing wants a Development profile and fails on a team without devices.
set -euo pipefail
: "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}" "${ASC_KEY_P8:?}" "${TEAM_ID:?}" "${BUILD_NUMBER:?}"
[[ "$ASC_KEY_ID" =~ ^[A-Z0-9]{10}$ && "$TEAM_ID" =~ ^[A-Z0-9]{10}$ && "$BUILD_NUMBER" =~ ^[1-9][0-9]*$ &&
   "$ASC_ISSUER_ID" =~ ^[0-9A-Fa-f-]{36}$ ]] || { echo "::error::Invalid TestFlight configuration format."; exit 1; }

umask 077
dir="$RUNNER_TEMP/asc"
mkdir -p "$dir"
trap 'rm -rf "$dir"' EXIT
key="$dir/AuthKey_$ASC_KEY_ID.p8"
printf '%s\n' "$ASC_KEY_P8" > "$key"
auth=(-allowProvisioningUpdates -authenticationKeyPath "$key"
      -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")

xcodegen generate
archive="$RUNNER_TEMP/Changelog.xcarchive"
xcodebuild -project Changelog.xcodeproj -scheme Changelog -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$archive" \
  DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGNING_ALLOWED=NO \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" archive

# Unsigned archives carry no entitlements, and export re-signs with only what the archived signature
# requests (sync-design §14). Ad-hoc sign each bundle with its target's entitlements (App Group, #266).
# -alltargets: a -scheme listing names only the app; the embedded widget came back with no entitlements (run 49663261222).
settings="$(xcodebuild -project Changelog.xcodeproj -alltargets -configuration Release -sdk iphoneos \
  -showBuildSettings -json)"
apps="$archive/Products/Applications"
app="$apps/Changelog.app"
signed=()
for bundle in "$app"/Frameworks/* "$app"/PlugIns/*.appex "$app"; do
  [[ -e "$bundle" ]] || continue
  file="$(jq -r --arg name "${bundle##*/}" \
    'first(.[].buildSettings | select(.FULL_PRODUCT_NAME == $name) | .CODE_SIGN_ENTITLEMENTS // "") // ""' <<< "$settings")"
  codesign --force --sign - --timestamp=none ${file:+--entitlements "$file"} "$bundle"
  [[ -z "$file" ]] || signed+=("${bundle#"$apps"/}|$file")
done

export_to() {
  cat > "$dir/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$1</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>signingStyle</key><string>automatic</string>
  <key>testFlightInternalTestingOnly</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>uploadSymbols</key><true/>
</dict>
</plist>
PLIST
  xcodebuild -exportArchive -archivePath "$archive" \
    -exportOptionsPlist "$dir/ExportOptions.plist" -exportPath "$RUNNER_TEMP/export-$1" "${auth[@]}"
}

groups() {
  python3 -I -c 'import plistlib, sys
data = sys.stdin.buffer.read().strip()
print(" ".join(plistlib.loads(data).get("com.apple.security.application-groups", []) if data else []))'
}

# Check the distribution-signed IPA, then upload the same archive. No App Group → widgets show nothing.
# Every bundle signed with entitlements naming App Groups must keep them; app and widget always must.
export_to export
ipa=("$RUNNER_TEMP"/export-export/*.ipa)
unzip -q "${ipa[0]}" -d "$RUNNER_TEMP/ipa"
checked=()
for entry in "${signed[@]}"; do
  bundle="${entry%%|*}"
  want="$(groups < "${entry#*|}")"
  [[ -n "$want" ]] || continue
  got="$(codesign -d --entitlements - --xml "$RUNNER_TEMP/ipa/Payload/$bundle" 2>/dev/null | groups)"
  if [[ "$got" != "$want" ]]; then
    echo "::error::$bundle is signed without App Group $want (got: ${got:-none}). Upload stopped."
    # Export's own record of each bundle's profile entitlements: tells a missing App ID capability apart.
    grep -rh -B2 -A4 "application-groups" "${TMPDIR:-/tmp}"/*.xcdistributionlogs 2>/dev/null | head -60 || true
    exit 1
  fi
  echo "$bundle application-groups: $got"
  checked+=("$bundle")
done
for bundle in Changelog.app Changelog.app/PlugIns/ChangelogWidgets.appex; do
  if [[ " ${checked[*]} " != *" $bundle "* ]]; then
    echo "::error::$bundle was not signed with App Group entitlements. Upload stopped."
    exit 1
  fi
done
export_to upload
echo "Uploaded build $BUILD_NUMBER for internal TestFlight testing."
