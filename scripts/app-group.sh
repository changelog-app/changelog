#!/usr/bin/env bash
# Simulator signing links App Group entitlements into both executables (#313).
simulator_signing_args=(CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=)

check_app_group() {
  local app="$1" arch bundle executable
  arch="$(uname -m)"
  for bundle in "$app" "$app/PlugIns/ChangelogWidgets.appex"; do
    codesign --verify "$bundle" || return 1
    executable="${bundle##*/}"
    if ! xcrun llvm-objdump --macho --arch="$arch" --no-leading-headers \
      --section=__TEXT,__entitlements "$bundle/${executable%.*}" | python3 -I -c '
import plistlib, sys
# Mach-O dumps print arm64 data as little-endian words, with any tail as bytes.
data = b"".join(
    bytes.fromhex(word)[::(-1 if len(word) == 8 else 1)]
    for line in sys.stdin for word in line.split()[1:]
)
groups = plistlib.loads(data).get("com.apple.security.application-groups", []) if data else []
sys.exit("group.com.kivarsha.changelog" not in groups)
'; then
      echo "::error::$executable lacks the widget App Group in its simulator entitlements."
      return 1
    fi
  done
}
