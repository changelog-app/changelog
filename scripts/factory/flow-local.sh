#!/bin/sh
# Local flow dashboard (ADR 0021). Reads GitHub and this Mac's usage logs; writes nothing there. Needs `gh` signed in and `uv`.
# install|serve|refresh|update|uninstall [--purge]. Uses its own shallow clone; code moves only on `update`.
# `install` keeps `serve` running: the page with a Refresh button on http://127.0.0.1:8421/. It replaces the daily
# job of an older install: run `update`, then `install`.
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
  serve)
    cd "$(dirname "$0")/../.."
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
    launchctl kickstart -k "gui/$(id -u)/$LABEL" 2>/dev/null || true
    ;;
  install)
    for tool in gh uv git; do
      command -v "$tool" >/dev/null || { echo "Install $tool first." >&2; exit 1; }
    done
    if ! env -u GH_TOKEN -u GITHUB_TOKEN gh auth status >/dev/null 2>&1; then
      echo "Run 'gh auth login' once so the dashboard can read GitHub." >&2
      exit 1
    fi
    clone
    grep -q '^  serve)' "$REPO/scripts/factory/flow-local.sh" || {
      echo "The installed code has no server yet. Run '$0 update', then '$0 install'." >&2
      exit 1
    }
    path="$(dirname "$(command -v gh)"):$(dirname "$(command -v uv)"):$(dirname "$(command -v git)"):/usr/bin:/bin"
    mkdir -p "$(dirname "$PLIST")"
    # Interactive: launchd slows other jobs down, a refresh on a busy Mac took minutes instead of seconds.
    cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>/bin/sh</string><string>$REPO/scripts/factory/flow-local.sh</string><string>serve</string></array>
  <key>EnvironmentVariables</key><dict><key>PATH</key><string>$path</string></dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardOutPath</key><string>$BASE/launchd.log</string>
  <key>StandardErrorPath</key><string>$BASE/launchd.log</string>
</dict></plist>
EOF
    launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$PLIST"
    echo "http://127.0.0.1:8421/"
    ;;
  uninstall)
    launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
    rm -f "$PLIST"
    if [ "${2:-}" = "--purge" ]; then
      rm -rf "$BASE" "$(dirname "$OUT")"
    fi
    ;;
  *)
    echo "usage: $0 install|serve|refresh|update|uninstall [--purge]" >&2
    exit 2
    ;;
esac
