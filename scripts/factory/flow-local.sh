#!/bin/sh
# Local factory health dashboard on the owner's Mac (ADR 0021). Reads GitHub only; writes nothing there.
#   scripts/factory/flow-local.sh install    clone, daily LaunchAgent (07:00 local), first render
#   scripts/factory/flow-local.sh refresh    render with the code already in the clone (what the agent runs)
#   scripts/factory/flow-local.sh update     move the clone to the newest main, after reading what changed
#   scripts/factory/flow-local.sh uninstall  remove the agent; add --purge to delete the cache and page too
# Needs `gh` signed in on this Mac (`gh auth login`) and `uv`. Never uses the main checkout. Code only changes on
# `update`, so a new main revision never runs with your GitHub login unreviewed.
set -eu
umask 077
PLOTLY="plotly==7.2.0"

BASE="$HOME/.cache/changelog-flow"
REPO="$BASE/repo"
OUT="$HOME/Library/Application Support/changelog-flow/dashboard.html"
LABEL="app.changelog.flow"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
URL="https://github.com/changelog-app/changelog.git"

clone() {
  mkdir -p "$BASE"
  chmod -R go-rwx "$BASE"
  if [ ! -d "$REPO/.git" ]; then
    git clone --quiet --depth 1 "$URL" "$REPO"
  fi
}

case "${1:-}" in
  refresh)
    clone
    cd "$REPO"
    uv run --quiet --with "$PLOTLY" python3 -m scripts.factory.flow_dashboard --out "$OUT"
    ;;
  update)
    clone
    git -C "$REPO" fetch --quiet --depth 1 origin main
    git -C "$REPO" --no-pager log --oneline -1 FETCH_HEAD
    git -C "$REPO" reset --quiet --hard FETCH_HEAD
    ;;
  install)
    for tool in gh uv git; do
      command -v "$tool" >/dev/null || { echo "Install $tool first." >&2; exit 1; }
    done
    if ! env -u GH_TOKEN -u GITHUB_TOKEN gh auth status >/dev/null 2>&1; then
      echo "Run 'gh auth login' once so the daily job can read GitHub." >&2
      exit 1
    fi
    clone
    path="$(dirname "$(command -v gh)"):$(dirname "$(command -v uv)"):$(dirname "$(command -v git)"):/usr/bin:/bin"
    mkdir -p "$(dirname "$PLIST")"
    cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>/bin/sh</string><string>$REPO/scripts/factory/flow-local.sh</string><string>refresh</string></array>
  <key>EnvironmentVariables</key><dict><key>PATH</key><string>$path</string></dict>
  <key>StartCalendarInterval</key><dict><key>Hour</key><integer>7</integer><key>Minute</key><integer>0</integer></dict>
  <key>StandardOutPath</key><string>$BASE/launchd.log</string>
  <key>StandardErrorPath</key><string>$BASE/launchd.log</string>
</dict></plist>
EOF
    launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$PLIST"
    "$0" refresh
    ;;
  uninstall)
    launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
    rm -f "$PLIST"
    if [ "${2:-}" = "--purge" ]; then
      rm -rf "$BASE" "$(dirname "$OUT")"
    fi
    ;;
  *)
    echo "usage: $0 install|refresh|update|uninstall [--purge]" >&2
    exit 2
    ;;
esac
