#!/usr/bin/env bash
# Owner decision 2026-12-17: iOS 27 only, built with the iOS 27 SDK (uploads got ITMS-90725 on 26.5). Every macOS
# job pins DEVELOPER_DIR; this fails red when the pinned Xcode is missing, never falls back to the image default.
set -euo pipefail
want="${1:?usage: require-xcode.sh <version>}"
dir="/Applications/Xcode_${want}.app/Contents/Developer"
if [[ "${DEVELOPER_DIR:-}" != "$dir" || ! -d "$dir" ]]; then
  echo "::error::Xcode ${want} is not at ${dir} on this runner. Pin DEVELOPER_DIR to it; no fallback."
  exit 1
fi
found="$(xcodebuild -version | head -1)"
sdk="$(xcrun --sdk iphoneos --show-sdk-version)"
if [[ "$found" != "Xcode ${want}" || "${sdk%%.*}" != "${want%%.*}" ]]; then
  echo "::error::Expected Xcode ${want} with the iOS ${want%%.*} SDK; got ${found}, iOS SDK ${sdk}."
  exit 1
fi
echo "${found}, iOS SDK ${sdk}"
