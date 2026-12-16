#!/usr/bin/env bash
set -euo pipefail

destination="${1:?Pass an absolute destination directory}"
[[ "$destination" == /* ]]
mkdir -p "$destination"
archive="$destination/supabase.tar.gz"
trap 'rm -f -- "$archive"' EXIT
curl --fail --silent --show-error --location --retry 3 \
  https://github.com/supabase/cli/releases/download/v3.6.0/supabase_linux_amd64.tar.gz \
  -o "$archive"
printf '%s  %s\n' cbba6a39960ff3b4ca8c8052c0ae41dd150d15f0fa50fe1d86e29e2e96890327 "$archive" |
  sha256sum --check --status
tar -xzf "$archive" -C "$destination" supabase
