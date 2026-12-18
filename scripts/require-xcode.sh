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
# Read all output, then take line 1: `| head -1` closed the pipe early and xcodebuild died on SIGPIPE (main #1488,
# run 50229502260: NSFileHandleOperationException ... Broken pipe, exit 134).
version="$(xcodebuild -version)"
found="${version%%$'\n'*}"
sdk="$(xcrun --sdk iphoneos --show-sdk-version)"
if [[ "$found" != "Xcode ${want}" || "${sdk%%.*}" != "${want%%.*}" ]]; then
  echo "::error::Expected Xcode ${want} with the iOS ${want%%.*} SDK; got ${found}, iOS SDK ${sdk}."
  exit 1
fi
echo "${found}, iOS SDK ${sdk}"
