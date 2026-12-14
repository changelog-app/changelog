import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
VERIFY = ROOT / "scripts/repo-settings/verify.sh"
RULESET = ROOT / "scripts/repo-settings/ruleset.py"
CHECKS = [{"context": context, "integration_id": 15368} for context in ("ci-core", "ci-ios")]


def policy():
    return {
        "name": "factory-main", "target": "branch", "enforcement": "active",
        "conditions": {"ref_name": {"include": ["refs/heads/main"], "exclude": []}},
        "bypass_actors": [], "rules": [
            {"type": name} for name in ("deletion", "non_fast_forward", "pull_request", "merge_queue")
        ] + [{"type": "required_status_checks", "parameters": {
            "strict_required_status_checks_policy": False, "required_status_checks": CHECKS,
        }}],
    }


class RepoSettingsTests(unittest.TestCase):
    def matches(self, rules):
        return subprocess.run(["python3", RULESET, "15368"], input=json.dumps(rules),
                              text=True, capture_output=True).returncode == 0

    def test_expected_queue_policy(self):
        self.assertTrue(self.matches(policy()))

    def test_queue_policy_drift(self):
        for field, value in (
            ("strict_required_status_checks_policy", True),
            ("required_status_checks", CHECKS[:1]),
            ("required_status_checks", CHECKS + [{"context": "factory/privacy", "integration_id": 100}]),
            ("required_status_checks", [CHECKS[0], CHECKS[1] | {"integration_id": -1}]),
        ):
            rules = policy()
            rules["rules"][-1]["parameters"][field] = value
            self.assertFalse(self.matches(rules))
        self.assertFalse(self.matches(policy() | {"bypass_actors": [{"actor_type": "Integration"}]}))
        rules = policy()
        rules["rules"].pop(3)
        self.assertFalse(self.matches(rules))

    def test_main_only_branch_policies_and_distinct_issuer(self):
        fake_gh = """#!/bin/sh
case "$*" in
  *"/deployment-branch-policies"*) echo "$POLICIES";;
  *"/variables/FACTORY_APP_ID"*) echo 200;;
  *"/variables/FACTORY_CHECKS_APP_ID"*) echo 100;;
  *"api repos/example/repo/environments/"*)
    printf '{"name":"%s","deployment_branch_policy":{"custom_branch_policies":true,"protected_branches":false}}' "${2##*/}";;
  *) exit 1;;
esac
"""
        with tempfile.TemporaryDirectory() as directory:
            gh = Path(directory) / "gh"
            gh.write_text(fake_gh)
            gh.chmod(0o755)
            env = os.environ | {"PATH": f"{directory}:{os.environ['PATH']}", "GITHUB_REPOSITORY": "example/repo"}

            def verify(mode, **extra):
                return subprocess.run(["bash", VERIFY, mode], env=env | extra,
                                      capture_output=True).returncode == 0

            main = {"name": "main", "type": "branch"}
            for pages, expected in (([[main]], True), ([[main | {"name": "*"}]], False),
                                    ([[main], [main | {"type": "tag"}]], False)):
                self.assertEqual(verify("environments", POLICIES=json.dumps(
                    [{"branch_policies": rows} for rows in pages])), expected)
            for issuer in ("", "101", "200", "100"):
                self.assertEqual(verify("issuer", FACTORY_CHECKS_APP_ID=issuer), issuer == "100")
