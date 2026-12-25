#!/usr/bin/env bash
# #568 evidence on SpringBoard: both timers, suspended rollover, Switch side and Stop.
# CI job ci-ios-timer: builds the signed app itself; never locks a simulator outside CI.
set -euo pipefail
# shellcheck source=scripts/app-group.sh
source "$(dirname "${BASH_SOURCE[0]}")/app-group.sh"
out="${RUNNER_TEMP:?}/feed-timer-shots"
mkdir -p "$out"
# Agent QA's idb (companion 1.7.8, fb-idb 1.7.7), installed while the app builds.
(export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
 brew tap facebook/fb && brew install --quiet facebook/fb/idb-companion && pipx install --quiet fb-idb==1.7.7) \
  > "$RUNNER_TEMP/idb-install.log" 2>&1 &
idb_install=$!
device_type=com.apple.CoreSimulator.SimDeviceType.iPhone-17
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
  # The image's iPhone 17 on the newest iOS 27+ runtime: creating one failed as "Incompatible device" (17de8c2's
  # round) and a new phone migrates 7-11 min. The ephemeral runner discards it.
  pick="$(xcrun simctl list devices available -j | jq -er --arg device "$device_type" '
    [.devices | to_entries[] | select(.key | test("SimRuntime\\.iOS-[0-9-]+$"))
     | (.key | capture("iOS-(?<v>[0-9-]+)$").v | split("-") | map(tonumber)) as $v
     | select($v[0] >= 27) | .value[] | select(.deviceTypeIdentifier == $device)
     | {udid, v: $v, os: ($v | map(tostring) | join("."))}]
    | max_by(.v) | select(. != null) | [.udid, .os] | @tsv')" || { echo "::error::No iOS 27+ iPhone 17 simulator on this runner." >&2; exit 1; }
  IFS=$'\t' read -r udid sim_os <<< "$pick"
else
  runtime="$(xcrun simctl list runtimes -j | jq -er --arg device "$device_type" '
    [.runtimes[] | select(.isAvailable and (.identifier | contains(".iOS-")))
     | select(any(.supportedDeviceTypes[]?; .identifier == $device))
     | {identifier, v: (.version | split(".") | map(tonumber))} | select(.v[0] >= 27)] | max_by(.v).identifier')"
  udid="$(xcrun simctl create FeedTimerCapture "$device_type" "$runtime")"
  sim_os="${runtime##*.iOS-}"
  sim_os="${sim_os//-/.}"
  trap 'xcrun simctl delete "$udid"' EXIT
fi
# Boot now: data migration overlaps the build (ci-ios.sh does the same).
xcrun simctl boot "$udid" 2>/dev/null || true
args=(-project Changelog.xcodeproj -scheme Changelog -onlyUsePackageVersionsFromResolvedFile
      -destination "platform=iOS Simulator,id=$udid" -derivedDataPath "$RUNNER_TEMP/derived")
xcodebuild "${args[@]}" "${simulator_signing_args[@]}" build-for-testing
check_app_group "$RUNNER_TEMP/derived/Build/Products/Debug-iphonesimulator/Changelog.app"
xcrun simctl bootstatus "$udid" -b
xcrun simctl ui "$udid" appearance light
if ! wait "$idb_install"; then
  cat "$RUNNER_TEMP/idb-install.log" >&2
  echo "::error::idb install failed."
  exit 1
fi
command -v idb >/dev/null
# --version reports build time, not the release. Check the linked Homebrew executable.
companion="$(brew --cellar facebook/fb/idb-companion)/1.7.8/bin/idb_companion"
if [[ ! "$(command -v idb_companion)" -ef "$companion" ]]; then
  echo "::error::Feed timer capture requires idb-companion 1.7.8 on PATH."
  exit 1
fi
echo "Feed timer: $(git rev-parse HEAD), iPhone 17, iOS $sim_os ($udid)"
# xcfail: a red capture annotates its assertion, so the repair note quotes it (#598: FeedTimerTour.swift:91).
rm -f "$out/launch-request" "$out/launched"
TEST_RUNNER_FRESH_TIMER_SIMULATOR=1 TEST_RUNNER_TIMER_SHOTS="$out" \
  python3 -I "$(dirname "${BASH_SOURCE[0]}")/xcfail.py" 1 xcodebuild "${args[@]}" "${simulator_signing_args[@]}" \
    -parallel-testing-enabled NO -only-testing:QATour/FeedTimerTour \
    -resultBundlePath "$RUNNER_TEMP/FeedTimer.xcresult" test-without-building &
tour=$!
# #598: testmanagerd keeps an app it launches awake until the test ends. Once xcodebuild has installed the app,
# the tour asks for a launch outside the test manager, with its QA arguments, and attaches.
while kill -0 "$tour" 2>/dev/null && [[ ! -e "$out/launch-request" ]]; do sleep 1; done
if [[ -e "$out/launch-request" ]]; then
  # Agent QA's path: install, then launch. Run 51385471486: launch alone failed (FBSOpenApplicationServiceErrorDomain
  # 4, no app process), so on failure show whether the app is installed and what FrontBoard said.
  if xcrun simctl install "$udid" "$RUNNER_TEMP/derived/Build/Products/Debug-iphonesimulator/Changelog.app" &&
    xcrun simctl launch "$udid" com.kivarsha.changelog -AppleLanguages "(en)" -AppleLocale en_US -qaTimerCapture
  then
    touch "$out/launched"
  else
    echo "::error::simctl could not launch the app for the feed timer tour."
    xcrun simctl get_app_container "$udid" com.kivarsha.changelog || true
    xcrun simctl spawn "$udid" log show --last 2m --style compact \
      --predicate 'eventMessage CONTAINS "com.kivarsha.changelog"' 2>/dev/null |
      grep -iE "den(y|ied)|fail|error|launch" | tail -n 40 || true
  fi
fi
if ! wait "$tour"; then
  # #598 "Expected suspension after Home": RunningBoard names what kept the app running (states, assertions).
  # App process only (not the test runner). Assertions keep their attribute lines (reason, flags); states print
  # one line, so launch-time assertions (run 51351971527: testmanagerd 4671) stay inside the cap.
  echo "RunningBoard, last 4 min (app<com.kivarsha.changelog>):"
  xcrun simctl spawn "$udid" log show --last 4m --style compact --predicate \
    'subsystem == "com.apple.runningboard" AND eventMessage CONTAINS "app<com.kivarsha.changelog("' 2>/dev/null |
    awk '/^[0-9][0-9][0-9][0-9]-/ {
      if (/Calculated state/) { print; keep = 0; next }
      keep = /Acquiring assertion|Invalidating assertion|uspend/
    } keep' |
    tail -n 400 || true
  exit 65
fi

# The Lock Screen card has no accessibility tree (run 50547164797). Share the Island OCR parser.
# Vision runs inside the simulator: on the macOS CI host it fails (run 50548936390).
ocr="$RUNNER_TEMP/ocr-lines"
xcrun --sdk iphonesimulator swiftc -O -swift-version 6 -D LOCK_PROOF \
  -target "arm64-apple-ios$sim_os-simulator" -o "$ocr" \
  QATour/FeedTimerTour.swift "$(dirname "${BASH_SOURCE[0]}")/ocr-lines.swift"
read_text() { xcrun simctl spawn "$udid" "$ocr" "$1"; }

# XCUIDevice exposes Home but not Lock. Use Agent QA's idb hardware input to lock, then wake.
# No relaunch: a launch without -qaTimerCapture loads the real journal and FeedTimers.reconcile ends the
# tour's activity (run 50544978071: Lock Screen empty after relaunch).
idb ui button LOCK --udid "$udid"
sleep 2
idb ui button LOCK --udid "$udid"
for mode in light dark; do
  xcrun simctl ui "$udid" appearance "$mode"
  pump_stop=""
  spread=""
  for _ in {1..20}; do
    sleep 1
    tree="$(idb ui describe-all --udid "$udid" --json)" || continue
    # First activity on this phone: iOS asks on the Lock Screen, "Allow Live Activities from Changelog?"
    # (run 50544978071, job 155970954916). Tap Allow; the card then shows the timer.
    allow="$(jq -r '[.. | objects | select(.AXLabel == "Allow" and .AXUniqueId == "swipe-action-button-identifier")
      | .frame // (.AXFrame | [scan("[0-9.]+") | tonumber] | {x: .[0], y: .[1], width: .[2], height: .[3]})
      | "\(.x + .width / 2 | floor) \(.y + .height / 2 | floor)"] | first // empty' <<< "$tree")"
    if [[ -n "$allow" ]]; then
      read -r x y <<< "$allow"
      idb ui tap --udid "$udid" "$x" "$y"
      continue
    fi
    shot="$RUNNER_TEMP/lock-$mode.png"
    xcrun simctl io "$udid" screenshot "$shot" >/dev/null 2>&1 || continue
    result="$(read_text "$shot" 2>/dev/null)" || continue
    if [[ "$result" =~ ^allow\ ([0-9]+)\ ([0-9]+)$ ]]; then
      idb ui tap --udid "$udid" "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
      continue
    fi
    # Two cards from one app can stack until tapped: tap the stack once, keep the frame from before.
    if [[ -z "$spread" && "$result" =~ below\ ([0-9]+)\ ([0-9]+)$ ]]; then
      spread=1
      cp "$shot" "$out/$mode-lock-stacked.png"
      idb ui tap --udid "$udid" "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
      continue
    fi
    [[ "$result" =~ ^[0-9]+\ [0-9]+$ ]] || continue
    pump_stop="$result"
    mv "$shot" "$out/$mode-live-lock-screen.png"
    break
  done
  if [[ -z "$pump_stop" ]]; then
    xcrun simctl io "$udid" screenshot "$out/$mode-lock-screen-miss.png" || true
    read_text "$out/$mode-lock-screen-miss.png" || true
    echo "::error::Expected Nursing and Pumping with minutes and actions on $mode Lock Screen."
    exit 1
  fi
  for surface in live-lock-screen live-island pump-island; do
    if [[ "$(file -b --mime-type "$out/$mode-$surface.png")" != image/png ]]; then
      echo "::error::Missing $mode $surface timer evidence (#568)."
      exit 1
    fi
  done
done

# Stop only after both appearances. Nursing must remain on the locked phone.
read -r x y <<< "$pump_stop"
idb ui tap --udid "$udid" "$x" "$y"
for _ in {1..15}; do
  sleep 1
  shot="$RUNNER_TEMP/lock-after-stop.png"
  xcrun simctl io "$udid" screenshot "$shot" >/dev/null 2>&1 || continue
  result="$(read_text "$shot" 2>/dev/null)" || continue
  if [[ "$result" == nursing-only* ]]; then
    mv "$shot" "$out/lock-pump-stopped.png"
    exit 0
  fi
done
xcrun simctl io "$udid" screenshot "$out/lock-stop-miss.png" || true
read_text "$out/lock-stop-miss.png" || true
echo "::error::Lock Screen Stop did not leave only Nursing."
exit 1
