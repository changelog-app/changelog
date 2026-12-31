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

# Words that can lose data, anywhere in a new migration, need their line there. What else changes: kept_data.py.
list=supabase/tests/intended_changes.txt
listed="$(git show "$2:$list" 2>/dev/null || true)"

# Read head blobs, not the checkout (PR workflows check out a synthetic merge).
# No rename detection: moving an existing migration always includes a deletion.
git diff --raw --no-abbrev --no-renames -z "$base" "$2" -- supabase/migrations/ |
  while IFS= read -r -d '' entry && IFS= read -r -d '' path; do
    read -r _ mode _ blob status <<< "$entry"
    if [[ "$status" != A || "$mode" != 100644 && "$mode" != 100755 ]]; then
      printf 'Migrations are append-only. Rejected %s: %q\n' "$status" "$path" >&2
      exit 1
    fi
    found="$(git cat-file blob "$blob" | FILE="${path##*/}" perl -CS -0777 -ne '
      # PostgreSQL permits nested block comments between SQL keywords.
      my $block = qr{(/\*(?:[^*/]++|/(?!\*)|\*(?!/)|(?-1))*+\*/)};
      my $gap = qr{(?:\s++|--[^\r\n]*+|$block)++};
      my $supabase = qr{"?\b(?:auth|graphql|graphql_public|net|pgmq|pgsodium|realtime|storage|supabase_functions
        |supabase_migrations|vault|_analytics|_realtime|_supavisor)\b"?$gap?\.}xi;
      die "NUL byte\n" if /\x00/;
      while (/(?=\b((?:drop|truncate|rename|delete$gap(?:from)|then$gap(?:delete)\b(?!$gap(?:from)\b))\b[^;]*
          |(?:update|into)$gap(?:only$gap)?$supabase[^;]*))/gix) {
        (my $hit = $1) =~ s/\s+/ /g;
        print "$ENV{FILE} text: ", substr($hit, 0, 100) =~ s/ $//r, "\n";
      }
    ' | LC_ALL=C sort -u)"
    meant="$(awk -v file="${path##*/}" '$1 == file && $2 == "text:"' <<< "$listed" | LC_ALL=C sort -u)"
    if [[ "$found" != "$meant" ]]; then
      printf 'Migrations only add. %s (<) differs from what is in the file (>):\n' "$list" >&2
      diff <(printf '%s\n' "$meant") <(printf '%s\n' "$found") | grep '^[<>] .' >&2 || true
      exit 1
    fi
  done
