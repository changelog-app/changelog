#!/usr/bin/env bash
# iOS CI jobs. Which UI tests run where: scripts/ci_paths.py from scripts/screenshot-sets/*.json (owner 2026-12-25).
#   ci-ios.sh test      units, EveryRound and $AREAS (empty, as on main: this job's half of every area)
#                       merge group: unsigned build-for-testing only, no simulator (owner 2026-12-20)
#   ci-ios.sh screens   $AREAS, the second job of a round too long for one Mac
#   ci-ios.sh extract test|screens    copy the screenshots $AREAS names to $RUNNER_TEMP/quick-log-shots
#   ci-ios.sh failures test|screens   export XCTest failure attachments to $RUNNER_TEMP/ci-ios-failure
set -euo pipefail
# shellcheck source=scripts/app-group.sh
source "$(dirname "${BASH_SOURCE[0]}")/app-group.sh"

sets_dir="${BASH_SOURCE[0]%/*}/screenshot-sets"

# The same passes for build, extraction and failure artifacts: one result bundle each, in this order.
plan() {
  [[ "$1" == test || "$1" == screens ]] || exit 2
  areas="${AREAS:-}"
  if [[ -z "$areas" ]]; then
    areas="$(python3 -I -c 'import runpy, sys
paths = runpy.run_path(sys.argv[1])
print(paths["shares"](paths["areas"](None))[sys.argv[2] == "screens"])' "${BASH_SOURCE[0]%/*}/ci_paths.py" "$1")"
  fi
  if [[ "$1" == test ]]; then areas="EveryRound,$areas"; fi
  bundles=()
  local pass
  for pass in QuickLog QuickLogDark WidgetEditor; do
    if [[ -n "$(area_tests "$pass")" ]]; then bundles+=("$pass"); fi
  done
}

# The widget editor is last: after it switched appearance on SpringBoard every later launch stayed light (runs
# 49981680020, 49992068582). Its test runs once: a second attempt finds the widget placed.
area_tests() {
  jq -sr --arg on "$areas" --arg pass "$1" '
    ($on | split(",")) as $on
    | [.[] | select(.area | IN($on[])) | .tests[]
       | select((if endswith("Dark") then "QuickLogDark" elif endswith("/testQuickLogEditor") then "WidgetEditor"
                 else "QuickLog" end) == $pass)
       | if startswith("QATour/") then . else "QuickLogUITests/\(.)" end]
    | unique[]' "$sets_dir"/*.json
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

run_tests() {
  local attempts="$1" bundle="$2" retry=()
  shift 2
  # A UI launch on the fresh simulator can time out on a busy runner (#214): retry a failed test once.
  if (( attempts > 1 )); then retry=(-retry-tests-on-failure -test-iterations "$attempts"); fi
  python3 -I "$xcfail" "$attempts" xcodebuild "${build_args[@]}" -parallel-testing-enabled NO ${retry[@]+"${retry[@]}"} \
    "${@/#/-only-testing:}" -resultBundlePath "$RUNNER_TEMP/$bundle.xcresult" test-without-building || run_on $?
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
              -destination "platform=iOS Simulator,id=$sim_udid"
              -derivedDataPath "$RUNNER_TEMP/derived" "${simulator_signing_args[@]}")
  # The image's phone has never run this app on an ephemeral runner: fresh for the journal.
  export TEST_RUNNER_FRESH_QUICK_LOG_SIMULATOR=1
  # The tour's two redaction steps run with the widget boards: nothing else checks what hidden widgets speak (#631).
  export TEST_RUNNER_WIDGET_FACES=1 TEST_RUNNER_QA_TOUR_DIR="$RUNNER_TEMP/ci-ios-failure/widget-redaction"
  # Build first, then boot; tests start while data migration finishes. Booting during the build (step 2) slowed it
  # 2.6 → 11.6 min and the first test 9.3 → 16.7 min (runs 50553359416, 50590962621): reverted.
  xcodebuild "${build_args[@]}" build-for-testing
  check_app_group "$RUNNER_TEMP/derived/Build/Products/Debug-iphonesimulator/Changelog.app"
  xcrun simctl boot "$sim_udid"
  # Snapshot stalls: the app's accessibility server went silent ~2 min right after the restore and Huckleberry
  # previews and a failed save (#502 run 50679164223, #491 run 50627281217); its log rides the failure artifact.
  mkdir -p "$RUNNER_TEMP/ci-ios-failure/app-log"
  xcrun simctl spawn "$sim_udid" log stream --style compact --predicate 'process == "Changelog"' \
    > "$RUNNER_TEMP/ci-ios-failure/app-log/$shard.txt" 2>&1 &
  app_log=$!
  trap 'python3 -I "$xcfail" report || true; kill "$app_log" 2>/dev/null || true
        xcrun simctl ui "$sim_udid" appearance light' EXIT
  local pass name tests look attempts
  # Unit tests alone first (throughput review 2026-12-21, item 3): with fast fail a red one ends the job in minutes.
  if [[ "$shard" == test ]]; then run_tests 2 QuickLogUnit CoreAppTests; fi
  for pass in ${bundles[@]+"${bundles[@]}"}; do
    tests=() look=light attempts=2
    while IFS= read -r name; do tests+=("$name"); done < <(area_tests "$pass")
    if [[ "$pass" == QuickLogDark ]]; then look=dark; fi
    if [[ "$pass" == WidgetEditor ]]; then attempts=1; fi
    xcrun simctl ui "$sim_udid" appearance "$look"
    run_tests "$attempts" "$pass" "${tests[@]}"
  done
  return "$red"
}

# Copies every screenshot this job owes, each from the test that must take it: a set's one test, or its light and dark
# pair in that order (tests/test_ci_paths.py checks the sets), and in $PLANNED the later pages of a long screen that the
# plan names. Missing, taken twice or by another test: red. More pages of an owed page 1 come along, without a gap.
extract() {
  local out="$RUNNER_TEMP/quick-log-attachments" shots="$RUNNER_TEMP/quick-log-shots" bundle manifests=() problems name file
  mkdir -p "$shots"
  for bundle in ${bundles[@]+"${bundles[@]}"}; do
    xcrun xcresulttool export attachments --path "$RUNNER_TEMP/$bundle.xcresult" --output-path "$out-$bundle" >/dev/null
    # XCTest retry: keep each test's last repetition, the one that passed (#401 run 50265498398).
    jq --arg folder "$out-$bundle" '[group_by(.testIdentifier)[]
        | (.[0].testIdentifier | rtrimstr("()") | split("/")[-2:] | join("/")) as $test | [.[].attachments[]]
        | (map(.repetitionNumber // 1) | max) as $last | .[] | select((.repetitionNumber // 1) == $last)
        | {test: $test, file: "\($folder)/\(.exportedFileName)"}
          + (.suggestedHumanReadableName | capture("^(?<name>[a-z0-9]+(-[a-z0-9]+)*)(_[^/]+)?(\\.png)?$"))]' \
      "$out-$bundle/manifest.json" > "$out-$bundle.json"
    manifests+=("$out-$bundle.json")
  done
  jq -n --arg on "$areas" --arg planned "${PLANNED:-}" --slurpfile sets <(cat "$sets_dir"/*.json) \
    --slurpfile taken <(cat /dev/null ${manifests[@]+"${manifests[@]}"}) '
    def page1: sub("-[2-8]$"; "-1");
    ($on | split(",")) as $on
    | ([$sets[] | select(.area | IN($on[])) | .tests as $tests
        | (.light // [] | .[] | {(.): $tests[0]}), (.dark // [] | .[] | {(.): $tests[-1]})] | add // {}) as $sets
    | (reduce ($planned | split(",")[]) as $page ($sets; if $sets[$page] or ($sets[$page | page1] | not) then .
        else .[$page] = $sets[$page | page1] end)) as $owed
    | [$taken[][] | .by = ($owed[.name] // $owed[.name | page1]) | select(.by)] as $found
    | [$found[].name | select($sets[.] | not) | capture("^(?<screen>.*-)(?<n>[3-8])$")
       | "\(.screen)\((.n | tonumber) - 1)"] as $before
    | {found: $found, problems: ([($owed | keys)[], $before[]] - [$found[].name] | map("\(.) is missing")
        + [$found[] | select(.test != .by) | "\(.name) came from \(.test), not \(.by)"]
        + [$found | group_by(.name)[] | select(length > 1) | "\(.[0].name) came twice"])}' > "$out.json"
  problems="$(jq -r '.problems | join(", ")' "$out.json")"
  if [[ -n "$problems" ]]; then
    echo "::error::Screenshots (scripts/screenshot-sets): $problems."
    exit 1
  fi
  while IFS=$'\t' read -r name file; do
    [[ "${file##*/}" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ && "$(file -b --mime-type "$file")" == image/png ]]
    cp "$file" "$shots/$name.png"
  done < <(jq -r '.found[] | [.name, .file] | @tsv' "$out.json")
}

failures() {
  local unit=""
  [[ "$1" != test ]] || unit=QuickLogUnit
  for bundle in $unit ${bundles[@]+"${bundles[@]}"}; do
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
