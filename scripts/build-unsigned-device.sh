#!/usr/bin/env bash
set -euo pipefail

exec xcodebuild -project Changelog.xcodeproj -scheme Changelog \
  -onlyUsePackageVersionsFromResolvedFile -sdk iphoneos -configuration Debug -destination 'generic/platform=iOS' \
  -derivedDataPath "$RUNNER_TEMP/derived" \
  CODE_SIGNING_ALLOWED=NO "$1"
