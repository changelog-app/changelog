#!/bin/bash
# Home runner job hook (owner 2026-12-18). The owner installs it root-owned from main (docs/OWNER-SETUP.md), so
# job code can't change it. Before each job: delete phones a killed job on this runner left behind.
# Never fails the job.
/usr/bin/xcrun simctl list -j devices 2>/dev/null |
  /usr/bin/jq -r --arg p "ci-${RUNNER_NAME:-none}-" '.devices[][] | select(.name | startswith($p)) | .udid' |
  while read -r udid; do
    /usr/bin/xcrun simctl shutdown "$udid" >/dev/null 2>&1
    /usr/bin/xcrun simctl delete "$udid" >/dev/null 2>&1
  done
exit 0
