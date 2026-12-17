#!/usr/bin/env bash
# iOS CI shards (coordinator 2026-12-16: PR ci-ios wall time <= 30 min, full coverage; one job took 32-38 min).
#   ci-ios.sh test      unit tests + light/AX capture (PR), or the whole suite without capture (merge group, main)
#   ci-ios.sh screens   night/night-AX, dark + Increase Contrast capture (PR only)
#   ci-ios.sh extract test|screens    copy each shard's validated screenshots to $RUNNER_TEMP/quick-log-shots
#   ci-ios.sh failures test|screens   export XCTest failure attachments to $RUNNER_TEMP/ci-ios-failure
set -euo pipefail

suite=QuickLogUITests/QuickLogScreenshotTests
night_tests=("$suite/testSyntheticQuickLogNight" "$suite/testSyntheticQuickLogNightAX"
             "$suite/testBackupExportNight" "$suite/testBackupRestoreNight" "$suite/testBackupHuckleberryNight")
dark_tests=("$suite/testSyntheticQuickLogDark" "$suite/testBackupExportDark" "$suite/testBackupRestoreDark"
            "$suite/testBackupHuckleberryDark")
contrast_test=QuickLogUITests/QuickLogScreenshotTests/testSyntheticQuickLogIncreasedContrast

bundles() {
  case "$1" in
    test) echo QuickLog ;;
    screens) echo QuickLogNight QuickLogDark QuickLogContrast ;;
    *) exit 2 ;;
  esac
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
  build_args=(-project Changelog.xcodeproj -scheme Changelog -onlyUsePackageVersionsFromResolvedFile
              -destination "platform=iOS Simulator,id=$sim_udid" CODE_SIGNING_ALLOWED=NO)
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
  xcrun simctl boot "$sim_udid"
  xcrun simctl ui "$sim_udid" appearance light
  if [[ "$shard" == test ]]; then
    xcodebuild "${build_args[@]}" "${result_args[@]}" \
      "${night_tests[@]/#/-skip-testing:}" "${dark_tests[@]/#/-skip-testing:}" \
      "-skip-testing:$contrast_test" -skip-testing:QATour \
      -resultBundlePath "$RUNNER_TEMP/QuickLog.xcresult" test-without-building
    return
  fi
  # Night and night-AX moved here to balance the shards (#333 run 49825215776: test shard 36.7 min).
  xcodebuild "${build_args[@]}" "${result_args[@]}" \
    "${night_tests[@]/#/-only-testing:}" \
    -resultBundlePath "$RUNNER_TEMP/QuickLogNight.xcresult" test-without-building
  xcrun simctl ui "$sim_udid" appearance dark
  xcodebuild "${build_args[@]}" "${result_args[@]}" "${dark_tests[@]/#/-only-testing:}" \
    -resultBundlePath "$RUNNER_TEMP/QuickLogDark.xcresult" test-without-building
  xcrun simctl ui "$sim_udid" increase_contrast enabled
  contrast_status=0
  TEST_RUNNER_QUICK_LOG_INCREASED_CONTRAST=1 \
    xcodebuild "${build_args[@]}" "${result_args[@]}" "-only-testing:$contrast_test" \
      -resultBundlePath "$RUNNER_TEMP/QuickLogContrast.xcresult" test-without-building || contrast_status=$?
  xcrun simctl ui "$sim_udid" increase_contrast disabled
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
      [.[] | (.testIdentifier | capture("QuickLogScreenshotTests/testBackup(?<screen>Export|Restore|Huckleberry)(?<mode>Light|Dark|Night)\\(\\)$")) as $test
       | select(($test.mode | ascii_downcase) == $mode)
       | ("backup-" + $mode + "-" + ($test.screen | ascii_downcase)) as $name
       | .attachments[] | select(.suggestedHumanReadableName | test("^" + $name + "(?:_[^/]+\\.png|\\.png)?$"))
       | {name: $name, file: .exportedFileName}] as $backup
      | select(($backup | map(.name) | sort) == (if $mode == "light" or $mode == "dark" or $mode == "night" then
            ["backup-\($mode)-export", "backup-\($mode)-huckleberry", "backup-\($mode)-restore"] else [] end))
      | [.[] | select(.testIdentifier | endswith($test_id))
       | .attachments[]
       | (.suggestedHumanReadableName | capture("^(?<name>(?<screen>quick-log|timeline|growth)-" + $mode + "-(?<page>[1-8]|idle(?:-bottom)?|nursing|pumping(?:-bottom)?|both(?:-bottom)?|bottle-sheet|pump-sheet|pump-after-stop|save-failed|practice))(?:_[^/]+\\.png|\\.png)?$")) as $shot
       | $shot + {file: .exportedFileName}]
      | map(select(.page | test("^[1-8]$"))) as $pages
      | ($pages | group_by(.screen)) as $groups
      | select(($groups | map(.[0].screen)) == (if $mode | startswith("contrast-") then ["quick-log"]
          else ["growth", "quick-log", "timeline"] end))
      | select(if $mode | startswith("contrast-") then ($pages | map(.page)) == ["1"] else true end)
      | select(all($groups[]; map(.page | tonumber) | sort == [range(1; length + 1)]))
      | map(select(.page == "practice")) as $practice
      | select(($practice | map(.screen) | sort) ==
          (if $mode == "night-ax" or ($mode | startswith("contrast-"))
           then [] else ["quick-log", "timeline"] end))
      | (. - $pages - $practice | map(select(.screen == "quick-log") | .page) | sort) as $states
      | select($states == (if $mode == "light" or $mode == "dark" or $mode == "night" then
           ["both", "both-bottom", "bottle-sheet", "idle", "nursing", "pump-after-stop", "pump-sheet", "pumping", "pumping-bottom"]
           + (if $mode == "dark" then [] else ["save-failed"] end)
          elif $mode == "ax" then ["nursing"]
          elif $mode == "night-ax" then ["both-bottom", "idle-bottom"]
          else [] end))
      | map(select(.screen == "quick-log" or .page == "practice" or (.page | test("^[1-8]$"))))
      | (. + $backup)[] | [.name, .file] | @tsv
    ' "$source/manifest.json")"
    while IFS=$'\t' read -r name filename; do
      [[ "$filename" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]
      [[ "$(file -b --mime-type "$source/$filename")" == image/png ]]
      cp "$source/$filename" "$screenshots/$name.png"
    done <<< "$pages"
  done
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
