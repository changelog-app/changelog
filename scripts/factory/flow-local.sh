#!/bin/sh
# Local flow dashboard (ADR 0021). Reads GitHub only; writes nothing there. Needs `gh` signed in and `uv`.
# install|refresh|serve|update|uninstall [--purge]. Uses its own shallow clone; code moves only on `update`.
# `serve` shows the page with a Refresh button on http://127.0.0.1:8421/; `install` keeps it running.
set -eu
umask 077
PLOTLY="plotly==7.2.0"

BASE="$HOME/.cache/changelog-flow"
REPO="$BASE/repo"
OUT="$HOME/Library/Application Support/changelog-flow/dashboard.html"
LABEL="app.changelog.flow"
AGENTS="$HOME/Library/LaunchAgents"
URL="https://github.com/changelog-app/changelog.git"

clone() {
  mkdir -p "$BASE"
  chmod -R go-rwx "$BASE"
  if [ ! -d "$REPO/.git" ]; then
    git clone --quiet --depth 1 "$URL" "$REPO"
  fi
}

# agent NAME COMMAND SCHEDULE_XML
agent() {
  cat > "$AGENTS/$1.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$1</string>
  <key>ProgramArguments</key><array><string>/bin/sh</string><string>$REPO/scripts/factory/flow-local.sh</string><string>$2</string></array>
  <key>EnvironmentVariables</key><dict><key>PATH</key><string>$path</string></dict>
  $3
  <key>StandardOutPath</key><string>$BASE/launchd.log</string>
  <key>StandardErrorPath</key><string>$BASE/launchd.log</string>
</dict></plist>
EOF
  launchctl bootout "gui/$(id -u)" "$AGENTS/$1.plist" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$AGENTS/$1.plist"
}

case "${1:-}" in
  serve)
    clone
    cd "$REPO"
    exec uv run --quiet --with "$PLOTLY" python3 -m scripts.factory.flow_dashboard --out "$OUT" --serve
    ;;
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
    launchctl kickstart -k "gui/$(id -u)/$LABEL.serve" 2>/dev/null || true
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
    mkdir -p "$AGENTS"
    agent "$LABEL" refresh "<key>StartCalendarInterval</key><dict><key>Hour</key><integer>7</integer><key>Minute</key><integer>0</integer></dict>"
    agent "$LABEL.serve" serve "<key>RunAtLoad</key><true/><key>KeepAlive</key><true/>"
    "$0" refresh
    ;;
  uninstall)
    for name in "$LABEL" "$LABEL.serve"; do
      launchctl bootout "gui/$(id -u)" "$AGENTS/$name.plist" 2>/dev/null || true
      rm -f "$AGENTS/$name.plist"
    done
    if [ "${2:-}" = "--purge" ]; then
      rm -rf "$BASE" "$(dirname "$OUT")"
    fi
    ;;
  *)
    echo "usage: $0 install|refresh|serve|update|uninstall [--purge]" >&2
    exit 2
    ;;
esac
