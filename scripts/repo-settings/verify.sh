#!/usr/bin/env bash
set -euo pipefail

repo="${GITHUB_REPOSITORY:-}"
if [[ -z "$repo" ]]; then
  repo="$(cd -- "$(dirname -- "$0")" && gh repo view --json nameWithOwner --jq .nameWithOwner)"
fi
if [[ ! "$repo" =~ ^[a-zA-Z0-9-]+/[a-zA-Z0-9_.-]+$ || "$repo" == */. || "$repo" == */.. ]]; then
  echo "Expected GITHUB_REPOSITORY in owner/name form." >&2
  exit 1
fi
api="repos/$repo"
verify_rules() {
  local ruleset actions_id
  actions_id="$(gh api apps/github-actions --jq .id)"
  ruleset="$(gh api --paginate "$api/rulesets" --jq '.[] | select(.name == "factory-main") | .id')"
  if [[ ! "$ruleset" =~ ^[0-9]+$ ]]; then
    echo "factory-main ruleset absent or ambiguous" >&2
    return 1
  fi
  gh api "$api/rulesets/$ruleset" |
    python3 "$(dirname "$0")/ruleset.py" "$actions_id"
  echo "factory-main: native merge queue, non-strict CI checks, no bypass."
}
verify_environments() {
  local environment settings
  for environment in factory factory-assign factory-write testflight supabase; do
    if ! settings="$(gh api "$api/environments/$environment" 2>/dev/null)"; then
      if [[ "$environment" == testflight || "$environment" == supabase ]] &&
        jq -e '(.status | tostring) == "404"' <<< "$settings" >/dev/null; then
        echo "::notice::$environment not created yet; deployment stays off."
        continue
      fi
      echo "Could not verify $environment." >&2
      return 1
    fi
    jq -e --arg env "$environment" '.name == $env and
      ($env != "supabase" or all(.protection_rules[]?; .type != "required_reviewers")) and
      .deployment_branch_policy == {custom_branch_policies: true, protected_branches: false}' <<< "$settings" >/dev/null
    gh api --paginate --slurp "$api/environments/$environment/deployment-branch-policies" |
      jq -e '[.[].branch_policies[]] | length == 1 and
        all(.[]; .name == "main" and .type == "branch")' >/dev/null
    echo "$environment: main branch only."
  done
}
if [[ "${1:-}" == rules ]]; then
  verify_rules
  exit
fi
if [[ "${1:-}" == environments ]]; then
  verify_environments
  exit
fi
echo "Expected: Wiki and Discussions disabled; visibility remains an owner decision."
gh api "$api" --jq '{private, has_wiki, has_discussions, allow_auto_merge, security_and_analysis}'
echo "Expected: Actions enabled and full-SHA action pinning required."
gh api "$api/actions/permissions"
echo "Expected: read-only default token; Actions cannot approve PRs."
gh api "$api/actions/permissions/workflow"
echo "Expected: all external fork contributors require workflow approval."
gh api "$api/actions/permissions/fork-pr-contributor-approval"
echo "Expected: zero repository-level secrets."
gh api "$api/actions/secrets" --jq '{total_count}'
echo "Expected: factory, factory-assign, factory-write, testflight and supabase restricted to main; confirm enforcement on the current plan."
verify_environments
echo "Expected: Copilot workflow approval disabled; agent PR jobs have no secrets and firewall remains on."
gh api "$api/copilot/cloud-agent/configuration" \
  --jq '{require_actions_workflow_approval, is_firewall_enabled}'
echo "Expected: collaborators-only interactions, six-month limit expiring 2027-06-11 unless renewed."
gh api "$api/interaction-limits"
verify_rules
echo "Expected after public flip: private vulnerability reporting and Dependabot alerts enabled."
gh api "$api/private-vulnerability-reporting"
gh api --method GET "$api/vulnerability-alerts" --silent &&
  echo "Dependabot alerts enabled" || echo "Dependabot alerts unavailable or disabled"
echo "Expected after public flip: CodeQL default setup configured."
gh api "$api/code-scanning/default-setup"
