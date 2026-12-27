#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
case $# in
  0)
    head=HEAD
    if ! base="$(git merge-base origin/main "$head" 2>/dev/null)"; then
      echo "No merge base with origin/main. Fetch the base history or run: scripts/check.sh BASE HEAD" >&2
      exit 2
    fi
    pending="$(git status --porcelain --untracked-files=all -- supabase/migrations/)"
    if [[ -n "$pending" ]]; then
      echo "Migration changes are uncommitted. Commit them before running scripts/check.sh." >&2
      exit 2
    fi
    ;;
  2) base="$1"; head="$2" ;;
  *) echo "Usage: scripts/check.sh [BASE HEAD]" >&2; exit 2 ;;
esac

runtime_lib="$(swiftc -print-target-info | jq -r '.paths.runtimeLibraryPaths[0]')"
export LINUX_SOURCEKIT_LIB_PATH="$runtime_lib/../.."

gitleaks git --no-banner --redact=100 --log-level error --log-opts="--full-history HEAD"
gitleaks dir --no-banner --redact=100 --log-level error .
shopt -s nullglob
workflows=(.github/workflows/*.yml)
ordinary=()
for workflow in "${workflows[@]}"; do
  [[ "$workflow" == *.lock.yml ]] || ordinary+=("$workflow")
done
locks=(.github/workflows/*.lock.yml)
actionlint "${ordinary[@]}"
actionlint -ignore 'property "workflow_(ref|sha)" is not defined' \
  -ignore 'unexpected key "cache-mode" for "job" section' \
  -ignore 'unexpected key "queue" for "concurrency" section' \
  "${locks[@]}"
zizmor --offline .github/workflows
if grep -R -nE '^[[:space:]]*pull_request_target:' .github/workflows --include='*.yml'; then
  echo "Public workflows must not use pull_request_target." >&2
  exit 1
fi

for lock in "${locks[@]}"; do
  original="$(mktemp)"
  cp "$lock" "$original"
  trap 'cp "$original" "$lock"; rm -f "$original"' EXIT
  gh-aw compile "$(basename "$lock" .lock.yml)" --action-tag 8320375318b28229673a6b518c5208d774f7f30c \
    --no-check-update --no-logo --actionlint=false --zizmor=false
  sed -i 's|github/gh-aw/actions/setup@8320375318b28229673a6b518c5208d774f7f30c # 8320375318b28229673a6b518c5208d774f7f30c|github/gh-aw/actions/setup@8320375318b28229673a6b518c5208d774f7f30c|g' "$lock"
  diff -u "$original" "$lock"
  cp "$original" "$lock"
  rm -f "$original"
  trap - EXIT
done

scripts/check-migrations.sh "$base" "$head"
deno check --no-remote --no-npm supabase/functions
deno test --no-remote --no-npm supabase/functions
swift build --package-path Packages/Core
swift test --package-path Packages/Core --enable-code-coverage
python3 -m unittest discover -s tests -v
ruby tests/workflow_invariants_test.rb
swift format lint --strict --recursive App Packages/Core/Sources Packages/Core/Tests QuickLogUITests
boundary="$(mktemp -d)"
trap 'rm -rf "$boundary"' EXIT
mkdir -p "$boundary/Packages/Core/Sources"
canary="$boundary/Packages/Core/Sources/BoundaryCanary.swift"
for content in 'import SwiftUI' $'#if canImport(UIKit)\n#endif' 'import Supabase'; do
  printf '%s\n' "$content" > "$canary"
  if swiftlint lint --strict "$canary" > "$boundary/output" 2>&1; then
    echo "Core boundary rule did not reject its test input" >&2
    exit 1
  fi
  grep -q 'core_framework_boundary' "$boundary/output"
done
rm -rf "$boundary"
trap - EXIT
swiftlint lint --strict
