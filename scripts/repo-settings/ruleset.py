"""Verify factory-main. Never write settings or require PR-only checks on merge groups."""

import json
import sys


def verify(current, actions_id):
    if not (
        actions_id > 0
        and current["name"] == "factory-main"
        and current["target"] == "branch"
        and current["enforcement"] == "active"
        and current["conditions"] == {"ref_name": {"include": ["refs/heads/main"], "exclude": []}}
        and current["bypass_actors"] == []
    ):
        raise ValueError("Expected active main-only rules without bypass actors")
    rules = {rule["type"]: rule for rule in current["rules"]}
    if len(rules) != len(current["rules"]) or not {
        "deletion", "non_fast_forward", "pull_request", "merge_queue", "required_status_checks"
    } <= rules.keys():
        raise ValueError("Missing or ambiguous branch protections")
    policy = rules["required_status_checks"]["parameters"]
    checks = sorted((row["context"], row["integration_id"]) for row in policy["required_status_checks"])
    if (checks != [("ci-core", actions_id), ("ci-ios", actions_id)]
            or policy["strict_required_status_checks_policy"] is not False
            or policy.get("do_not_enforce_on_create", False) is not False):
        raise ValueError("Expected non-strict, Actions-issued ci-core and ci-ios checks")


if __name__ == "__main__":
    try:
        verify(json.load(sys.stdin), int(sys.argv[1]))
    except (ValueError, KeyError, TypeError, IndexError) as error:
        sys.exit(f"Cannot validate ruleset: {error}")
