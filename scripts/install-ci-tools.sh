#!/usr/bin/env bash
set -euo pipefail

destination="${1:?Pass an absolute destination directory}"
mkdir -p "$destination"
work="$destination"

fetch() {
  local url="$1" digest="$2" name="$3"
  curl --fail --silent --show-error --location --retry 3 --retry-all-errors "$url" -o "$work/$name"
  printf '%s  %s\n' "$digest" "$work/$name" | sha256sum --check --status
}

fetch https://github.com/realm/SwiftLint/releases/download/0.65.1/swiftlint_linux_amd64.zip \
  caeed6f4a679c35539ffaf124f6c4ab4a8416917f7d8796279dc52b74026059d swiftlint.zip
unzip -o -q "$work/swiftlint.zip" swiftlint -d "$work"
chmod 755 "$destination/swiftlint"

fetch https://github.com/rhysd/actionlint/releases/download/v1.7.12/actionlint_1.7.12_linux_amd64.tar.gz \
  8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8 actionlint.tar.gz
tar -xzf "$work/actionlint.tar.gz" -C "$destination" actionlint

fetch https://github.com/zizmorcore/zizmor/releases/download/v1.33.1/zizmor-x86_64-unknown-linux-gnu.tar.gz \
  3e6a301c7a820a2501915f5a9de8c0486da82bdec7965f068477538a98743d43 zizmor.tar.gz
tar -xzf "$work/zizmor.tar.gz" -C "$destination" zizmor

fetch https://github.com/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_linux_x64.tar.gz \
  551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb gitleaks.tar.gz
tar -xzf "$work/gitleaks.tar.gz" -C "$destination" gitleaks

fetch https://github.com/github/gh-aw/releases/download/v1.4.8/linux-amd64 \
  706ecc3eb412d19e0fa4059c87bf8e18c945e61d1e599792697e76886a567826 gh-aw
chmod 755 "$destination/gh-aw"

fetch https://github.com/denoland/deno/releases/download/v2.9.9/deno-x86_64-unknown-linux-gnu.zip \
  96d071a7efe3104f3aab665ea4cfd7be8268a9b0e1ecdb4648b0108da91dd909 deno.zip
unzip -o -q "$work/deno.zip" deno -d "$destination"

rm -f "$work/swiftlint.zip" "$work/actionlint.tar.gz" \
  "$work/zizmor.tar.gz" "$work/gitleaks.tar.gz" "$work/deno.zip"
