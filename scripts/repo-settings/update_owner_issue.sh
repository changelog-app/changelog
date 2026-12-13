#!/usr/bin/env bash
set -euo pipefail

[[ "${GITHUB_REF:-}" == refs/heads/main && "${GITHUB_REPOSITORY_ID:-}" == 1492411414 ]]
repo="${GITHUB_REPOSITORY:-}"
[[ "$repo" =~ ^[a-zA-Z0-9-]+/[a-zA-Z0-9_.-]+$ && "$repo" != */. && "$repo" != */.. ]]
[[ $# -le 1 && ( -z "${1:-}" || "${1:-}" == --dry-run ) ]]
api="repos/$repo/issues"
marker='<!-- factory-check-setup:v1 -->'
body="$(cat "$(dirname "$0")/check-setup.txt")"
body="$marker"$'\n\n'"$body"

# Only update this workflow's marked bot comment. Never edit the owner’s issue.
matches="$(gh api --paginate --slurp "$api/7/comments?per_page=100" |
  jq -ce --arg marker "$marker" '[.[][] | select(
    .user.id == 41898282 and .user.login == "github-actions[bot]" and
    (.body | startswith($marker + "\n"))
  ) | {id, body}]')"
case "$(jq length <<<"$matches")" in
  0)
    if [[ "${1:-}" != --dry-run ]]; then
      gh api --method POST "$api/7/comments" -f body="$body" --silent
    fi ;;
  1)
    if ! jq -e --arg body "$body" '.[0].body == $body' <<<"$matches" >/dev/null; then
      id="$(jq -er '.[0].id | select(type == "number" and . > 0)' <<<"$matches")"
      if [[ "${1:-}" != --dry-run ]]; then
        gh api --method PATCH "$api/comments/$id" -f body="$body" --silent
      fi
    fi ;;
  *) echo "Multiple marked setup comments. No changes made." >&2; exit 1 ;;
esac
