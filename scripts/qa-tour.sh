#!/usr/bin/env bash
# QA tour (owner request 2026-12-15): every shipped flow on a fresh iPhone simulator, synthetic entries.
# Writes PNGs + manifest.json to QA_TOUR_DIR. Step failures are evidence, not job failures;
# only a broken harness (build, crash, no manifest) fails.
set -euo pipefail
out="${QA_TOUR_DIR:?}"
summary="${GITHUB_STEP_SUMMARY:-/dev/null}"
mkdir -p "$out"
xcodegen generate

# Newest iOS runtime; prefer iPhone 17 on it.
IFS=$'\t' read -r sim_type runtime sim_name sim_os < <(xcrun simctl list devices available -j | jq -er '
  [.devices | to_entries[] | select(.key | test("SimRuntime\\.iOS-[0-9-]+$")) | .key as $runtime
   | ($runtime | capture("iOS-(?<v>[0-9-]+)$").v | split("-") | map(tonumber)) as $v
   | .value[] | select(.name | startswith("iPhone "))
   | {type: .deviceTypeIdentifier, $runtime, name, v: $v}]
  | (map(select(.name == "iPhone 17")) | max_by(.v)) // max_by(.v)
  | [.type, .runtime, .name, (.v | map(tostring) | join("."))] | @tsv')
udid="$(xcrun simctl create QATour "$sim_type" "$runtime")"
trap 'xcrun simctl delete "$udid" >/dev/null 2>&1 || true' EXIT
xcrun simctl bootstatus "$udid" -b >/dev/null
echo "QA tour on $sim_name, iOS $sim_os ($udid)"

args=(-project Changelog.xcodeproj -scheme Changelog -destination "platform=iOS Simulator,id=$udid"
      -derivedDataPath "$RUNNER_TEMP/qa-derived" CODE_SIGNING_ALLOWED=NO)
xcodebuild "${args[@]}" -quiet build-for-testing
export TEST_RUNNER_QA_TOUR_DIR="$out" TEST_RUNNER_QA_TOUR_COMMIT="${GITHUB_SHA:-local}"
export TEST_RUNNER_QA_TOUR_DEVICE="$sim_name, iOS $sim_os"
if [ -d "$RUNNER_TEMP/qa-derived/Build/Products/Debug-iphonesimulator/Changelog.app/Metadata.appintents" ]; then
  export TEST_RUNNER_QA_APP_INTENTS=1
fi
status=0
xcodebuild "${args[@]}" -only-testing:QATour -resultBundlePath "$RUNNER_TEMP/QATour.xcresult" \
  test-without-building || status=$?

manifest="$out/manifest.json"
if ! jq -e '.steps | length > 0' "$manifest" >/dev/null 2>&1; then
  echo "::error::QA tour wrote no steps."
  exit 1
fi
{
  echo "### QA tour"
  echo
  jq -r '.steps | group_by(.status) | map("- \(.[0].status): \(length)") | .[]' "$manifest"
  echo
  echo "| Mode | Step | Status | Audit issues | Seconds | Notes |"
  echo "|---|---|---|---|---|---|"
  jq -r '.steps[] | "| \(.mode) | \(.id) | \(.status) | \(.audit | length) | \(.seconds) | \(
    (.failures + [.note // empty]) | join("; ") | gsub("[|\r\n]+"; " ")) |"' "$manifest"
} >> "$summary"
jq -r '.steps[] | select(.status == "fail")
  | "::warning title=QA tour \(.mode) \(.id)::\(.failures | join("; ") | gsub("[\r\n]+"; " "))"' "$manifest"
exit "$status"
