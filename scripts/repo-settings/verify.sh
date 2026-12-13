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
verify_issuer() {
  : "${FACTORY_CHECKS_APP_ID:?Set the independently verified checks-only App ID}"
  local merge_id checks_id
  merge_id="$(gh api "$api/environments/factory-write/variables/FACTORY_APP_ID" --jq .value)"
  checks_id="$(gh api "$api/environments/factory-checks/variables/FACTORY_CHECKS_APP_ID" --jq .value)"
  if [[ ! "$merge_id" =~ ^[1-9][0-9]*$ || ! "$FACTORY_CHECKS_APP_ID" =~ ^[1-9][0-9]*$ ||
        "$FACTORY_CHECKS_APP_ID" == "$merge_id" ]]; then
    echo "Expected distinct positive App IDs for the checks issuer and merge App." >&2
    return 1
  fi
  if [[ "$FACTORY_CHECKS_APP_ID" != "$checks_id" ]]; then
    echo "The supplied checks issuer does not match FACTORY_CHECKS_APP_ID in factory-checks." >&2
    return 1
  fi
}
verify_rules() {
  verify_issuer
  local ruleset actions_id
  actions_id="$(gh api apps/github-actions --jq .id)"
  ruleset="$(gh api --paginate "$api/rulesets" --jq '.[] | select(.name == "factory-main") | .id')"
  if [[ ! "$ruleset" =~ ^[0-9]+$ ]]; then
    echo "factory-main ruleset absent or ambiguous" >&2
    return 1
  fi
  gh api "$api/rulesets/$ruleset" |
    python3 "$(dirname "$0")/ruleset.py" verify "$actions_id" "$FACTORY_CHECKS_APP_ID"
  echo "factory-main: strict required checks, verified issuers, no bypass."
}
verify_environments() {
  local environment
  for environment in factory factory-assign factory-write factory-checks; do
    gh api "$api/environments/$environment" |
      jq -e --arg env "$environment" '.name == $env and
        .deployment_branch_policy == {custom_branch_policies: true, protected_branches: false}' >/dev/null
    gh api --paginate --slurp "$api/environments/$environment/deployment-branch-policies" |
      jq -e '[.[].branch_policies[]] | length == 1 and
        all(.[]; .name == "main" and .type == "branch")' >/dev/null
    echo "$environment: main branch only."
  done
}
if [[ "${1:-}" == issuer ]]; then
  verify_issuer
  exit
fi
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
echo "Expected: factory, factory-assign, factory-write and factory-checks restricted to main; confirm enforcement on the current plan."
verify_environments
echo "Expected: Copilot workflow approval disabled; agent PR jobs have no secrets and firewall remains on."
gh api "$api/copilot/cloud-agent/configuration" \
  --jq '{require_actions_workflow_approval, is_firewall_enabled}'
echo "Expected: collaborators-only interactions, six-month limit expiring 2027-06-11 unless renewed."
gh api "$api/interaction-limits"
if [[ -n "${FACTORY_CHECKS_APP_ID:-}" ]]; then
  verify_rules
else
  echo "Rules not verified; after the rules phase set FACTORY_CHECKS_APP_ID to the checks-only App ID and run verify.sh rules."
fi
echo "Expected after public flip: private vulnerability reporting and Dependabot alerts enabled."
gh api "$api/private-vulnerability-reporting"
gh api --method GET "$api/vulnerability-alerts" --silent &&
  echo "Dependabot alerts enabled" || echo "Dependabot alerts unavailable or disabled"
echo "Expected after public flip: CodeQL default setup configured."
gh api "$api/code-scanning/default-setup"
