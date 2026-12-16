#!/usr/bin/env bash
# iOS CI shards (coordinator 2026-12-16: PR ci-ios wall time <= 30 min, full coverage; one job took 32-38 min).
#   ci-ios.sh test      unit tests + light/AX capture (PR), or the whole suite without capture (merge group, main)
#   ci-ios.sh screens   Home/Lock widgets, night/night-AX, dark + Increase Contrast capture (PR only)
#   ci-ios.sh extract test|screens    copy each shard's validated screenshots to $RUNNER_TEMP/quick-log-shots
#   ci-ios.sh failures test|screens   export XCTest failure attachments to $RUNNER_TEMP/ci-ios-failure
set -euo pipefail

night_tests=(QuickLogUITests/QuickLogScreenshotTests/testSyntheticQuickLogNight
             QuickLogUITests/QuickLogScreenshotTests/testSyntheticQuickLogNightAX)
dark_test=QuickLogUITests/QuickLogScreenshotTests/testSyntheticQuickLogDark
contrast_test=QuickLogUITests/QuickLogScreenshotTests/testSyntheticQuickLogIncreasedContrast

bundles() {
  case "$1" in
    test) echo QuickLog ;;
    screens) echo Widget QuickLogNight QuickLogDark QuickLogContrast ;;
    *) exit 2 ;;
  esac
}

# Widgets read the journal through the App Group: Xcode links simulator entitlements into the executable
# only when it signs (#313), so check both bundles before any capture.
check_app_group() {
  local app="$RUNNER_TEMP/derived/Build/Products/Debug-iphonesimulator/Changelog.app" arch
  arch="$(uname -m)"
  for bundle in "$app" "$app/PlugIns/ChangelogWidgets.appex"; do
    codesign --verify "$bundle"
    executable="${bundle##*/}"
    if ! xcrun llvm-objdump --macho --arch="$arch" --no-leading-headers \
      --section=__TEXT,__entitlements "$bundle/${executable%.*}" | python3 -I -c '
import plistlib, sys
# Mach-O dumps print arm64 data as little-endian words, with any tail as bytes.
data = b"".join(
    bytes.fromhex(word)[::(-1 if len(word) == 8 else 1)]
    for line in sys.stdin for word in line.split()[1:]
)
groups = plistlib.loads(data).get("com.apple.security.application-groups", []) if data else []
sys.exit("group.com.kivarsha.changelog" not in groups)
'; then
      echo "::error::$executable lacks the widget App Group in its simulator entitlements."
      exit 1
    fi
  done
}

pick_simulator() {
  for attempt in 1 2 3; do
    if simulator="$(xcrun simctl list devices available -j | jq -er '
      [
        (.devices // {}) | to_entries[]
        | (.key | capture("^com\\.apple\\.CoreSimulator\\.SimRuntime\\.iOS-(?<os>[0-9]+(-[0-9]+)*)$").os) as $os
        | .value[]?
        | select(.isAvailable != false and (.name | startswith("iPhone "))
                  and (.udid // "" | test("^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$"; "i")))
        | {name, udid, deviceTypeIdentifier, os: ($os | split("-") | map(tonumber))}
      ] as $phones
      | ([$phones[] | select(.name == "iPhone 17")] | max_by(.os)) // $phones[0]
      | select(. != null)
      | [.udid, .name, (.os | join(".")), .deviceTypeIdentifier] | @tsv
    ')"; then
      return
    fi
    if [ "$attempt" -eq 3 ]; then
      echo "No available iPhone simulator found after $attempt attempts. Installed simulator runtimes:" >&2
      xcrun simctl list runtimes >&2 || true
      exit 1
    fi
    delay=$((attempt * 5))
    echo "iPhone simulator not found (attempt $attempt/3); retrying in ${delay}s." >&2
    sleep "$delay"
  done
}

run_shard() {
  local shard="$1"
  pick_simulator
  IFS=$'\t' read -r sim_udid sim_name sim_os _ <<< "$simulator"
  echo "Using simulator: $sim_name, iOS $sim_os ($sim_udid)"
  build_args=(-project Changelog.xcodeproj -scheme Changelog -destination "platform=iOS Simulator,id=$sim_udid")
  if [[ "$shard" == screens ]]; then
    build_args+=(-derivedDataPath "$RUNNER_TEMP/derived"
                 CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=)
  else
    build_args+=(CODE_SIGNING_ALLOWED=NO)
  fi
  if [[ "${CAPTURE_QUICK_LOG:-}" != true ]]; then
    [[ "$shard" == test ]] || { echo "::error::ci-ios-screens captures on pull requests only." >&2; exit 1; }
    xcodebuild "${build_args[@]}" -skip-testing:QATour build test
    return
  fi
  # The image's phone has never run this app on an ephemeral runner: fresh for the journal.
  export TEST_RUNNER_FRESH_QUICK_LOG_SIMULATOR=1
  # Fresh-simulator UI launch can time out on busy runners (#214): retry a failed test once.
  # PR runs only; merge group and main push stay single-shot.
  result_args=(-parallel-testing-enabled NO -retry-tests-on-failure -test-iterations 2)
  # Build first, then boot; tests start while data migration finishes (build 1.5 min uncontended; first
  # UI test still waits ~7-11 min for migration per runner, runs 49780087643, 49794305943).
  xcodebuild "${build_args[@]}" build-for-testing
  if [[ "$shard" == screens ]]; then check_app_group; fi
  xcrun simctl boot "$sim_udid"
  xcrun simctl ui "$sim_udid" appearance light
  if [[ "$shard" == test ]]; then
    xcodebuild "${build_args[@]}" "${result_args[@]}" \
      "-skip-testing:${night_tests[0]}" "-skip-testing:${night_tests[1]}" \
      "-skip-testing:$dark_test" "-skip-testing:$contrast_test" -skip-testing:QATour \
      -resultBundlePath "$RUNNER_TEMP/QuickLog.xcresult" test-without-building
    return
  fi
  # Widgets first, on the untouched phone: the test places them once and captures light, then dark (each
  # extra fresh simulator costs a 7-11 min migration). No retry: a second attempt finds them placed.
  widget_status=0
  TEST_RUNNER_FRESH_WIDGET_SIMULATOR=1 xcodebuild "${build_args[@]}" -parallel-testing-enabled NO \
    -only-testing:QuickLogUITests/WidgetScreenshotTests \
    -resultBundlePath "$RUNNER_TEMP/Widget.xcresult" test-without-building || widget_status=$?
  # Night and night-AX moved here to balance the shards (#333 run 49825215776: test shard 36.7 min).
  # The widget pass leaves the phone dark.
  xcrun simctl ui "$sim_udid" appearance light
  xcodebuild "${build_args[@]}" "${result_args[@]}" \
    "-only-testing:${night_tests[0]}" "-only-testing:${night_tests[1]}" \
    -resultBundlePath "$RUNNER_TEMP/QuickLogNight.xcresult" test-without-building
  xcrun simctl ui "$sim_udid" appearance dark
  xcodebuild "${build_args[@]}" "${result_args[@]}" "-only-testing:$dark_test" \
    -resultBundlePath "$RUNNER_TEMP/QuickLogDark.xcresult" test-without-building
  xcrun simctl ui "$sim_udid" increase_contrast enabled
  contrast_status=0
  TEST_RUNNER_QUICK_LOG_INCREASED_CONTRAST=1 \
    xcodebuild "${build_args[@]}" "${result_args[@]}" "-only-testing:$contrast_test" \
      -resultBundlePath "$RUNNER_TEMP/QuickLogContrast.xcresult" test-without-building || contrast_status=$?
  xcrun simctl ui "$sim_udid" increase_contrast disabled
  if [[ "$widget_status" != 0 ]]; then return "$widget_status"; fi
  return "$contrast_status"
}

extract() {
  local shard="$1" modes attachments="$RUNNER_TEMP/quick-log-attachments" screenshots="$RUNNER_TEMP/quick-log-shots"
  mkdir -p "$screenshots"
  for bundle in $(bundles "$shard"); do
    xcrun xcresulttool export attachments --path "$RUNNER_TEMP/$bundle.xcresult" \
      --output-path "$attachments-$bundle" >/dev/null
  done
  if [[ "$shard" == test ]]; then modes="light ax"; else modes="night night-ax dark contrast-light contrast-night"; fi
  for mode in $modes; do
    source="$attachments-QuickLog"
    test_id="QuickLogScreenshotTests/testSyntheticQuickLog()"
    if [[ "$mode" == dark ]]; then
      source="$attachments-QuickLogDark"
      test_id="QuickLogScreenshotTests/testSyntheticQuickLogDark()"
    elif [[ "$mode" == night ]]; then
      source="$attachments-QuickLogNight"
      test_id="QuickLogScreenshotTests/testSyntheticQuickLogNight()"
    elif [[ "$mode" == night-ax ]]; then
      source="$attachments-QuickLogNight"
      test_id="QuickLogScreenshotTests/testSyntheticQuickLogNightAX()"
    elif [[ "$mode" == contrast-* ]]; then
      source="$attachments-QuickLogContrast"
      test_id="QuickLogScreenshotTests/testSyntheticQuickLogIncreasedContrast()"
    fi
    pages="$(jq -er --arg mode "$mode" --arg test_id "$test_id" '
      [.[] | select(.testIdentifier | endswith($test_id))
       | .attachments[]
       | (.suggestedHumanReadableName | capture("^(?<name>(?<screen>quick-log|timeline|growth)-" + $mode + "-(?<page>[1-8]|idle|nursing|pumping|both|bottle-sheet|pump-sheet|pump-after-stop))(?:_[^/]+\\.png|\\.png)?$")) as $shot
       | $shot + {file: .exportedFileName}]
      | map(select(.page | test("^[1-8]$"))) as $pages
      | ($pages | group_by(.screen)) as $groups
      | select(($groups | map(.[0].screen)) == (if $mode == "night-ax" then
            ["quick-log", "timeline"]
          elif $mode | startswith("contrast-") then ["quick-log"]
          else ["growth", "quick-log", "timeline"] end))
      | select(if $mode | startswith("contrast-") then ($pages | map(.page)) == ["1"] else true end)
      | select(all($groups[]; map(.page | tonumber) | sort == [range(1; length + 1)]))
      | (. - $pages | map(select(.screen == "quick-log") | .page) | sort) as $states
      | select($states == (if $mode == "light" or $mode == "night" then
            ["both", "bottle-sheet", "idle", "nursing", "pump-after-stop", "pump-sheet", "pumping"]
          elif $mode == "ax" then ["nursing"]
          else [] end))
      | map(select(.screen == "quick-log" or (.page | test("^[1-8]$"))))
      | .[] | [.name, .file] | @tsv
    ' "$source/manifest.json")"
    copy "$source" "$pages"
  done
  if [[ "$shard" == screens ]]; then
    source="$attachments-Widget"
    if ! shots="$(jq -er '
      [.[] | select(.testIdentifier | endswith("WidgetScreenshotTests/testSyntheticWidgets()"))
       | .attachments[]
       | (.suggestedHumanReadableName | capture("^(?<name>widget-(home|lock)-(light|dark))(?:_[^/]+\\.png|\\.png)?$")) as $shot
       | $shot + {file: .exportedFileName}]
      | sort_by(.name)
      | select(map(.name) == ["widget-home-dark", "widget-home-light", "widget-lock-dark", "widget-lock-light"])
      | .[] | [.name, .file] | @tsv
    ' "$source/manifest.json")"; then
      echo "::error::Widget evidence blocked: need one Home and one Lock PNG per appearance."
      exit 1
    fi
    copy "$source" "$shots"
  fi
}

copy() {
  while IFS=$'\t' read -r name filename; do
    [[ "$filename" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]
    [[ "$(file -b --mime-type "$1/$filename")" == image/png ]]
    cp "$1/$filename" "$RUNNER_TEMP/quick-log-shots/$name.png"
  done <<< "$2"
}

failures() {
  for bundle in $(bundles "$1"); do
    if [[ -d "$RUNNER_TEMP/$bundle.xcresult" ]]; then
      xcrun xcresulttool export attachments --path "$RUNNER_TEMP/$bundle.xcresult" \
        --output-path "$RUNNER_TEMP/ci-ios-failure/$bundle" --only-failures
    fi
  done
}

case "${1:-}" in
  test|screens) bundles "$1" >/dev/null; run_shard "$1" ;;
  extract) bundles "${2:-}" >/dev/null; extract "$2" ;;
  failures) bundles "${2:-}" >/dev/null; failures "$2" ;;
  *) echo "Usage: ci-ios.sh test|screens|extract SHARD|failures SHARD" >&2; exit 2 ;;
esac
