#!/bin/bash
# Home runner job hook (owner 2026-12-18), installed root-owned like job-started.sh. After each job: delete its
# phones, workspace, downloaded actions and tool cache, so nothing a job wrote reaches the next job on this runner.
# The runner itself ends the job's leftover processes. Never fails the job.
/bin/bash /usr/local/libexec/changelog-home/job-started.sh
work="$(dirname "${RUNNER_TEMP:-/nonexistent/_temp}")"
if [[ -d "$work" && "$(basename "$work")" == _work ]]; then
  case "${GITHUB_WORKSPACE:-}" in "$work"/?*) /bin/rm -rf "$GITHUB_WORKSPACE" ;; esac
  /bin/rm -rf "$work/_actions" "$work/_tool"
fi
exit 0
