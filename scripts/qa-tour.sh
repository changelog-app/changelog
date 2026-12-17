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
# Siri step: enable the assistant on the fresh simulator; the step records a failure if Siri still can't answer.
xcrun simctl spawn "$udid" defaults write com.apple.assistant.support "Assistant Enabled" -bool true || true
echo "QA tour on $sim_name, iOS $sim_os ($udid)"

args=(-project Changelog.xcodeproj -scheme Changelog -destination "platform=iOS Simulator,id=$udid"
      -onlyUsePackageVersionsFromResolvedFile -derivedDataPath "$RUNNER_TEMP/qa-derived" CODE_SIGNING_ALLOWED=NO)
xcodebuild "${args[@]}" -quiet build-for-testing
export TEST_RUNNER_QA_TOUR_COMMIT="${GITHUB_SHA:-local}"
export TEST_RUNNER_QA_TOUR_DEVICE="$sim_name, iOS $sim_os"
xcrun simctl ui "$udid" appearance light
TEST_RUNNER_QA_TOUR_DIR="$out" xcodebuild "${args[@]}" -parallel-testing-enabled NO \
  -only-testing:QATour/ShippedFlowsTests \
  -resultBundlePath "$RUNNER_TEMP/QATour-shipped.xcresult" test-without-building

export TEST_RUNNER_QA_TOUR_DIR="$out/baseline"
status=0
# One run per mode: XCUIDevice appearance alone leaves the app light (#211), so set it on the simulator first.
for mode in light dark night ax5; do
  xcrun simctl ui "$udid" appearance "$([ "$mode" = dark ] && echo dark || echo light)"
  TEST_RUNNER_QA_TOUR_MODE="$mode" xcodebuild "${args[@]}" -parallel-testing-enabled NO \
    -only-testing:QATour/QATourTests \
    -resultBundlePath "$RUNNER_TEMP/QATour-$mode.xcresult" test-without-building || status=$?
done

manifest="$out/baseline/manifest.json"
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
