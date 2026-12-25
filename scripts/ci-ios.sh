#!/usr/bin/env bash
# iOS CI shards (coordinator 2026-12-16: PR ci-ios wall time <= 30 min, full coverage; one job took 32-38 min).
#   ci-ios.sh test      units + light/AX and dark capture of $AREAS (PR); full: all light/AX, test share dark;
#                       merge group: unsigned build-for-testing only, no simulator (owner 2026-12-20)
#   ci-ios.sh screens   PR: Lock Screen face labels if $WIDGETS, light/AX and dark capture of its $AREAS share, then
#                       Home Screen widgets if $WIDGETS (dark-AX, screens share dark, Increase Contrast if no area ran);
#                       main full suite (FULL=true): faces, dark-AX, screens share dark, widgets (no contrast: owner, #79 comment
#                       7904776029)
# Owner test-time plan A (coordinator 2026-12-19): $AREAS = `all`, `none` or comma-separated areas from
# scripts/ci_paths.py; unset → all. Areas, their tests and paths: scripts/screenshot-sets/*.json.
#   ci-ios.sh extract test|screens    copy each shard's validated screenshots to $RUNNER_TEMP/quick-log-shots
#   ci-ios.sh failures test|screens   export XCTest failure attachments to $RUNNER_TEMP/ci-ios-failure
set -euo pipefail
# shellcheck source=scripts/app-group.sh
source "$(dirname "${BASH_SOURCE[0]}")/app-group.sh"

suite=QuickLogUITests/QuickLogScreenshotTests
dark_ax_test=$suite/testSyntheticQuickLogDarkAX
contrast_test=QuickLogUITests/QuickLogScreenshotTests/testSyntheticQuickLogIncreasedContrast
unit_tests=(CoreAppTests)
sets_dir="${BASH_SOURCE[0]%/*}/screenshot-sets"

# Keep build, extraction and failure artifacts on the same pass list.
plan() {
  [[ "$1" == test || "$1" == screens ]] || exit 2
  light_areas="${AREAS:-all}"
  dark_areas="$light_areas"
  widgets=false dark_ax=false contrast=false
  if [[ "$1" == screens && ( "${FULL:-}" == true || "${WIDGETS:-true}" != false ) ]]; then
    widgets=true
  fi
  if [[ "${FULL:-}" == true || ( "$widgets" == true && "$light_areas" == none ) ]]; then
    if ! dark_areas="$(python3 -I -c 'import runpy, sys
test, screens = runpy.run_path(sys.argv[1])["shares"]("all")
print(screens if sys.argv[2] == "screens" else test)' "${BASH_SOURCE[0]%/*}/ci_paths.py" "$1")"; then
      echo "::error::Cannot split dark tests from scripts/screenshot-sets."
      exit 1
    fi
    light_areas=all
    if [[ "$1" == screens ]]; then
      light_areas=none dark_ax=true
      if [[ "${FULL:-}" != true ]]; then contrast=true; fi
    fi
  fi
  bundles=()
  if [[ "$widgets" == true ]]; then bundles+=(WidgetFaces); fi
  if [[ "$1" == test || "$light_areas" != none ]]; then bundles+=(QuickLog); fi
  if [[ -d "${RUNNER_TEMP:-}/QuickLogFirst.xcresult" ]]; then bundles+=(QuickLogFirst); fi
  if [[ "$dark_ax" == true ]]; then bundles+=(QuickLogDarkAX); fi
  if [[ "$dark_areas" != none ]]; then bundles+=(QuickLogDark); fi
  if [[ "$contrast" == true ]]; then bundles+=(QuickLogContrast); fi
  if [[ "$widgets" == true ]]; then bundles+=(Widget); fi
}

# Test shard also runs unlisted UI tests in light. Skip all dark tests there, even in selected areas.
area_tests() {
  jq -sr --arg on "$1" --arg pass "$2" '
    (if $on == "all" then [.[].area] elif $on == "none" then [] else $on | split(",") end) as $areas
    | [.[] | .area as $area | .tests[]? | select(($area | IN($areas[])) and (endswith("Dark") == ($pass == "dark")))]
      as $selected
    | (if $pass == "skip" then [.[].tests[]?] - $selected else $selected end) | unique[]' "$sets_dir"/*.json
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

# Fast fail (coordinator 2026-12-19) on a pull request's first red round: stop at a test's last failed attempt, or once
# the sibling shard failed. Later rounds and main (2026-12-25): every test runs, so repair gets the full list.
xcfail="$(dirname "${BASH_SOURCE[0]}")/xcfail.py"
red=0
# xcodebuild ran to its end with failed tests (65): the next calls still run and the shard ends red. Else (a crash, or
# xcfail's own limit) stop here and say so. The EXIT trap reports the failed tests of all calls.
run_on() {
  if [[ "$FAST_FAIL" == false && "$1" == 65 ]]; then
    red=65
    return
  fi
  # With fast fail, xcfail already named its own stop (1).
  if [[ "$FAST_FAIL" == false || "$1" != 1 ]]; then
    echo "::error::A test run ended early (exit $1), so later tests did not run; this shard stopped."
  fi
  exit "$1"
}

# Coordinator 2026-12-23 (red UI rounds failed ~38 min in): UI tests this PR adds or edits ($FIRST from
# scripts/ci_paths.py, comma-separated ids) run right after the unit tests, in their own call; extract merges their
# pages into the QuickLog pass. touched_first ALL|ONLY IDS...: ALL = FIRST minus IDS; ONLY = FIRST within IDS.
touched_first() {
  local mode="$1" id other hit
  shift
  for id in ${FIRST//,/ }; do
    hit=false
    for other in "$@"; do [[ "$id" != "$other" ]] || hit=true; done
    if [[ ( "$mode" == ALL && "$hit" == false ) || ( "$mode" == ONLY && "$hit" == true ) ]]; then echo "$id"; fi
  done
}

run_first() {
  (( $# > 0 )) || return 0
  python3 -I "$xcfail" 2 xcodebuild "${build_args[@]}" "${result_args[@]}" "${@/#/-only-testing:}" \
    -resultBundlePath "$RUNNER_TEMP/QuickLogFirst.xcresult" test-without-building || run_on $?
}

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
  FAST_FAIL="${FAST_FAIL:-$(python3 -I "$xcfail" first-round || echo false)}"
  export FAST_FAIL FAILED_TESTS="$RUNNER_TEMP/failed-tests.jsonl"
  echo "Stop at the first red test: $FAST_FAIL"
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
  trap 'python3 -I "$xcfail" report || true; kill "$app_log" 2>/dev/null || true
        xcrun simctl ui "$sim_udid" appearance light' EXIT
  xcrun simctl ui "$sim_udid" appearance light
  local name tests=()
  if [[ "$shard" == test ]]; then
    # Unit tests alone first (throughput review 2026-12-21, item 3): with fast fail a red one ends the shard in minutes. Run
    # 50705471833: CoreAppTests' Swift Testing failure printed at 01:31, UI tests ran on to 02:03 (xcfail reads XCTest
    # lines only). Unit tests already ran first in the one call, so the UI tests' simulator state is unchanged.
    python3 -I "$xcfail" 2 xcodebuild "${build_args[@]}" "${result_args[@]}" "${unit_tests[@]/#/-only-testing:}" \
      -resultBundlePath "$RUNNER_TEMP/QuickLogUnit.xcresult" test-without-building || run_on $?
    local skips=("${unit_tests[@]}" "$dark_ax_test" "$contrast_test") first=()
    while IFS= read -r name; do skips+=("QuickLogUITests/$name"); done < <(area_tests "$light_areas" skip)
    while IFS= read -r name; do first+=("$name"); done < <(touched_first ALL "${skips[@]}")
    run_first ${first[@]+"${first[@]}"}
    skips+=(${first[@]+"${first[@]}"})
    python3 -I "$xcfail" 2 xcodebuild "${build_args[@]}" "${result_args[@]}" "${skips[@]/#/-skip-testing:}" \
      -skip-testing:QATour -resultBundlePath "$RUNNER_TEMP/QuickLog.xcresult" test-without-building || run_on $?
  fi
  # Lock Screen face labels first (throughput review 2026-12-21, item 1): #509's 3 red rounds reached this in-app
  # check after SpringBoard placement, 53-61 min in. Own QATour journal, no SpringBoard: later tests stay fresh.
  # Retried like the area tests: it is the fresh simulator's first launch (#214). With them, the tour's two redaction
  # steps (2026-12-25): nothing else checks what hidden widgets speak, and the tour never runs on a PR (#631). A red
  # shard uploads their screenshots.
  if [[ "$widgets" == true ]]; then
    TEST_RUNNER_WIDGET_FACES=1 TEST_RUNNER_QA_TOUR_DIR="$RUNNER_TEMP/ci-ios-failure/widget-redaction" \
      python3 -I "$xcfail" 2 xcodebuild "${build_args[@]}" "${result_args[@]}" \
      -only-testing:QuickLogUITests/WidgetScreenshotTests/testLockWidgetFaces \
      -only-testing:QATour/ShippedFlowsTests/testRedactedWidgetsHidePrivateSpeech \
      -resultBundlePath "$RUNNER_TEMP/WidgetFaces.xcresult" test-without-building || run_on $?
  fi
  if [[ "$shard" == screens && "$light_areas" != none ]]; then
    local light=() first=() rest=()
    while IFS= read -r name; do light+=("QuickLogUITests/$name"); done < <(area_tests "$light_areas" light)
    (( ${#light[@]} > 0 ))
    while IFS= read -r name; do first+=("$name"); done < <(touched_first ONLY "${light[@]}")
    while IFS= read -r name; do rest+=("$name"); done < <(FIRST="$(IFS=,; echo "${light[*]}")" touched_first ALL ${first[@]+"${first[@]}"})
    # All touched: one QuickLog call, as before.
    if (( ${#rest[@]} == 0 )); then rest=("${light[@]}") first=(); fi
    run_first ${first[@]+"${first[@]}"}
    python3 -I "$xcfail" 2 xcodebuild "${build_args[@]}" "${result_args[@]}" "${rest[@]/#/-only-testing:}" \
      -resultBundlePath "$RUNNER_TEMP/QuickLog.xcresult" test-without-building || run_on $?
  fi
  # Widgets need a warm simulator: first on a fresh one went red 3/3 (#491 runs 50612820157, 50615347890 x2: stale
  # medium timeline, missed banner); after ~30 min of other UI tests ~1/96. Dark-AX first on widget-only rounds.
  [[ "$dark_areas" != none ]] || return "$red"
  xcrun simctl ui "$sim_udid" appearance dark
  if [[ "$dark_ax" == true ]]; then
    python3 -I "$xcfail" 2 xcodebuild "${build_args[@]}" "${result_args[@]}" "-only-testing:$dark_ax_test" \
      -resultBundlePath "$RUNNER_TEMP/QuickLogDarkAX.xcresult" test-without-building || run_on $?
  fi
  tests=()
  while IFS= read -r name; do tests+=("-only-testing:QuickLogUITests/$name"); done < <(area_tests "$dark_areas" dark)
  (( ${#tests[@]} > 0 ))
  python3 -I "$xcfail" 2 xcodebuild "${build_args[@]}" "${result_args[@]}" "${tests[@]}" \
      -resultBundlePath "$RUNNER_TEMP/QuickLogDark.xcresult" test-without-building || run_on $?
  [[ "$widgets" == true ]] || return "$red"
  # Owner, #79 comment 7904776029: only widget-only PR rounds need the extra warm-up.
  if [[ "$contrast" == true ]]; then
    xcrun simctl ui "$sim_udid" increase_contrast enabled
    TEST_RUNNER_QUICK_LOG_INCREASED_CONTRAST=1 \
      python3 -I "$xcfail" 2 xcodebuild "${build_args[@]}" "${result_args[@]}" "-only-testing:$contrast_test" \
        -resultBundlePath "$RUNNER_TEMP/QuickLogContrast.xcresult" test-without-building || run_on $?
    xcrun simctl ui "$sim_udid" increase_contrast disabled
  fi
  # Widgets last: after the widget test switched appearance on SpringBoard, every later app launch stayed light
  # (dark background red 241-243; runs 49981680020, 49992068582). Once: each extra fresh simulator costs a
  # 7-11 min migration. No retry: a second attempt finds them placed.
  xcrun simctl ui "$sim_udid" appearance light
  TEST_RUNNER_FRESH_WIDGET_SIMULATOR=1 python3 -I "$xcfail" 1 xcodebuild "${build_args[@]}" -parallel-testing-enabled NO \
    -only-testing:QuickLogUITests/WidgetScreenshotTests/testSyntheticWidgets \
    -resultBundlePath "$RUNNER_TEMP/Widget.xcresult" test-without-building || run_on $?
  return "$red"
}

extract() {
  local modes attachments="$RUNNER_TEMP/quick-log-attachments" screenshots="$RUNNER_TEMP/quick-log-shots"
  mkdir -p "$screenshots"
  for bundle in "${bundles[@]}"; do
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
  if [[ -d "$attachments-QuickLogFirst" ]]; then
    mkdir -p "$attachments-QuickLog"
    [[ -f "$attachments-QuickLog/manifest.json" ]] || echo '[]' > "$attachments-QuickLog/manifest.json"
    find "$attachments-QuickLogFirst" -type f ! -name manifest.json -exec cp {} "$attachments-QuickLog/" \;
    jq -s 'add' "$attachments-QuickLog/manifest.json" "$attachments-QuickLogFirst/manifest.json" \
      > "$attachments-QuickLog/manifest.merged"
    mv "$attachments-QuickLog/manifest.merged" "$attachments-QuickLog/manifest.json"
  fi
  # Named sets, one file each in scripts/screenshot-sets/ (its area, mode → exact PNG names from that mode's test). Owner
  # 2026-12-18: merge-main conflicts hit this file and tests/test_ci_ios.py; a PR adding a set adds one file only.
  local registry
  if ! registry="$(jq -es '
      def modes: ["light", "dark", "ax", "dark-ax", "contrast-light", "contrast-dark"];
      def sets: to_entries | map(select(.key | IN(modes[])));
      def strings: type == "array" and all(.[]; type == "string");
      def ok: type == "object" and (.area | type == "string" and test("^[A-Z][A-Za-z]+$"))
        and (keys - modes - ["area", "paths", "tests"] | length == 0) and (.paths // [] | strings)
        and (.tests // [] | strings) and all(sets[].value; strings and all(.[]; test("^[a-z0-9]+(-[a-z0-9]+)*$")));
      # Built-in areas have page and state rules below; any other area must name its light and dark captures.
      def named($area; $mode): any(.[] | select(.area == $area) | .[$mode] // [] | length > 0; .);
      select(all(.[]; ok) and ([.[] | sets[].value[]] | length) == ([.[] | sets[].value[]] | unique | length))
      | select(. as $all | all([.[].area] | unique[] | select(IN("Today", "Timeline", "Timers", "Practice", "FailedSave",
          "Backup") | not); . as $area | $all | named($area; "light") and named($area; "dark")))
      | {areas: ([.[].area] | unique), tests: [.[] | .area as $area | .tests // [] | .[] | {$area, test: .}],
         sets: (reduce .[] as $set ({}; reduce ($set | sets[]) as $e (.; .[$e.key] += [$e.value[] | {area: $set.area, name: .}])))}
    ' "$sets_dir"/*.json)"; then
    echo "::error::scripts/screenshot-sets: no area, unknown mode or key, bad name, a name in two sets, or a new area without light and dark names."
    exit 1
  fi
  local ran=" ${bundles[*]} " on
  modes=""
  [[ "$ran" != *" QuickLog "* ]] || modes="light ax"
  [[ "$ran" != *" QuickLogDark "* ]] || modes="$modes dark"
  [[ "$ran" != *" QuickLogDarkAX "* ]] || modes="$modes dark-ax"
  [[ "$ran" != *" QuickLogContrast "* ]] || modes="$modes contrast-light contrast-dark"
  for mode in $modes; do
    on="$light_areas"
    source="$attachments-QuickLog"
    test_id=""
    if [[ "$mode" == dark ]]; then
      source="$attachments-QuickLogDark"
      on="$dark_areas"
    elif [[ "$mode" == dark-ax ]]; then
      source="$attachments-QuickLogDarkAX"
      test_id="QuickLogScreenshotTests/testSyntheticQuickLogDarkAX\\(\\)$"
    elif [[ "$mode" == contrast-* ]]; then
      source="$attachments-QuickLogContrast"
      test_id="QuickLogScreenshotTests/testSyntheticQuickLogIncreasedContrast\\(\\)$"
    fi
    pages="$(jq -er --arg mode "$mode" --arg test_id "$test_id" --arg on "$on" --argjson registry "$registry" '
      (if $on == "all" or $on == "" then $registry.areas elif $on == "none" then [] else $on | split(",") end) as $areas
      | def want($area): $test_id != "" or ($area | IN($areas[]));
      def named($mode): [$registry.sets[$mode] // [] | .[] | select(want(.area)) | .name];
      ($mode | if . == "dark" then "Dark" else "Light" end) as $suffix
      | [$registry.tests[] | select(want(.area) and (.test | endswith($suffix))) | .test] as $tests
      | def mine: if $test_id == "" then (.testIdentifier | rtrimstr("()") | split("/") | .[-2:] | join("/") | IN($tests[]))
          else .testIdentifier | test($test_id) end;
      [.[] | select(want("Backup"))
       | (.testIdentifier | capture("QuickLogScreenshotTests/testBackup(?<screen>Export|Restore|Huckleberry)(?<mode>Light|Dark)\\(\\)$")) as $test
       | select(($test.mode | ascii_downcase) == $mode)
       | ("backup-" + $mode + "-" + ($test.screen | ascii_downcase)) as $name
       | .attachments[] | select(.suggestedHumanReadableName | test("^" + $name + "(?:_[^/]+\\.png|\\.png)?$"))
       | {name: $name, file: .exportedFileName}] as $backup
      | select(($backup | map(.name) | sort) == (if ($mode | IN("light", "dark")) and want("Backup") then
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
      | select(($groups | map(.[0].screen)) == (if $mode | startswith("contrast-") then ["quick-log"]
          else ["growth", "quick-log", "timeline"] | map(select(want(if . == "quick-log" then "Today" else "Timeline" end)))
          end))
      | select(if $mode | startswith("contrast-") then ($pages | map(.page)) == ["1"] else true end)
      | select(all($groups[]; map(.page | tonumber) | sort == [range(1; length + 1)]))
      | select(if ($mode | IN("light", "dark")) and want("Timeline") then
          any($pages[]; .screen == "growth" and .page == "2") else true end)
      | map(select(.page == "practice")) as $practice
      | select(($practice | map(.screen) | sort) ==
          (if $mode == "dark-ax" or ($mode | startswith("contrast-")) or (want("Practice") | not)
           then [] else ["quick-log", "timeline"] end))
      | (. - $pages - $practice | map(select(.screen == "quick-log") | .page) | sort) as $states
      | select($states == (if $mode | IN("light", "dark") then
           (if want("Timers") then ["both", "both-bottom", "bottle-sheet", "idle", "nursing", "pump-after-stop",
             "pump-sheet", "pumping", "pumping-bottom"] else [] end)
           + (if want("FailedSave") then ["save-failed"] else [] end) | sort
          elif $mode == "ax" then if want("Today") then ["both-bottom", "nursing"] else [] end
          elif $mode == "dark-ax" then ["both-bottom", "idle-bottom"]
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
       | (.suggestedHumanReadableName | capture("^(?<name>widget-((home|face|quick-log)-(small|medium|large|lock)-(idle|running|dense|both|redacted|practice|volume|two|four)|quick-log-(edit|board|medium-both-xxl-bold))-(light|dark))(?:_[^/]+\\.png|\\.png)?$")) as $shot
       | $shot + {file: .exportedFileName}]
      | sort_by(.name)
      | select(map(.name) == ([
          ("home", "face") as $source | ("small", "medium", "large") as $size
          | ("idle", "running") as $state | ("light", "dark")
          | "widget-\($source)-\($size)-\($state)-\(.)"
        ] + [
          ("light", "dark") | "widget-home-small-volume-\(.)"
        ] + ["widget-face-medium-dense-light", "widget-face-large-dense-dark", "widget-face-small-redacted-light"] + [
          ("light", "dark") as $mode
          | ("face-large", "quick-log-small", "quick-log-medium") | "widget-\(.)-redacted-\($mode)"
        ] + [
          ("idle", "running", "practice") as $state | ("light", "dark") | "widget-face-lock-\($state)-\(.)"
        ] + [
          ("small", "medium") as $size | ("idle", "running", "both", "two", "four") as $state
          | ("light", "dark") | "widget-quick-log-\($size)-\($state)-\(.)"
        ] + [
          ("edit", "board", "medium-both-xxl-bold") as $kind | ("light", "dark") | "widget-quick-log-\($kind)-\(.)"
        ] | sort))
      | .[] | [.name, .file] | @tsv
    ' "$source/manifest.json")"; then
      echo "::error::Widget evidence blocked: need 14 Home Screen, 12 fixed-clock, 2 dense, 13 privacy, 22 Quick log faces and 4 Quick log boards."
      exit 1
    fi
    copy "$source" "$shots"
    source="$attachments-WidgetFaces"
    if ! shots="$(jq -er '
      [.[] | select(.testIdentifier | endswith("WidgetScreenshotTests/testLockWidgetFaces()"))
       | .attachments[]
       | (.suggestedHumanReadableName | capture("^(?<name>widget-face-lock-(gallery|placed|rows)-(light|dark|ax5)|widget-(face-small-xxl|care-times)-(short|long)-(light|dark))(?:_[^/]+\\.png|\\.png)?$")) as $shot
       | $shot + {file: .exportedFileName}]
      | sort_by(.name)
      | select(map(.name) == ([
          "widget-face-lock-gallery-light", "widget-face-lock-gallery-dark",
          "widget-face-lock-rows-light", "widget-face-lock-rows-dark",
          "widget-face-lock-placed-light", "widget-face-lock-placed-dark", "widget-face-lock-placed-ax5"
        ] + [
          ("short", "long") as $length | ("light", "dark") | "widget-face-small-xxl-\($length)-\(.)"
        ]
          + [("short", "long") as $state | ("light", "dark") | "widget-care-times-\($state)-\(.)"]
          | sort))
      | .[] | [.name, .file] | @tsv
    ' "$source/manifest.json")"; then
      echo "::error::Widget evidence blocked: need 7 Lock Screen composition PNGs, 4 Care times boards and 4 Small xxLarge PNGs."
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
  for bundle in $unit "${bundles[@]}"; do
    if [[ -d "$RUNNER_TEMP/$bundle.xcresult" ]]; then
      xcrun xcresulttool export attachments --path "$RUNNER_TEMP/$bundle.xcresult" \
        --output-path "$RUNNER_TEMP/ci-ios-failure/$bundle" --only-failures
    fi
  done
}

case "${1:-}" in
  test|screens) plan "$1"; run_shard "$1" ;;
  extract) plan "${2:-}"; extract ;;
  failures) plan "${2:-}"; failures "$2" ;;
  *) echo "Usage: ci-ios.sh test|screens|extract SHARD|failures SHARD" >&2; exit 2 ;;
esac
