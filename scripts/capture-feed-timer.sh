#!/usr/bin/env bash
# Requires the signed ci-ios-screens build. Never lock a pre-existing simulator.
set -euo pipefail
out="${RUNNER_TEMP:?}/feed-timer-shots"
mkdir "$out"
command -v idb >/dev/null
# --version reports build time, not the release. Check the linked Homebrew executable.
companion="$(brew --cellar facebook/fb/idb-companion)/1.7.8/bin/idb_companion"
if [[ ! "$(command -v idb_companion)" -ef "$companion" ]]; then
  echo "::error::Feed timer capture requires idb-companion 1.7.8 on PATH."
  exit 1
fi
device_type=com.apple.CoreSimulator.SimDeviceType.iPhone-17
runtimes="$(xcrun simctl list runtimes -j)"
runtime="$(jq -r --arg device "$device_type" '
  [.runtimes[] | select(.isAvailable and (.identifier | contains(".iOS-")))
   | select(any(.supportedDeviceTypes[]?; .identifier == $device))
   | {identifier, v: (.version | split(".") | map(tonumber))} | select(.v[0] >= 27)]
  | max_by(.v).identifier // empty' <<< "$runtimes")"
if [[ -z "$runtime" ]]; then
  seen="$(jq -r '[.runtimes[].identifier] | join(", ")' <<< "$runtimes")"
  echo "::error::No available iOS 27+ runtime supports $device_type. Runtimes seen: ${seen:-none}." >&2
  exit 1
fi
udid="$(xcrun simctl create FeedTimerCapture "$device_type" "$runtime")"
trap 'xcrun simctl delete "$udid"' EXIT
xcrun simctl bootstatus "$udid" -b
xcrun simctl ui "$udid" appearance light
echo "Feed timer: $(git rev-parse HEAD), iPhone 17, $runtime"
TEST_RUNNER_FRESH_TIMER_SIMULATOR=1 TEST_RUNNER_TIMER_SHOTS="$out" \
  xcodebuild -project Changelog.xcodeproj -scheme Changelog -onlyUsePackageVersionsFromResolvedFile \
    -destination "platform=iOS Simulator,id=$udid" -derivedDataPath "$RUNNER_TEMP/derived" \
    -parallel-testing-enabled NO -only-testing:QATour/FeedTimerTour \
    -resultBundlePath "$RUNNER_TEMP/FeedTimer.xcresult" test-without-building

# XCUIDevice exposes Home but not Lock. Use Agent QA's idb hardware input to lock, then wake.
xcrun simctl terminate "$udid" com.kivarsha.changelog || true
for attempt in 1 2 3; do
  if xcrun simctl launch "$udid" com.kivarsha.changelog; then break; fi
  if [[ "$attempt" == 3 ]]; then
    echo "::error::Could not launch com.kivarsha.changelog on $udid after 3 attempts."
    exit 1
  fi
  sleep 2
done
idb ui button LOCK --udid "$udid"
sleep 2
idb ui button LOCK --udid "$udid"
for mode in light dark; do
  xcrun simctl ui "$udid" appearance "$mode"
  previous=""
  for _ in {1..20}; do
    sleep 1
    reading="$(idb ui describe-all --udid "$udid" --json | jq -ers '
      [.. | objects | select(.AXUniqueId == "feedTimerLockScreen")
       | [.AXLabel, .AXValue] | map(strings) | join(" ")
       | select(contains("Feeding") and test("[0-9]"))] | unique | select(length == 1) | first')" || continue
    if [[ -n "$previous" && "$reading" != "$previous" ]]; then
      xcrun simctl io "$udid" screenshot "$out/$mode-live-lock-screen.png"
      break
    fi
    previous="$reading"
  done
  for surface in lock-screen island; do
    if [[ "$(file -b --mime-type "$out/$mode-live-$surface.png")" != image/png ]]; then
      echo "::error::Missing $mode $surface feed timer evidence (#288)."
      exit 1
    fi
  done
done
