#!/usr/bin/env bash
# Agent QA (owner request 2026-12-15): a Copilot agent drives the app on a fresh simulator.
# prepare: build, boot, install, tools. run: one Copilot CLI session (simulator + write tools only).
# check: validate report.json, summarize. Output: $RUNNER_TEMP/agent-qa.
set -euo pipefail
# shellcheck source=scripts/app-group.sh
source "$(dirname "${BASH_SOURCE[0]}")/app-group.sh"
out="$RUNNER_TEMP/agent-qa"
state="$RUNNER_TEMP/agent-qa.env"
COPILOT_CLI=1.0.127 SIM_MCP=2.2.1 FB_IDB=1.7.7

prepare() {
  local app="$RUNNER_TEMP/qa-derived/Build/Products/Debug-iphonesimulator/Changelog.app"
  mkdir -p "$out"
  xcodegen generate
  xcodebuild -project Changelog.xcodeproj -scheme Changelog -sdk iphonesimulator -configuration Debug \
    -onlyUsePackageVersionsFromResolvedFile -derivedDataPath "$RUNNER_TEMP/qa-derived" \
    "${simulator_signing_args[@]}" -quiet build
  check_app_group "$app"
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
  udid="$(xcrun simctl create AgentQA "$sim_type" "$runtime")"
  xcrun simctl bootstatus "$udid" -b >/dev/null
  xcrun simctl install "$udid" "$app"
  brew tap facebook/fb >/dev/null
  brew install --quiet facebook/fb/idb-companion
  pipx install --quiet "fb-idb==$FB_IDB"
  npm install --global --silent "@github/copilot@$COPILOT_CLI" "ios-simulator-mcp@$SIM_MCP"
  printf 'UDID=%s\nDEVICE=%q\n' "$udid" "$sim_name, iOS $sim_os" > "$state"
  echo "Agent QA on $sim_name, iOS $sim_os ($udid)"
}

run() {
  # shellcheck disable=SC1090
  source "$state"
  model="$(ruby scripts/factory/models.rb .github/factory/models.yml qa_agent)"
  jq -n --arg udid "$UDID" --arg dir "$out" '{mcpServers: {"ios-simulator": {type: "local",
    command: "ios-simulator-mcp", args: [], tools: ["*"],
    env: {IDB_UDID: $udid, IOS_SIMULATOR_MCP_DEFAULT_OUTPUT_DIR: $dir}}}}' > "$RUNNER_TEMP/agent-qa-mcp.json"
  prompt="$(cat .github/agent-qa/prompt.md
    echo
    cat "$RUNNER_TEMP/agent-qa-coverage.md"
    echo
    echo "Output directory: $out"
    echo "Simulator: $DEVICE ($UDID). Bundle ID: com.kivarsha.changelog.")"
  xcrun simctl launch "$UDID" com.kivarsha.changelog >/dev/null
  # Run 49580747297: first describe-all saw "no frontmost application", screenshots "Could not determine valid
  # screen". Start the agent only once the accessibility tree and the screen both answer.
  for _ in $(seq 30); do
    if idb ui describe-all --udid "$UDID" --json >/dev/null 2>&1 &&
        xcrun simctl io "$UDID" screenshot "$RUNNER_TEMP/agent-qa-warmup.png" >/dev/null 2>&1; then
      break
    fi
    sleep 2
  done
  # No shell tool: the agent never sees the Copilot token in its environment.
  copilot -p "$prompt" --model "$model" --additional-mcp-config "@$RUNNER_TEMP/agent-qa-mcp.json" \
    --allow-tool ios-simulator --allow-tool write --deny-tool shell --disable-builtin-mcps \
    --no-ask-user --add-dir "$out"
}

check() {
  python3 -I - "$out" "${GITHUB_STEP_SUMMARY:-/dev/null}" <<'PY'
import json, pathlib, re, sys

out, summary = pathlib.Path(sys.argv[1]), sys.argv[2]
VERDICTS = {"works", "needs improvement", "needs redesign", "broken", "not covered"}
AREAS = {a["area"] for a in json.loads(pathlib.Path(".github/agent-qa/areas.json").read_text())["areas"]}
report = json.loads((out / "report.json").read_text())
assert report.get("version") == 1 and isinstance(report.get("flows"), list) and 0 < len(report["flows"]) <= 40
assert (out / "report.md").is_file(), "report.md missing"
def text(value, limit):
    assert isinstance(value, str) and 0 < len(value) <= limit, value
for flow in report["flows"]:
    assert set(flow) <= {"flow", "area", "persona", "verdict", "steps", "expected", "actual", "screenshots", "notes"}, flow
    text(flow["flow"], 80)
    assert flow.get("area") in AREAS, flow
    assert flow["persona"] in {"parent", "partner"} and flow["verdict"] in VERDICTS, flow
    assert isinstance(flow["steps"], list) and len(flow["steps"]) <= 20
    for step in flow["steps"]:
        text(step, 200)
    for key in ("expected", "actual", "notes"):
        if flow.get(key):
            text(flow[key], 400)
    for shot in flow.get("screenshots", []):
        assert re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,80}\.png", shot) and (out / shot).is_file(), shot
counts = {v: sum(f["verdict"] == v for f in report["flows"]) for v in sorted(VERDICTS)}
with open(summary, "a", encoding="utf-8") as handle:
    print("### Agent QA\n", file=handle)
    print("\n".join(f"- {v}: {n}" for v, n in counts.items()), file=handle)
print(counts)
PY
}

case "${1:-}" in
  prepare|run|check) "$1" ;;
  *) echo "usage: agent-qa.sh prepare|run|check" >&2; exit 2 ;;
esac
