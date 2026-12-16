#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 ]]; then
  echo "Usage: $0 BASE HEAD" >&2
  exit 2
fi

base="$1"
if [[ "$base" == 0000000000000000000000000000000000000000 ]]; then
  base="$(git hash-object -t tree --stdin </dev/null)"
fi

# Read head blobs, not the checkout (PR workflows check out a synthetic merge).
# No rename detection: moving an existing migration always includes a deletion.
git diff --raw --no-abbrev --no-renames -z "$base" "$2" -- supabase/migrations/ |
  while IFS= read -r -d '' entry && IFS= read -r -d '' path; do
    read -r _ mode _ blob status <<< "$entry"
    if [[ "$status" != A || "$mode" != 100644 && "$mode" != 100755 ]]; then
      printf 'Migrations are append-only. Rejected %s: %q\n' "$status" "$path" >&2
      exit 1
    fi
    if ! git cat-file blob "$blob" | perl -0777 -ne '
      # PostgreSQL permits nested block comments between SQL keywords.
      my $block = qr{(/\*(?:[^*/]++|/(?!\*)|\*(?!/)|(?-1))*+\*/)};
      exit 1 if /\x00|\b(?:drop|truncate|rename)\b|\bdelete\b(?:\s++|--[^\r\n]*+|$block)++from\b/i;
    '; then
      printf 'Migration must contain only additive SQL: %q\n' "$path" >&2
      exit 1
    fi
  done
