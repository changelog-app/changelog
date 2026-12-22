#!/usr/bin/env bash
# iOS CI shards (coordinator 2026-12-16: PR ci-ios wall time <= 30 min, full coverage; one job took 32-38 min).
#   ci-ios.sh test      unit tests + light/AX/night capture of $AREAS (PR) or every area (main full suite, FULL=true);
#                       merge group: unsigned build-for-testing only, no simulator (owner 2026-12-20)
#   ci-ios.sh screens   PR: Lock Screen face labels if $WIDGETS, light/AX/night capture of its $AREAS share, then
#                       Home Screen widgets if $WIDGETS (night-AX, dark, Increase Contrast first when no area ran);
#                       main full suite (FULL=true): faces, night-AX, dark, widgets (no contrast: owner, #79 comment
#                       7904776029)
# Owner test-time plan A (coordinator 2026-12-19): $AREAS = `all`, `none` or comma-separated areas from
# scripts/ci_paths.py; unset → all. Areas, their tests and paths: scripts/screenshot-sets/*.json.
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
unit_tests=(CoreAppTests ControlIntentTests ControlIntentAppTests)
sets_dir="${BASH_SOURCE[0]%/*}/screenshot-sets"

bundles() {
  case "$1" in
    test) echo QuickLog ;;
    screens)
      if [[ "${FULL:-}" == true ]]; then echo WidgetFaces QuickLogNightAX QuickLogDark Widget; return; fi
      if [[ "${WIDGETS:-true}" != false ]]; then echo WidgetFaces; fi
      if [[ -n "$(selected_tests)" ]]; then echo QuickLog
      elif [[ "${WIDGETS:-true}" != false ]]; then echo QuickLogNightAX QuickLogDark QuickLogContrast; fi
      if [[ "${WIDGETS:-true}" != false ]]; then echo Widget; fi ;;
    *) exit 2 ;;
  esac
}

# Tests of this shard's $AREAS share (scripts/ci_paths.py `shares`); unset → every area.
selected_tests() {
  jq -sr --arg on "${AREAS:-all}" '
    (if $on == "all" or $on == "" then [.[].area] elif $on == "none" then [] else $on | split(",") end) as $areas
    | [.[] | select(.area | IN($areas[])) | .tests // [] | .[]] | unique[]' "$sets_dir"/*.json
}

# Tests of the areas this PR round leaves out (none on main or without $AREAS).
unselected_tests() {
  [[ "${FULL:-}" != true ]] || return 0
  jq -sr --arg on "${AREAS:-all}" '
    (if $on == "all" or $on == "" then [.[].area] elif $on == "none" then [] else $on | split(",") end) as $areas
    | [.[] | select(.area | IN($areas[]) | not) | .tests // [] | .[]] | unique[]' "$sets_dir"/*.json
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
  if [[ "${CAPTURE_QUICK_LOG:-}" != true ]]; then
    [[ "$shard" == test ]] || { echo "::error::ci-ios-screens captures on pull requests and main only." >&2; exit 1; }
    # Merge group (owner 2026-12-20): compile app, widgets and every test target, unsigned; tests ran on the PR round
    # and run again in the main full suite. 100 groups since 12-16: 2 real ci-ios-test failures, 0 in 48 h.
    xcodebuild -project Changelog.xcodeproj -scheme Changelog -onlyUsePackageVersionsFromResolvedFile \
      -destination "generic/platform=iOS Simulator" CODE_SIGNING_ALLOWED=NO build-for-testing
    return
  fi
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
  # The image's phone has never run this app on an ephemeral runner: fresh for the journal.
  export TEST_RUNNER_FRESH_QUICK_LOG_SIMULATOR=1
  # Fresh-simulator UI launch can time out on busy runners (#214): retry a failed test once.
  # PR runs only; merge group and main push stay single-shot.
  result_args=(-parallel-testing-enabled NO -retry-tests-on-failure -test-iterations 2)
  # Build first, then boot; tests start while data migration finishes. Booting during the build (step 2) slowed it
  # 2.6 → 11.6 min and the first test 9.3 → 16.7 min (runs 50553359416, 50590962621): reverted.
  xcodebuild "${build_args[@]}" build-for-testing
  if [[ "$shard" == screens ]]; then
    check_app_group "$RUNNER_TEMP/derived/Build/Products/Debug-iphonesimulator/Changelog.app"
  fi
  xcrun simctl boot "$sim_udid"
  # Snapshot stalls: the app's accessibility server went silent ~2 min right after the restore and Huckleberry
  # previews and a failed save (#502 run 50679164223, #491 run 50627281217); its log rides the failure artifact.
  mkdir -p "$RUNNER_TEMP/ci-ios-failure/app-log"
  xcrun simctl spawn "$sim_udid" log stream --style compact --predicate 'process == "Changelog"' \
    > "$RUNNER_TEMP/ci-ios-failure/app-log/$shard.txt" 2>&1 &
  app_log=$!
  trap 'kill "$app_log" 2>/dev/null || true' EXIT
  xcrun simctl ui "$sim_udid" appearance light
  # Night runs here: with both night tests in screens, #333 run 49835436960 took test 15.5 min, screens 27.9;
  # widgets add ~1.5 min (#313 run 49762571216).
  if [[ "$shard" == test ]]; then
    # Unit tests alone first (throughput review 2026-12-21, item 3): a failure ends the shard in minutes. Run
    # 50705471833: CoreAppTests' Swift Testing failure printed at 01:31, UI tests ran on to 02:03 (xcfail reads XCTest
    # lines only). Unit tests already ran first in the one call, so the UI tests' simulator state is unchanged.
    python3 -I "$xcfail" 2 xcodebuild "${build_args[@]}" "${result_args[@]}" "${unit_tests[@]/#/-only-testing:}" \
      -resultBundlePath "$RUNNER_TEMP/QuickLogUnit.xcresult" test-without-building
    local skips=("${unit_tests[@]}" "$night_ax_test" "${dark_tests[@]}" "$contrast_test") name
    while IFS= read -r name; do skips+=("QuickLogUITests/$name"); done < <(unselected_tests)
    python3 -I "$xcfail" 2 xcodebuild "${build_args[@]}" "${result_args[@]}" "${skips[@]/#/-skip-testing:}" \
      -skip-testing:QATour -resultBundlePath "$RUNNER_TEMP/QuickLog.xcresult" test-without-building
    return
  fi
  # Lock Screen face labels first (throughput review 2026-12-21, item 1): #509's 3 red rounds reached this in-app
  # check after SpringBoard placement, 53-61 min in. Own QATour journal, no SpringBoard: later tests stay fresh.
  # Retried like the area tests: it is the fresh simulator's first launch (#214).
  if [[ "${FULL:-}" == true || "${WIDGETS:-true}" != false ]]; then
    TEST_RUNNER_WIDGET_FACES=1 python3 -I "$xcfail" 2 xcodebuild "${build_args[@]}" "${result_args[@]}" \
      -only-testing:QuickLogUITests/WidgetScreenshotTests/testLockWidgetFaces \
      -resultBundlePath "$RUNNER_TEMP/WidgetFaces.xcresult" test-without-building
  fi
  # PR: this shard's area share (balance; ci_paths.SCREENS_AREAS), then widgets if WIDGETS paths changed.
  local name tests=()
  if [[ "${FULL:-}" != true ]]; then
    while IFS= read -r name; do tests+=("-only-testing:QuickLogUITests/$name"); done < <(selected_tests)
    if (( ${#tests[@]} )); then
      python3 -I "$xcfail" 2 xcodebuild "${build_args[@]}" "${result_args[@]}" "${tests[@]}" \
        -resultBundlePath "$RUNNER_TEMP/QuickLog.xcresult" test-without-building
    fi
    [[ "${WIDGETS:-true}" != false ]] || return 0
  fi
  # Widgets need a warm simulator: first on a fresh one went red 3/3 (#491 runs 50612820157, 50615347890 x2: stale
  # medium timeline, missed banner); after ~30 min of other UI tests ~1/96. No area ran → night-AX, dark, contrast.
  # Night-AX first: its retry absorbs the fresh-simulator launch timeout (#214; #333 run 49835436960 failed the
  # first launch at 74 s), which the unretried widget pass cannot.
  if (( ! ${#tests[@]} )); then
    python3 -I "$xcfail" 2 xcodebuild "${build_args[@]}" "${result_args[@]}" "-only-testing:$night_ax_test" \
      -resultBundlePath "$RUNNER_TEMP/QuickLogNightAX.xcresult" test-without-building
    xcrun simctl ui "$sim_udid" appearance dark
    python3 -I "$xcfail" 2 xcodebuild "${build_args[@]}" "${result_args[@]}" "${dark_tests[@]/#/-only-testing:}" \
      -resultBundlePath "$RUNNER_TEMP/QuickLogDark.xcresult" test-without-building
    # Owner, #79 comment 7904776029: the full suite drops contrast (~7 Mac-min a run, no catch in 3 runs). PR
    # widget rounds keep it to warm the simulator.
    if [[ "${FULL:-}" != true ]]; then
      xcrun simctl ui "$sim_udid" increase_contrast enabled
      TEST_RUNNER_QUICK_LOG_INCREASED_CONTRAST=1 \
        python3 -I "$xcfail" 2 xcodebuild "${build_args[@]}" "${result_args[@]}" "-only-testing:$contrast_test" \
          -resultBundlePath "$RUNNER_TEMP/QuickLogContrast.xcresult" test-without-building
      xcrun simctl ui "$sim_udid" increase_contrast disabled
    fi
  fi
  # Widgets last: after the widget test switched appearance on SpringBoard, every later app launch stayed light
  # (dark background red 241-243; runs 49981680020, 49992068582). Once: each extra fresh simulator costs a
  # 7-11 min migration. No retry: a second attempt finds them placed.
  xcrun simctl ui "$sim_udid" appearance light
  TEST_RUNNER_FRESH_WIDGET_SIMULATOR=1 python3 -I "$xcfail" 1 xcodebuild "${build_args[@]}" -parallel-testing-enabled NO \
    -only-testing:QuickLogUITests/WidgetScreenshotTests/testSyntheticWidgets \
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
  # Named sets, one file each in scripts/screenshot-sets/ (its area, mode → exact PNG names from that mode's test). Owner
  # 2026-12-18: merge-main conflicts hit this file and tests/test_ci_ios.py; a PR adding a set adds one file only.
  local registry
  if ! registry="$(jq -es '
      def modes: ["light", "dark", "night", "ax", "night-ax", "contrast-light", "contrast-dark", "contrast-night"];
      def sets: to_entries | map(select(.key | IN(modes[])));
      def strings: type == "array" and all(.[]; type == "string");
      def ok: type == "object" and (.area | type == "string" and test("^[A-Z][A-Za-z]+$"))
        and (keys - modes - ["area", "paths", "tests"] | length == 0) and (.paths // [] | strings)
        and (.tests // [] | strings) and all(sets[].value; strings and all(.[]; test("^[a-z0-9]+(-[a-z0-9]+)*$")));
      # Built-in areas have page and state rules below; any other area must name its light and night captures.
      def named($area; $mode): any(.[] | select(.area == $area) | .[$mode] // [] | length > 0; .);
      select(all(.[]; ok) and ([.[] | sets[].value[]] | length) == ([.[] | sets[].value[]] | unique | length))
      | select(. as $all | all([.[].area] | unique[] | select(IN("Today", "Timeline", "Timers", "Practice", "FailedSave",
          "Backup") | not); . as $area | $all | named($area; "light") and named($area; "night")))
      | {areas: ([.[].area] | unique), tests: [.[] | .area as $area | .tests // [] | .[] | {$area, test: .}],
         sets: (reduce .[] as $set ({}; reduce ($set | sets[]) as $e (.; .[$e.key] += [$e.value[] | {area: $set.area, name: .}])))}
    ' "$sets_dir"/*.json)"; then
    echo "::error::scripts/screenshot-sets: no area, unknown mode or key, bad name, a name in two sets, or a new area without light and night names."
    exit 1
  fi
  local ran
  ran=" $(bundles "$shard" | tr '\n' ' ') "
  modes=""
  [[ "$ran" != *" QuickLog "* ]] || modes="light ax night"
  [[ "$ran" != *" QuickLogDark "* ]] || modes="$modes night-ax dark"
  [[ "$ran" != *" QuickLogContrast "* ]] || modes="$modes contrast-light contrast-dark contrast-night"
  # Light (with its AX5 passes) and night come from one test per area (coordinator 2026-12-19, step 3); a PR round
  # expects only its shard's share of its areas (step 4). Dark and night-AX run every area: main, and the widget
  # warm-up; contrast the warm-up only.
  local on="${AREAS:-all}"
  [[ "${FULL:-}" != true ]] || on=all
  for mode in $modes; do
    source="$attachments-QuickLog"
    test_id=""
    if [[ "$mode" == dark ]]; then
      source="$attachments-QuickLogDark"
      test_id="QuickLogScreenshotTests/testSyntheticQuickLogDark\\(\\)$"
    elif [[ "$mode" == night-ax ]]; then
      source="$attachments-QuickLogNightAX"
      test_id="QuickLogScreenshotTests/testSyntheticQuickLogNightAX\\(\\)$"
    elif [[ "$mode" == contrast-* ]]; then
      source="$attachments-QuickLogContrast"
      test_id="QuickLogScreenshotTests/testSyntheticQuickLogIncreasedContrast\\(\\)$"
    fi
    pages="$(jq -er --arg mode "$mode" --arg test_id "$test_id" --arg on "$on" --argjson registry "$registry" '
      (if $on == "all" or $on == "" then $registry.areas elif $on == "none" then [] else $on | split(",") end) as $areas
      | def want($area): ($mode | IN("light", "ax", "night") | not) or ($area | IN($areas[]));
      def named($mode): [$registry.sets[$mode] // [] | .[] | select(want(.area)) | .name];
      ($mode | if . == "night" then "Night" else "Light" end) as $suffix
      | [$registry.tests[] | select(want(.area) and (.test | endswith($suffix))) | .test] as $tests
      | def mine: if $test_id == "" then (.testIdentifier | rtrimstr("()") | split("/") | .[-2:] | join("/") | IN($tests[]))
          else .testIdentifier | test($test_id) end;
      [.[] | select(want("Backup"))
       | (.testIdentifier | capture("QuickLogScreenshotTests/testBackup(?<screen>Export|Restore|Huckleberry)(?<mode>Light|Dark|Night)\\(\\)$")) as $test
       | select(($test.mode | ascii_downcase) == $mode)
       | ("backup-" + $mode + "-" + ($test.screen | ascii_downcase)) as $name
       | .attachments[] | select(.suggestedHumanReadableName | test("^" + $name + "(?:_[^/]+\\.png|\\.png)?$"))
       | {name: $name, file: .exportedFileName}] as $backup
      | select(($backup | map(.name) | sort) == (if ($mode | IN("light", "dark", "night")) and want("Backup") then
            ["backup-\($mode)-export", "backup-\($mode)-huckleberry", "backup-\($mode)-restore"] else [] end))
      | [.[] | select(mine) | .attachments[]
       | (.suggestedHumanReadableName | capture("^(?<name>[a-z0-9-]+)(?:_[^/]+\\.png|\\.png)?$")) as $shot
       | select($shot.name | IN(named($mode)[])) | $shot + {file: .exportedFileName}] as $named
      | select(($named | map(.name) | sort) == (named($mode) | sort))
      | [.[] | select(mine)
       | .attachments[]
       | (.suggestedHumanReadableName | capture("^(?<name>(?<screen>quick-log|timeline|growth)-" + $mode + "-(?<page>[1-8]|idle(?:-bottom)?|nursing|pumping(?:-bottom)?|both(?:-bottom)?|bottle-sheet|pump-sheet|pump-after-stop|save-failed|practice))(?:_[^/]+\\.png|\\.png)?$")) as $shot
       | $shot + {file: .exportedFileName}]
      | map(select(.page | test("^[1-8]$"))) as $pages
      | ($pages | group_by(.screen)) as $groups
      | select(($groups | map(.[0].screen)) == (if $mode == "contrast-dark" then []
          elif $mode | startswith("contrast-") then ["quick-log"]
          else ["growth", "quick-log", "timeline"] | map(select(want(if . == "quick-log" then "Today" else "Timeline" end)))
          end))
      | select(if $mode | IN("contrast-light", "contrast-night") then ($pages | map(.page)) == ["1"] else true end)
      | select(all($groups[]; map(.page | tonumber) | sort == [range(1; length + 1)]))
      | select(if ($mode | IN("light", "night")) and want("Timeline") then
          any($pages[]; .screen == "growth" and .page == "2") else true end)
      | map(select(.page == "practice")) as $practice
      | select(($practice | map(.screen) | sort) ==
          (if $mode == "night-ax" or ($mode | startswith("contrast-")) or (want("Practice") | not)
           then [] else ["quick-log", "timeline"] end))
      | (. - $pages - $practice | map(select(.screen == "quick-log") | .page) | sort) as $states
      | select($states == (if $mode | IN("light", "dark", "night") then
           (if want("Timers") then ["both", "both-bottom", "bottle-sheet", "idle", "nursing", "pump-after-stop",
             "pump-sheet", "pumping", "pumping-bottom"] else [] end)
           + (if $mode == "dark" or (want("FailedSave") | not) then [] else ["save-failed"] end) | sort
          elif $mode == "ax" then if want("Today") then ["both-bottom", "nursing"] else [] end
          elif $mode == "night-ax" then ["both-bottom", "idle-bottom"]
          else [] end))
      | map(select(.screen == "quick-log" or .page == "practice" or (.page | test("^[1-8]$"))))
      | [(. + $backup + $named)[] | [.name, .file] | @tsv] | join("\n")
    ' "$source/manifest.json")"
    copy "$source" "$pages"
  done
  if [[ "$ran" == *" Widget "* ]]; then
    source="$attachments-Widget"
    if ! shots="$(jq -er '
      [.[] | select(.testIdentifier | endswith("WidgetScreenshotTests/testSyntheticWidgets()"))
       | .attachments[]
       | (.suggestedHumanReadableName | capture("^(?<name>widget-(home|face|quick-log)-(small|medium|large|lock)-(idle|running|dense|both|redacted|practice)-(light|dark))(?:_[^/]+\\.png|\\.png)?$")) as $shot
       | $shot + {file: .exportedFileName}]
      | sort_by(.name)
      | select(map(.name) == ([
          ("home", "face") as $source | ("small", "medium", "large") as $size
          | ("idle", "running") as $state | ("light", "dark")
          | "widget-\($source)-\($size)-\($state)-\(.)"
        ] + ["widget-face-medium-dense-light", "widget-face-large-dense-dark", "widget-face-small-redacted-light"] + [
          ("idle", "running", "practice") as $state | ("light", "dark") | "widget-face-lock-\($state)-\(.)"
        ] + [
          ("small", "medium") as $size | ("idle", "running", "both") as $state
          | ("light", "dark") | "widget-quick-log-\($size)-\($state)-\(.)"
        ] | sort))
      | .[] | [.name, .file] | @tsv
    ' "$source/manifest.json")"; then
      echo "::error::Widget evidence blocked: need 12 Home Screen, 12 fixed-clock, 2 dense, 7 privacy and 12 Quick log PNGs."
      exit 1
    fi
    copy "$source" "$shots"
    source="$attachments-WidgetFaces"
    if ! shots="$(jq -er '
      [.[] | select(.testIdentifier | endswith("WidgetScreenshotTests/testLockWidgetFaces()"))
       | .attachments[]
       | (.suggestedHumanReadableName | capture("^(?<name>widget-face-lock-(feed|diaper|estimate)-(circular|inline)-(idle|running|around|no-estimate)-(light|dark|night|ax5)|widget-care-times-(small|medium|large|rectangular)-(careShort|careLong)-(light|dark))(?:_[^/]+\\.png|\\.png)?$")) as $shot
       | $shot + {file: .exportedFileName}]
      | sort_by(.name)
      | select(map(.name) == ([("feed", "diaper", "estimate") as $kind | ("circular", "inline") as $family
          | (if $kind == "estimate" then "around", "no-estimate" else "idle", "running" end) as $state
          | ("light", "dark") | "widget-face-lock-\($kind)-\($family)-\($state)-\(.)"]
          + ["widget-face-lock-feed-inline-idle-night", "widget-face-lock-feed-inline-idle-ax5"]
          + [("small", "medium", "large", "rectangular") as $size
             | ("careShort", "careLong") as $state
             | ("light", "dark") | "widget-care-times-\($size)-\($state)-\(.)"]
          | sort))
      | .[] | [.name, .file] | @tsv
    ' "$source/manifest.json")"; then
      echo "::error::Widget evidence blocked: need 26 Lock Screen and 16 Care times face PNGs."
      exit 1
    fi
    copy "$source" "$shots"
    echo "::notice::Device QA (Q9): check Tinted and Clear Home Screens. Simulator appearance controls cover light and dark only."
  fi
}

copy() {
  while IFS=$'\t' read -r name filename; do
    [[ -n "$name" ]] || continue
    [[ "$filename" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]
    [[ "$(file -b --mime-type "$1/$filename")" == image/png ]]
    cp "$1/$filename" "$RUNNER_TEMP/quick-log-shots/$name.png"
  done <<< "$2"
}

failures() {
  local unit=""
  [[ "$1" != test ]] || unit=QuickLogUnit
  for bundle in $unit $(bundles "$1"); do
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
