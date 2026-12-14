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
xcodebuild -project Changelog.xcodeproj -scheme Changelog -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$RUNNER_TEMP/Changelog.xcarchive" \
  DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGNING_ALLOWED=NO \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" archive

cat > "$dir/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>signingStyle</key><string>automatic</string>
  <key>testFlightInternalTestingOnly</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>uploadSymbols</key><true/>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -archivePath "$RUNNER_TEMP/Changelog.xcarchive" \
  -exportOptionsPlist "$dir/ExportOptions.plist" -exportPath "$RUNNER_TEMP/export" "${auth[@]}"
echo "Uploaded build $BUILD_NUMBER for internal TestFlight testing."
