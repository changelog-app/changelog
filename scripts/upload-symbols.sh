#!/usr/bin/env bash
# Debug symbols of the build just uploaded, for function names in crash reports (ADR 0029). After the TestFlight upload,
# main only. No token → nothing to do. Sentry down → warning: ci.yml never fails the release for this step.
# The tool's own output stays out of the public log: it names the organization.
set -euo pipefail
set +x
if [[ -z "${SENTRY_AUTH_TOKEN:-}" || -z "${SENTRY_ORG:-}" ]]; then
  echo "No Sentry token in the testflight environment: symbols not uploaded."
  exit 0
fi
symbols="$RUNNER_TEMP/symbols"
trap 'rm -rf "$symbols" "$RUNNER_TEMP/sentry" "$RUNNER_TEMP/sentry.gz" "$RUNNER_TEMP/symbols.log"' EXIT
[[ -d "$symbols" ]] || { echo "::warning::This build left no debug symbols."; exit 1; }
curl --fail --silent --show-error --location --retry 3 \
  https://github.com/getsentry/toolkit/releases/download/cli%404.9.0/sentry-darwin-arm64.gz -o "$RUNNER_TEMP/sentry.gz"
echo "bd497f96dae91de54e0693d3c5ac7f42a56100a75efddc35872b80a5cec8debc  $RUNNER_TEMP/sentry.gz" | shasum -a 256 -c -s
gunzip "$RUNNER_TEMP/sentry.gz"
chmod +x "$RUNNER_TEMP/sentry"
export SENTRY_PROJECT=changelog SENTRY_CLI_NO_TELEMETRY=1
status=0
"$RUNNER_TEMP/sentry" debug-file upload "$symbols" --type dsym --no-wait > "$RUNNER_TEMP/symbols.log" 2>&1 || status=$?
[[ "$status" == 0 ]] || { echo "::warning::Sentry took no debug symbols (exit $status)."; exit 1; }
echo "Debug symbols are at Sentry."
