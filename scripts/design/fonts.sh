#!/usr/bin/env bash
# Apple SF fonts for HTML design mockups (owner 2026-12-21, ADR 0020). Linux; macOS already has them.
#
# Apple's license allows these fonts only for mockups of Apple-platform apps, and this repo is public: install them
# outside the checkout only. Never commit, cache, upload as an artifact or otherwise redistribute them; ci-core
# rejects font binaries anywhere in the repo (tests/test_design.py).
#
# Download or extraction fails → open look-alike (Inter) and scripts/design/render.py stamps "fallback font".
# Never fails the caller: exit 0 with one line saying which fonts are installed.
set -uo pipefail

dest="${1:-$HOME/.local/share/fonts/apple-sf}"
base=https://devimages-cdn.apple.com/design/resources/download
# 7-Zip 23.01 reads Apple's LZFSE disk images and the xar/cpio package inside; p7zip 16.02 cannot.
sevenzip_url=https://www.7-zip.org/a/7z2301-linux-x64.tar.xz
sevenzip_sha=23babcab045b78016e443f862363e4ab63c77d75bc715c0b3463f6134cbcf318
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

case "$(realpath -m "$dest")/" in
  "$(git rev-parse --show-toplevel 2>/dev/null || echo /nonexistent)"/*)
    echo "Refusing to install fonts inside the repository: $dest" >&2
    exit 1 ;;
esac

fetch_sf() {
  curl -fsSL --retry 3 --max-time 120 -o "$work/7z.tar.xz" "$sevenzip_url" &&
    echo "$sevenzip_sha  $work/7z.tar.xz" | sha256sum -c --quiet - &&
    tar -xf "$work/7z.tar.xz" -C "$work" 7zz || return 1
  local name
  for name in SF-Pro SF-Mono; do
    curl -fsSL --retry 3 --max-time 300 -o "$work/$name.dmg" "$base/$name.dmg" || return 1
    mkdir -p "$work/$name"
    # Disk image → installer package (xar) → Payload~ (cpio) → Library/Fonts/*.otf
    (
      set -e
      cd "$work/$name"
      "$work/7zz" x -y -bd "../$name.dmg" >/dev/null
      find . -maxdepth 2 -name '*.pkg' -print0 | xargs -0 -I{} "$work/7zz" x -y -bd -opkg {} >/dev/null
      find pkg -name 'Payload*' -type f -print0 | xargs -0 -I{} "$work/7zz" x -y -bd -ofonts {} >/dev/null
    ) || return 1
  done
  mkdir -p "$dest"
  find "$work" -path '*/Library/Fonts/*' \( -name '*.otf' -o -name '*.ttf' \) -exec cp {} "$dest/" \;
  fc-cache -f "$dest" >/dev/null 2>&1
  grep -q 'SF Pro Rounded' <<< "$(fc-list : family)"
}

if grep -q 'SF Pro Rounded' <<< "$(fc-list : family 2>/dev/null)"; then
  echo "SF fonts: already installed"
elif fetch_sf; then
  echo "SF fonts: installed from Apple ($(find "$dest" -type f | wc -l) files)"
else
  sudo apt-get install -y -qq fonts-inter >/dev/null 2>&1 || true
  fc-cache -f >/dev/null 2>&1 || true
  echo "SF fonts: download failed; fallback font (renders are stamped \"fallback font\")"
fi
exit 0
