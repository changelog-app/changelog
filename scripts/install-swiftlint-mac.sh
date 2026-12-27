#!/usr/bin/env bash
# Keep the version equal to scripts/install-ci-tools.sh, which ci-core uses.
set -euo pipefail
cd "$RUNNER_TEMP"
curl --fail --silent --show-error --location --retry 3 \
  https://github.com/realm/SwiftLint/releases/download/0.65.1/portable_swiftlint.zip \
  -o swiftlint.zip
echo 'c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0  swiftlint.zip' | shasum -a 256 -c
unzip -q swiftlint.zip swiftlint -d swiftlint
echo "$RUNNER_TEMP/swiftlint" >> "$GITHUB_PATH"
