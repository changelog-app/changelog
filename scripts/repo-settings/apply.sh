#!/usr/bin/env bash
set -euo pipefail

# Run with owner credentials only after reviewing the commands and phase.
phase="${1:-}"
case "$phase" in
  prepare|public|rules|auto-merge)
    repo="${GITHUB_REPOSITORY:-}"
    if [[ -z "$repo" ]]; then
      repo="$(cd -- "$(dirname -- "$0")" && gh repo view --json nameWithOwner --jq .nameWithOwner)"
    fi
    if [[ ! "$repo" =~ ^[a-zA-Z0-9-]+/[a-zA-Z0-9_.-]+$ || "$repo" == */. || "$repo" == */.. ]]; then
      echo "Expected GITHUB_REPOSITORY in owner/name form." >&2
      exit 1
    fi
    api="repos/$repo"
    ;;
  final)
    echo "This separate step is intentionally manual: only after proving PR jobs secretless," >&2
    echo "disable Copilot's Require approval for workflow runs in repository settings." >&2
    exit 1
    ;;
  *)
    echo "Usage: bash scripts/repo-settings/apply.sh {prepare|public|rules|auto-merge|final}" >&2
    echo "Never changes visibility or disables Copilot workflow approval." >&2
    exit 2
    ;;
esac

case "$phase" in
  prepare)
    gh api --method PATCH "$api" -F has_wiki=false -F has_discussions=false --silent
    allowed_actions="$(gh api "$api/actions/permissions" --jq .allowed_actions)"
    gh api --method PUT "$api/actions/permissions" \
      -F enabled=true -f allowed_actions="$allowed_actions" -F sha_pinning_required=true --silent
    gh api --method PUT "$api/actions/permissions/workflow" \
      -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false --silent
    gh api --method PUT "$api/actions/permissions/fork-pr-contributor-approval" \
      -f approval_policy=all_external_contributors --silent
    if [[ "$(gh api "$api/actions/secrets" --jq .total_count)" != 0 ]]; then
      echo "Repository secrets exist; remove or migrate them manually before continuing." >&2
      exit 1
    fi
    environment="$(gh api --paginate "$api/environments" --jq '.environments[] | select(.name == "factory") | .name')"
    if [[ -z "$environment" ]]; then
      printf '%s\n' '{"deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}' |
        gh api --method PUT "$api/environments/factory" --input - --silent
    else
      gh api "$api/environments/factory" |
        jq -e '.deployment_branch_policy.custom_branch_policies == true and .deployment_branch_policy.protected_branches == false' >/dev/null
    fi
    policies="$(gh api --paginate --slurp "$api/environments/factory/deployment-branch-policies")"
    if ! jq -e '[.[].branch_policies[]] | length <= 1 and all(.[]; .name == "main" and .type == "branch")' \
      <<<"$policies" >/dev/null; then
      echo "Unexpected factory environment branch policies; review manually." >&2
      exit 1
    fi
    if [[ "$(jq '[.[].branch_policies[]] | length' <<<"$policies")" == 0 ]]; then
      gh api --method POST "$api/environments/factory/deployment-branch-policies" \
        -f name=main -f type=branch --silent
    fi
    echo "Before adding environment secrets, independently verify this branch policy is enforced on your plan."
    echo "Copilot workflow approval must remain enabled; verify it separately."
    ;;
  public)
    if [[ "$(gh api "$api" --jq .private)" != false ]]; then
      echo "This phase requires the owner to have made the repository public." >&2
      exit 1
    fi
    gh api --method PUT "$api/interaction-limits" \
      -f limit=collaborators_only -f expiry=six_months --silent
    printf '%s\n' '{"security_and_analysis":{"secret_scanning":{"status":"enabled"},"secret_scanning_push_protection":{"status":"enabled"}}}' |
      gh api --method PATCH "$api" --input - --silent
    gh api --method PUT "$api/vulnerability-alerts" --silent
    gh api --method PUT "$api/private-vulnerability-reporting" --silent
    gh api --method PATCH "$api/code-scanning/default-setup" -f state=configured --silent
    echo "Interaction limits expire after six months and need renewal."
    ;;
  rules)
    GITHUB_REPOSITORY="$repo" bash "$(dirname "$0")/verify.sh" issuer
    if [[ "$(gh api "$api" --jq .private)" != false ]]; then
      echo "Verify ruleset availability before applying on a private repository." >&2
      exit 1
    fi
    actions_id="$(gh api apps/github-actions --jq .id)"
    ruleset="$(gh api --paginate "$api/rulesets" --jq '.[] | select(.name == "factory-main") | .id')"
    if [[ "$ruleset" == *$'\n'* ]]; then
      echo "Multiple factory-main rulesets exist; resolve the ambiguity manually." >&2
      exit 1
    fi
    current=null
    if [[ -n "$ruleset" ]]; then
      current="$(gh api "$api/rulesets/$ruleset")"
      jq -e 'type == "object"' <<<"$current" >/dev/null
    fi
    payload="$(python3 "$(dirname "$0")/ruleset.py" build "$actions_id" "$FACTORY_CHECKS_APP_ID" <<<"$current")"
    if [[ -n "$ruleset" ]]; then
      printf '%s\n' "$payload" | gh api --method PUT "$api/rulesets/$ruleset" --input - --silent
    else
      printf '%s\n' "$payload" | gh api --method POST "$api/rulesets" --input - --silent
    fi
    echo "Rules installed; verify the issuers and check behavior independently before enabling any merger."
    ;;
  auto-merge)
    if [[ "$(gh api "$api" --jq .private)" != false ]]; then
      echo "Auto-merge is reserved for the public repository after the safety gates pass." >&2
      exit 1
    fi
    gh api --method PATCH "$api" -F allow_auto_merge=true --silent
    echo "Auto-merge is available; individual PRs still require the protected factory workflow."
    ;;
esac
