#!/usr/bin/env bash
set -euo pipefail

exec xcodebuild -project Changelog.xcodeproj -scheme Changelog \
  -onlyUsePackageVersionsFromResolvedFile -sdk iphonesimulator -configuration Debug \
  -derivedDataPath "$RUNNER_TEMP/derived" \
  CODE_SIGNING_ALLOWED=NO build
