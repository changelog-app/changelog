#!/usr/bin/env bash
# QA tour (owner request 2026-12-15): every shipped flow on a fresh iPhone simulator, synthetic entries.
# Writes PNGs + manifest.json to QA_TOUR_DIR. Step failures are evidence, not job failures;
# only a broken harness (build, crash, no manifest) fails.
set -euo pipefail
# shellcheck source=scripts/app-group.sh
source "$(dirname "${BASH_SOURCE[0]}")/app-group.sh"
out="${QA_TOUR_DIR:?}"
# Coordinator 2026-12-18 (option B): nightly CI runs `shipped` (shipped flows + tab titles) and `modes` (the per-mode
# tour) as two 60-min jobs; job `qa-tour` merges and validates. `all` (default) runs both here.
part="${QA_TOUR_PART:-all}"
if [[ ! "$part" =~ ^(all|shipped|modes)$ ]]; then
  echo "::error::QA_TOUR_PART must be all, shipped or modes." >&2
  exit 1
fi
summary="${GITHUB_STEP_SUMMARY:-/dev/null}"
mkdir -p "$out"
xcodegen generate

# Newest iOS 27+ runtime (owner decision 2026-12-17: iOS 27 only); prefer iPhone 17 on it.
pick="$(xcrun simctl list devices available -j | jq -er '
  [.devices | to_entries[] | select(.key | test("SimRuntime\\.iOS-[0-9-]+$")) | .key as $runtime
   | ($runtime | capture("iOS-(?<v>[0-9-]+)$").v | split("-") | map(tonumber)) as $v | select($v[0] >= 27)
   | .value[] | select(.name | startswith("iPhone "))
   | {type: .deviceTypeIdentifier, $runtime, name, v: $v}]
  | (map(select(.name == "iPhone 17")) | max_by(.v)) // max_by(.v)
  | [.type, .runtime, .name, (.v | map(tostring) | join("."))] | @tsv')" ||
  { echo "::error::No iOS 27 iPhone simulator runtime." >&2; exit 1; }
IFS=$'\t' read -r sim_type runtime sim_name sim_os <<< "$pick"
udid=""
compact_udid=""
cleanup() {
  if [[ -n "$compact_udid" ]]; then xcrun simctl delete "$compact_udid" >/dev/null 2>&1 || true; fi
  if [[ -n "$udid" ]]; then xcrun simctl delete "$udid" >/dev/null 2>&1 || true; fi
}
trap cleanup EXIT

merge_pass() {
  local destination="$1" pass="$2"
  jq -e --slurpfile pass "$pass/manifest.json" '
    select(any($pass[0].steps[]; .mode == "dark"))
    | .steps += [$pass[0].steps[] | . + {device: $pass[0].device}]
  ' "$destination/manifest.json" > "$destination/manifest-merged.json"
  mv "$destination/manifest-merged.json" "$destination/manifest.json"
  mv "$pass"/*.png "$destination/"
  rm "$pass/manifest.json"
  rmdir "$pass"
}

compact_simulator() {
  local model type
  # Rank smaller screen widths first; create also checks that the type supports this runtime.
  local -a models=("iPhone SE (3rd generation)" "iPhone 13 mini" "iPhone 12 mini"
    "iPhone SE (2nd generation)" "iPhone 17e" "iPhone 16e" "iPhone 14" "iPhone 13"
    "iPhone 12" "iPhone 16" "iPhone 15" "$sim_name")
  local types
  types="$(xcrun simctl list devicetypes -j)"
  for model in "${models[@]}"; do
    type="$(jq -r --arg name "$model" '.devicetypes[] | select(.name == $name) | .identifier' <<< "$types")"
    [[ -n "$type" ]] || continue
    if compact_udid="$(xcrun simctl create QATourTabTitles "$type" "$runtime" 2>/dev/null)" &&
      xcrun simctl bootstatus "$compact_udid" -b >/dev/null 2>&1; then
      compact_name="$model"
      return
    fi
    if [[ -n "$compact_udid" ]]; then xcrun simctl delete "$compact_udid" >/dev/null 2>&1 || true; fi
  done
  compact_name="$sim_name"
  compact_udid="$(xcrun simctl create QATourTabTitles "$sim_type" "$runtime")"
  xcrun simctl bootstatus "$compact_udid" -b >/dev/null
}

tab_titles() {
  local destination="$1" app container journal
  local compact_name
  compact_simulator
  xcrun simctl status_bar "$compact_udid" override --time "9:41" --dataNetwork wifi \
    --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 \
    --batteryState discharging --batteryLevel 100
  local -a compact_args=(-project Changelog.xcodeproj -scheme Changelog -onlyUsePackageVersionsFromResolvedFile
    -destination "platform=iOS Simulator,id=$compact_udid"
    -derivedDataPath "$RUNNER_TEMP/qa-derived" CODE_SIGNING_ALLOWED=NO)
  # Both iPhones use the same simulator runtime and architecture.
  if [[ "${QA_TOUR_TAB_TITLES_ONLY:-0}" == 1 ]]; then
    xcodebuild "${compact_args[@]}" -quiet build-for-testing
  fi
  app="$RUNNER_TEMP/qa-derived/Build/Products/Debug-iphonesimulator/Changelog.app"
  xcrun simctl install "$compact_udid" "$app"
  container="$(xcrun simctl get_app_container "$compact_udid" com.kivarsha.changelog data)"
  journal="$container/tmp/QATour/00000000-0000-4000-8000-000000000346/CareJournal"
  mkdir -p "$journal"
  cp QATour/tab-title-journal.jsonl "$journal/events.jsonl"

  local capture_only="${QA_TOUR_TAB_TITLES_CAPTURE_ONLY:-0}"
  export TEST_RUNNER_QA_TOUR_COMMIT="${QA_TOUR_COMMIT:-${GITHUB_SHA:-local}}"
  local mode dir
  for mode in light dark; do
    dir="$destination"
    if [[ "$mode" == dark ]]; then dir="$destination/dark"; fi
    xcrun simctl ui "$compact_udid" appearance "$mode"
    TEST_RUNNER_QA_TOUR_MODE="$mode" TEST_RUNNER_QA_TOUR_DIR="$dir" \
      TEST_RUNNER_QA_TOUR_DEVICE="$compact_name, iOS $sim_os" \
      TEST_RUNNER_QA_TOUR_TAB_TITLES_CAPTURE_ONLY="$capture_only" \
      xcodebuild "${compact_args[@]}" -parallel-testing-enabled NO \
        -only-testing:QATour/TabTitlesTour/testEvidence \
        -resultBundlePath "$RUNNER_TEMP/QATour-tab-titles-$mode.xcresult" test-without-building
  done
  merge_pass "$destination" "$destination/dark"
}

# For before evidence, keep this harness and fixture; build the base App with capture-only set.
if [[ "${QA_TOUR_TAB_TITLES_ONLY:-0}" == 1 ]]; then
  tab_titles "$out"
  exit
fi

udid="$(xcrun simctl create QATour "$sim_type" "$runtime")"
xcrun simctl bootstatus "$udid" -b >/dev/null
# Siri step: enable the assistant on the fresh simulator; the step records a failure if Siri still can't answer.
xcrun simctl spawn "$udid" defaults write com.apple.assistant.support "Assistant Enabled" -bool true || true
echo "QA tour on $sim_name, iOS $sim_os ($udid)"

args=(-project Changelog.xcodeproj -scheme Changelog -destination "platform=iOS Simulator,id=$udid"
      -onlyUsePackageVersionsFromResolvedFile -derivedDataPath "$RUNNER_TEMP/qa-derived" "${simulator_signing_args[@]}")
xcodebuild "${args[@]}" -quiet build-for-testing
check_app_group "$RUNNER_TEMP/qa-derived/Build/Products/Debug-iphonesimulator/Changelog.app"
export TEST_RUNNER_QA_TOUR_COMMIT="${GITHUB_SHA:-local}"
export TEST_RUNNER_QA_TOUR_DEVICE="$sim_name, iOS $sim_os"
if [[ "$part" != modes ]]; then
  for mode in light dark; do
    dir="$out"
    if [[ "$mode" == dark ]]; then dir="$out/dark"; fi
    xcrun simctl ui "$udid" appearance "$mode"
    TEST_RUNNER_QA_TOUR_MODE="$mode" TEST_RUNNER_QA_TOUR_DIR="$dir" \
      xcodebuild "${args[@]}" -parallel-testing-enabled NO \
        -only-testing:QATour/ShippedFlowsTests \
        -resultBundlePath "$RUNNER_TEMP/QATour-shipped-$mode.xcresult" test-without-building
  done
  merge_pass "$out" "$out/dark"
  tab_titles "$out/tab-titles"
  merge_pass "$out" "$out/tab-titles"
  if [[ "$part" == shipped ]]; then exit; fi
fi

export TEST_RUNNER_QA_TOUR_DIR="$out/baseline"
status=0
# One run per mode: XCUIDevice appearance alone leaves the app light (#211), so set it on the simulator first.
# QA_TOUR_MODES: modes to run (coordinator 2026-12-19: nightly runs light and AX5 as separate jobs).
read -r -a modes <<< "${QA_TOUR_MODES:-light dark ax5}"
for mode in "${modes[@]}"; do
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
# Part `modes` writes its steps to modes.json; job `qa-tour` adds them to the shipped manifest.
target="$out/manifest.json"
if [[ "$part" == modes ]]; then
  echo '{"steps": []}' > "$out/modes.json"
  target="$out/modes.json"
fi
jq --slurpfile baseline "$manifest" '
  .steps += [$baseline[0].steps[]
    | select((.flow | IN("growth", "note", "caregivers", "settings", "backup", "log-sheets"))
        or .id == "timeline-log-picker" or (.id | startswith("timeline-dayline")))
    | {id, mode, audit, source: .screenshot, screenshot: "\(.mode)-\(.id).png",
       status: (if .status == "pass" then "passed" else "failed" end),
       reason: (if .status == "pass" then null else ((.failures + [.note // empty]) | join("; ")) end)}]
' "$target" > "$out/manifest-merged.json"
while IFS=$'\t' read -r source screenshot; do
  cp "$out/baseline/$source" "$out/$screenshot"
done < <(jq -r '.steps[] | select(has("source")) | [.source, .screenshot] | @tsv' "$out/manifest-merged.json")
jq 'del(.steps[].source)' "$out/manifest-merged.json" > "$target"
rm "$out/manifest-merged.json"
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
