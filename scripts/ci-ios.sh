#!/usr/bin/env bash
# iOS CI shards (coordinator 2026-12-16: PR ci-ios wall time <= 30 min, full coverage; one job took 32-38 min).
#   ci-ios.sh test      unit tests + light/AX/night capture (PR), or the whole suite without capture (merge group, main)
#   ci-ios.sh screens   night-AX, dark + Increase Contrast, then Home Screen widget capture (PR only)
#   ci-ios.sh extract test|screens    copy each shard's validated screenshots to $RUNNER_TEMP/quick-log-shots
#   ci-ios.sh failures test|screens   export XCTest failure attachments to $RUNNER_TEMP/ci-ios-failure
set -euo pipefail
# shellcheck source=scripts/app-group.sh
source "$(dirname "${BASH_SOURCE[0]}")/app-group.sh"

suite=QuickLogUITests/QuickLogScreenshotTests
night_ax_test=$suite/testSyntheticQuickLogNightAX
dark_tests=("$suite/testSyntheticQuickLogDark" "$suite/testBackupExportDark" "$suite/testBackupRestoreDark"
            "$suite/testBackupHuckleberryDark")
contrast_test=QuickLogUITests/QuickLogScreenshotTests/testSyntheticQuickLogIncreasedContrast

bundles() {
  case "$1" in
    test) echo QuickLog ;;
    screens) echo QuickLogNightAX QuickLogDark QuickLogContrast Widget ;;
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
        | select(.os[0] >= 27)
      ] as $phones
      | ([$phones[] | select(.name == "iPhone 17")] | max_by(.os)) // $phones[0]
      | select(. != null)
      | [.udid, .name, (.os | join(".")), .deviceTypeIdentifier] | @tsv
    ')"; then
      return
    fi
    if [ "$attempt" -eq 3 ]; then
      echo "No available iOS 27 iPhone simulator found after $attempt attempts. Installed simulator runtimes:" >&2
      xcrun simctl list runtimes >&2 || true
      exit 1
    fi
    delay=$((attempt * 5))
    echo "iPhone simulator not found (attempt $attempt/3); retrying in ${delay}s." >&2
    sleep "$delay"
  done
}

# Fast fail (coordinator 2026-12-19): stop at a test's last failed attempt, or once the sibling shard failed.
xcfail="$(dirname "${BASH_SOURCE[0]}")/xcfail.py"

run_shard() {
  local shard="$1"
  export SHARD="$shard"
  pick_simulator
  IFS=$'\t' read -r sim_udid sim_name sim_os _ <<< "$simulator"
  echo "Using simulator: $sim_name, iOS $sim_os ($sim_udid)"
  build_args=(-project Changelog.xcodeproj -scheme Changelog -onlyUsePackageVersionsFromResolvedFile
              -destination "platform=iOS Simulator,id=$sim_udid")
  if [[ "$shard" == screens ]]; then
    build_args+=(-derivedDataPath "$RUNNER_TEMP/derived"
                 "${simulator_signing_args[@]}")
  else
    build_args+=(CODE_SIGNING_ALLOWED=NO)
  fi
  if [[ "${CAPTURE_QUICK_LOG:-}" != true ]]; then
    [[ "$shard" == test ]] || { echo "::error::ci-ios-screens captures on pull requests only." >&2; exit 1; }
    python3 -I "$xcfail" 1 xcodebuild "${build_args[@]}" -skip-testing:QATour build test
    return
  fi
  # The image's phone has never run this app on an ephemeral runner: fresh for the journal.
  export TEST_RUNNER_FRESH_QUICK_LOG_SIMULATOR=1
  # Fresh-simulator UI launch can time out on busy runners (#214): retry a failed test once.
  # PR runs only; merge group and main push stay single-shot.
  result_args=(-parallel-testing-enabled NO -retry-tests-on-failure -test-iterations 2)
  # Boot while building (coordinator 2026-12-19, step 2): the first UI test waited ~6 min after a 3-min cached
  # build for data migration (run 50553359416); booting first overlaps the two.
  xcrun simctl boot "$sim_udid" &
  booting=$!
  xcodebuild "${build_args[@]}" build-for-testing
  if [[ "$shard" == screens ]]; then
    check_app_group "$RUNNER_TEMP/derived/Build/Products/Debug-iphonesimulator/Changelog.app"
  fi
  wait "$booting"
  xcrun simctl ui "$sim_udid" appearance light
  # Night runs here: with both night tests in screens, #333 run 49835436960 took test 15.5 min, screens 27.9;
  # widgets add ~1.5 min (#313 run 49762571216).
  if [[ "$shard" == test ]]; then
    python3 -I "$xcfail" 2 xcodebuild "${build_args[@]}" "${result_args[@]}" "-skip-testing:$night_ax_test" \
      "${dark_tests[@]/#/-skip-testing:}" "-skip-testing:$contrast_test" -skip-testing:QATour \
      -resultBundlePath "$RUNNER_TEMP/QuickLog.xcresult" test-without-building
    return
  fi
  # Night-AX first: its retry absorbs the fresh-simulator launch timeout (#214; #333 run 49835436960 failed the
  # first launch at 74 s), which the unretried widget pass cannot.
  python3 -I "$xcfail" 2 xcodebuild "${build_args[@]}" "${result_args[@]}" "-only-testing:$night_ax_test" \
    -resultBundlePath "$RUNNER_TEMP/QuickLogNightAX.xcresult" test-without-building
  xcrun simctl ui "$sim_udid" appearance dark
  python3 -I "$xcfail" 2 xcodebuild "${build_args[@]}" "${result_args[@]}" "${dark_tests[@]/#/-only-testing:}" \
    -resultBundlePath "$RUNNER_TEMP/QuickLogDark.xcresult" test-without-building
  xcrun simctl ui "$sim_udid" increase_contrast enabled
  TEST_RUNNER_QUICK_LOG_INCREASED_CONTRAST=1 \
    python3 -I "$xcfail" 2 xcodebuild "${build_args[@]}" "${result_args[@]}" "-only-testing:$contrast_test" \
      -resultBundlePath "$RUNNER_TEMP/QuickLogContrast.xcresult" test-without-building
  xcrun simctl ui "$sim_udid" increase_contrast disabled
  # Widgets last: after the widget test switched appearance on SpringBoard, every later app launch stayed light
  # (dark background red 241-243; runs 49981680020, 49992068582). Once: each extra fresh simulator costs a
  # 7-11 min migration. No retry: a second attempt finds them placed.
  xcrun simctl ui "$sim_udid" appearance light
  TEST_RUNNER_FRESH_WIDGET_SIMULATOR=1 python3 -I "$xcfail" 1 xcodebuild "${build_args[@]}" -parallel-testing-enabled NO \
    -only-testing:QuickLogUITests/WidgetScreenshotTests \
    -resultBundlePath "$RUNNER_TEMP/Widget.xcresult" test-without-building
}

extract() {
  local shard="$1" modes attachments="$RUNNER_TEMP/quick-log-attachments" screenshots="$RUNNER_TEMP/quick-log-shots"
  mkdir -p "$screenshots"
  for bundle in $(bundles "$shard"); do
    xcrun xcresulttool export attachments --path "$RUNNER_TEMP/$bundle.xcresult" \
      --output-path "$attachments-$bundle" >/dev/null
    # XCTest retry (-test-iterations 2): keep each test's last repetition, the one that passed. Earlier iterations'
    # attachments duplicated every page and the sets below failed (#401 run 50265498398: extract exit 4).
    manifest="$attachments-$bundle/manifest.json"
    jq 'group_by(.testIdentifier) | map((map(.attachments[] | .repetitionNumber // 1) | max) as $last
        | .[0] + {attachments: [.[].attachments[] | select((.repetitionNumber // 1) == $last)]})' \
      "$manifest" > "$manifest.last"
    mv "$manifest.last" "$manifest"
  done
  # Named sets, one file each in scripts/screenshot-sets/ (mode → exact PNG names from that mode's test). Owner
  # 2026-12-18: merge-main conflicts hit this file and tests/test_ci_ios.py; a PR adding a set adds one file only.
  local sets
  if ! sets="$(jq -es '
      def ok: type == "object" and (keys - ["light", "dark", "night", "ax", "night-ax", "contrast-light", "contrast-dark", "contrast-night"] | length == 0)
        and all(.[]; type == "array" and all(.[]; type == "string" and test("^[a-z0-9]+(-[a-z0-9]+)*$")));
      select(all(.[]; ok) and ([.[][][]] | length) == ([.[][][]] | unique | length))
      | reduce .[] as $set ({}; reduce ($set | to_entries[]) as $e (.; .[$e.key] += $e.value))
    ' "${BASH_SOURCE[0]%/*}/screenshot-sets/"*.json)"; then
    echo "::error::scripts/screenshot-sets: unknown mode, bad name, or a name in two sets."
    exit 1
  fi
  if [[ "$shard" == test ]]; then modes="light ax night"; else modes="night-ax dark contrast-light contrast-dark contrast-night"; fi
  for mode in $modes; do
    source="$attachments-QuickLog"
    test_id="QuickLogScreenshotTests/testSyntheticQuickLog()"
    if [[ "$mode" == dark ]]; then
      source="$attachments-QuickLogDark"
      test_id="QuickLogScreenshotTests/testSyntheticQuickLogDark()"
    elif [[ "$mode" == night ]]; then
      test_id="QuickLogScreenshotTests/testSyntheticQuickLogNight()"
    elif [[ "$mode" == night-ax ]]; then
      source="$attachments-QuickLogNightAX"
      test_id="QuickLogScreenshotTests/testSyntheticQuickLogNightAX()"
    elif [[ "$mode" == contrast-* ]]; then
      source="$attachments-QuickLogContrast"
      test_id="QuickLogScreenshotTests/testSyntheticQuickLogIncreasedContrast()"
    fi
    pages="$(jq -er --arg mode "$mode" --arg test_id "$test_id" --argjson sets "$sets" '
      def named($mode): $sets[$mode] // [];
      [.[] | (.testIdentifier | capture("QuickLogScreenshotTests/testBackup(?<screen>Export|Restore|Huckleberry)(?<mode>Light|Dark|Night)\\(\\)$")) as $test
       | select(($test.mode | ascii_downcase) == $mode)
       | ("backup-" + $mode + "-" + ($test.screen | ascii_downcase)) as $name
       | .attachments[] | select(.suggestedHumanReadableName | test("^" + $name + "(?:_[^/]+\\.png|\\.png)?$"))
       | {name: $name, file: .exportedFileName}] as $backup
      | select(($backup | map(.name) | sort) == (if $mode == "light" or $mode == "dark" or $mode == "night" then
            ["backup-\($mode)-export", "backup-\($mode)-huckleberry", "backup-\($mode)-restore"] else [] end))
      | [.[] | select(.testIdentifier | endswith($test_id)) | .attachments[]
       | (.suggestedHumanReadableName | capture("^(?<name>[a-z0-9-]+)(?:_[^/]+\\.png|\\.png)?$")) as $shot
       | select($shot.name | IN(named($mode)[])) | $shot + {file: .exportedFileName}] as $named
      | select(($named | map(.name) | sort) == (named($mode) | sort))
      | [.[] | select(.testIdentifier | endswith($test_id))
       | .attachments[]
       | (.suggestedHumanReadableName | capture("^(?<name>(?<screen>quick-log|timeline|growth)-" + $mode + "-(?<page>[1-8]|idle(?:-bottom)?|nursing|pumping(?:-bottom)?|both(?:-bottom)?|bottle-sheet|pump-sheet|pump-after-stop|save-failed|practice))(?:_[^/]+\\.png|\\.png)?$")) as $shot
       | $shot + {file: .exportedFileName}]
      | map(select(.page | test("^[1-8]$"))) as $pages
      | ($pages | group_by(.screen)) as $groups
      | select(($groups | map(.[0].screen)) == (if $mode == "contrast-dark" then []
          elif $mode | startswith("contrast-") then ["quick-log"]
          else ["growth", "quick-log", "timeline"] end))
      | select(if $mode | IN("contrast-light", "contrast-night") then ($pages | map(.page)) == ["1"] else true end)
      | select(all($groups[]; map(.page | tonumber) | sort == [range(1; length + 1)]))
      | select(if $mode == "light" or $mode == "night" then
          any($pages[]; .screen == "growth" and .page == "2") else true end)
      | map(select(.page == "practice")) as $practice
      | select(($practice | map(.screen) | sort) ==
          (if $mode == "night-ax" or ($mode | startswith("contrast-"))
           then [] else ["quick-log", "timeline"] end))
      | (. - $pages - $practice | map(select(.screen == "quick-log") | .page) | sort) as $states
      | select($states == (if $mode == "light" or $mode == "dark" or $mode == "night" then
           ["both", "both-bottom", "bottle-sheet", "idle", "nursing", "pump-after-stop", "pump-sheet", "pumping", "pumping-bottom"]
           + (if $mode == "dark" then [] else ["save-failed"] end)
          elif $mode == "ax" then ["both-bottom", "nursing"]
          elif $mode == "night-ax" then ["both-bottom", "idle-bottom"]
          else [] end))
      | map(select(.screen == "quick-log" or .page == "practice" or (.page | test("^[1-8]$"))))
      | (. + $backup + $named)[] | [.name, .file] | @tsv
    ' "$source/manifest.json")"
    copy "$source" "$pages"
  done
  if [[ "$shard" == screens ]]; then
    source="$attachments-Widget"
    if ! shots="$(jq -er '
      [.[] | select(.testIdentifier | endswith("WidgetScreenshotTests/testSyntheticWidgets()"))
       | .attachments[]
       | (.suggestedHumanReadableName | capture("^(?<name>widget-(home|face|quick-log)-(small|medium|large|lock)-(idle|running|dense|both|redacted)-(light|dark))(?:_[^/]+\\.png|\\.png)?$")) as $shot
       | $shot + {file: .exportedFileName}]
      | sort_by(.name)
      | select(map(.name) == ([
          ("home", "face") as $source | ("small", "medium", "large") as $size
          | ("idle", "running") as $state | ("light", "dark")
          | "widget-\($source)-\($size)-\($state)-\(.)"
        ] + ["widget-face-medium-dense-light", "widget-face-large-dense-dark", "widget-face-small-redacted-light"] + [
          ("idle", "running") as $state | ("light", "dark") | "widget-face-lock-\($state)-\(.)"
        ] + [
          ("small", "medium") as $size | ("idle", "running", "both") as $state
          | ("light", "dark") | "widget-quick-log-\($size)-\($state)-\(.)"
        ] | sort))
      | .[] | [.name, .file] | @tsv
    ' "$source/manifest.json")"; then
      echo "::error::Widget evidence blocked: need 12 Home Screen, 12 fixed-clock, 2 dense, 5 privacy and 12 Quick log PNGs."
      exit 1
    fi
    copy "$source" "$shots"
    echo "::notice::Device QA (Q9): check Tinted and Clear Home Screens. Simulator appearance controls cover light and dark only."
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
