import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
if __name__ == "__main__":
    sys.path.insert(0, str(ROOT))
from tests.factory_fixtures import REPO

APPLY = ROOT / "scripts/repo-settings/apply.sh"
VERIFY = ROOT / "scripts/repo-settings/verify.sh"
UPDATE = ROOT / "scripts/repo-settings/update_owner_issue.sh"
CANONICAL_ID = "1492411414"

FAKE_GH = r"""#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
payload = sys.stdin.read() if "--input" in args else ""
with open(os.environ["MOCK_LOG"], "a") as log:
    log.write(json.dumps({"args": args, "payload": payload}) + "\n")
if args == ["repo", "view", "--json", "nameWithOwner", "--jq", ".nameWithOwner"]:
    print(os.environ["MOCK_REPO"])
    sys.exit(0)
mode = os.environ.get("MOCK_MODE", "")
method = args[args.index("--method") + 1] if "--method" in args else "GET"
endpoint = next((arg for arg in args if arg.startswith("repos/") or arg.startswith("apps/")), "")
if method != "GET":
    sys.exit(0)
if endpoint.endswith("/actions/permissions"):
    print("selected")
elif endpoint.endswith("/actions/secrets"):
    print("0")
elif endpoint.endswith("/environments"):
    print("factory")
elif endpoint.endswith(("/environments/factory", "/environments/factory-assign",
                        "/environments/factory-write", "/environments/factory-checks")):
    print(json.dumps({"name": endpoint.split("/")[-1], "deployment_branch_policy": {
        "custom_branch_policies": True, "protected_branches": False}}))
elif endpoint.endswith("/deployment-branch-policies"):
    policies = [{"name": "*" if mode == "broad" else "main", "type": "branch"}]
    pages = [{"branch_policies": policies}]
    if mode == "extra-tag" and os.environ["MOCK_ENVIRONMENT"] in endpoint.split("/"):
        pages.append({"branch_policies": [{"name": "main", "type": "tag"}]})
    print(json.dumps(pages))
elif endpoint == "repos/" + os.environ["MOCK_REPO"]:
    print("true" if mode == "private" else "false")
elif endpoint == "apps/github-actions":
    print("15368")
elif endpoint.endswith("/environments/factory-write/variables/FACTORY_APP_ID"):
    print("200")
elif endpoint.endswith("/environments/factory-checks/variables/FACTORY_CHECKS_APP_ID"):
    print(os.environ.get("MOCK_CHECKS_ID", "100"))
elif endpoint.endswith("/rulesets"):
    if "rules" in mode:
        print("123")
elif endpoint.endswith("/rulesets/123"):
    print(os.environ["MOCK_RULESET"])
elif endpoint.endswith("/7/comments?per_page=100"):
    print(os.environ.get("MOCK_COMMENTS", "[[]]"))
else:
    raise SystemExit("unexpected fake API request: " + endpoint)
"""


class RepoSettingsTests(unittest.TestCase):
    def run_apply(self, phase, mode="", script=APPLY, **overrides):
        with tempfile.TemporaryDirectory(dir=ROOT) as directory:
            path = Path(directory)
            fake = path / "gh"
            fake.write_text(FAKE_GH)
            fake.chmod(0o755)
            log = path / "calls.jsonl"
            env = os.environ | {
                "PATH": f"{path}:{os.environ['PATH']}",
                "MOCK_LOG": str(log),
                "MOCK_MODE": mode,
                "MOCK_REPO": overrides.get("GITHUB_REPOSITORY") or REPO,
                "GITHUB_REPOSITORY": REPO,
            } | overrides
            result = subprocess.run(
                ["bash", str(script), phase], env=env, text=True, capture_output=True
            )
            calls = [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []
            return result, calls

    def test_prepare_preserves_action_policy_and_existing_main_environment(self):
        result, calls = self.run_apply("prepare")
        self.assertEqual(result.returncode, 0, result.stderr)
        permission_write = next(
            call for call in calls
            if f"repos/{REPO}/actions/permissions" in call["args"]
            and "PUT" in call["args"]
        )
        self.assertIn("allowed_actions=selected", permission_write["args"])
        self.assertFalse(any("POST" in call["args"] for call in calls))

    def test_prepare_rejects_an_existing_broad_environment(self):
        result, _ = self.run_apply("prepare", "broad")
        self.assertNotEqual(result.returncode, 0)

    def test_public_phase_refuses_private_repo(self):
        result, calls = self.run_apply("public", "private")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any("PUT" in call["args"] or "PATCH" in call["args"] for call in calls))

    def test_public_phase_uses_six_month_interaction_limit(self):
        result, calls = self.run_apply("public")
        self.assertEqual(result.returncode, 0, result.stderr)
        interaction = next(call for call in calls if f"repos/{REPO}/interaction-limits" in call["args"])
        self.assertIn("limit=collaborators_only", interaction["args"])
        self.assertIn("expiry=six_months", interaction["args"])

    def test_local_settings_use_checkout_repository(self):
        for script, phase in ((APPLY, "public"), (VERIFY, "environments")):
            with self.subTest(script=script.name):
                result, calls = self.run_apply(phase, script=script, GITHUB_REPOSITORY="")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(len([c for c in calls if c["args"][:2] == ["repo", "view"]]), 1)
                endpoints = [a for c in calls for a in c["args"] if a.startswith("repos/")]
                self.assertTrue(endpoints)
                self.assertTrue(all(a == f"repos/{REPO}" or a.startswith(f"repos/{REPO}/") for a in endpoints))

    def test_rules_pin_apps_and_never_grant_bypass(self):
        result, calls = self.run_apply(
            "rules", FACTORY_APP_ID="200", FACTORY_CHECKS_APP_ID="100"
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        write = next(call for call in calls if "POST" in call["args"])
        payload = json.loads(write["payload"])
        self.assertEqual(payload["bypass_actors"], [])
        status_rule = next(rule for rule in payload["rules"] if rule["type"] == "required_status_checks")
        self.assertTrue(status_rule["parameters"]["strict_required_status_checks_policy"])
        checks = status_rule["parameters"]["required_status_checks"]
        self.assertEqual({check["context"]: check["integration_id"] for check in checks}, {
            "ci-core": 15368, "ci-ios": 15368,
            "factory/plan-scope": 100, "factory/privacy": 100,
            "factory/invariants": 100, "factory/review": 100,
        })

    def test_rules_reject_shared_actions_issuer(self):
        result, calls = self.run_apply(
            "rules", FACTORY_CHECKS_APP_ID="15368", MOCK_CHECKS_ID="15368"
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any("POST" in call["args"] or "PUT" in call["args"] for call in calls))

    def test_rules_refuse_missing_wrong_or_merge_issuer(self):
        for script in (APPLY, VERIFY):
            for checks_id, configured_id in (("", "100"), ("101", "100"), ("200", "200")):
                with self.subTest(script=script, checks_id=checks_id):
                    result, calls = self.run_apply("rules", script=script, FACTORY_APP_ID="200",
                                                   FACTORY_CHECKS_APP_ID=checks_id,
                                                   MOCK_CHECKS_ID=configured_id)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertFalse(any(any("/rulesets" in arg for arg in call["args"])
                                         for call in calls))

    def test_rules_update_existing_ruleset(self):
        original = {
            "name": "factory-main", "target": "branch", "enforcement": "active",
            "conditions": {"ref_name": {"include": ["refs/heads/main"], "exclude": []}},
            "bypass_actors": [], "rules": [
                {"type": "pull_request", "parameters": {"required_approving_review_count": 1}},
                {"type": "required_status_checks", "parameters": {"required_status_checks": [
                    {"context": "custom-check", "integration_id": 101},
                    {"context": "factory/privacy", "integration_id": 15368},
                ]}},
            ],
        }
        def run(script, rules):
            return self.run_apply("rules", "existing-rules", script, FACTORY_CHECKS_APP_ID="100",
                                  MOCK_RULESET=json.dumps(rules))
        self.assertNotEqual(run(VERIFY, original)[0].returncode, 0)
        result, calls = run(APPLY, original)
        self.assertEqual(result.returncode, 0, result.stderr)
        write = next(call for call in calls if "PUT" in call["args"])
        self.assertIn(f"repos/{REPO}/rulesets/123", write["args"])
        installed = json.loads(write["payload"])
        rules = installed["rules"]
        self.assertIn(original["rules"][0], rules)
        checks = next(rule for rule in rules if rule["type"] == "required_status_checks")
        self.assertTrue(checks["parameters"]["strict_required_status_checks_policy"])
        sources = checks["parameters"]["required_status_checks"]
        self.assertEqual(len(sources), 7)
        self.assertIn({"context": "custom-check", "integration_id": 101}, sources)
        self.assertIn({"context": "factory/privacy", "integration_id": 100}, sources)
        self.assertEqual(run(VERIFY, installed)[0].returncode, 0)
        review = next(check for check in sources if check["context"] == "factory/review")
        review["integration_id"] = 15368
        self.assertNotEqual(run(VERIFY, installed)[0].returncode, 0)
        review["integration_id"] = 100
        installed["bypass_actors"] = [{"actor_type": "Integration", "actor_id": 100}]
        self.assertNotEqual(run(VERIFY, installed)[0].returncode, 0)

    def test_verify_environment_rejects_wildcard(self):
        self.assertEqual(self.run_apply("environments", script=VERIFY)[0].returncode, 0)
        self.assertNotEqual(self.run_apply("environments", "broad", VERIFY)[0].returncode, 0)

    def test_verify_rejects_extra_tag_in_write_and_checks_environments(self):
        for name in ("factory-write", "factory-checks"):
            with self.subTest(environment=name):
                result, calls = self.run_apply("environments", "extra-tag", VERIFY, MOCK_ENVIRONMENT=name)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"repos/{REPO}/environments/{name}/deployment-branch-policies",
                              calls[-1]["args"])

    def test_issue_update_only_writes_one_owned_marked_comment_on_main(self):
        def run(comments, **env):
            return self.run_apply("", script=UPDATE, MOCK_COMMENTS=json.dumps(comments), **({
                "GITHUB_REF": "refs/heads/main", "GITHUB_REPOSITORY_ID": CANONICAL_ID,
            } | env))
        for env in ({"GITHUB_REF": "refs/heads/feature"}, {"GITHUB_REPOSITORY_ID": "42"},
                    {"GITHUB_REPOSITORY_ID": ""}, {"GITHUB_REPOSITORY": "example/.."}):
            with self.subTest(env=env):
                result, calls = run([[]], **env)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(calls, [])
        result, calls = run([[]])
        self.assertEqual(result.returncode, 0, result.stderr)
        post = next(call for call in calls if "POST" in call["args"])
        self.assertIn(f"repos/{REPO}/issues/7/comments", post["args"])
        body = next(arg.removeprefix("body=") for arg in post["args"] if arg.startswith("body="))
        owned = {"id": 123, "body": body, "user": {"id": 41898282, "login": "github-actions[bot]"}}
        other = owned | {"user": {"id": 456, "login": "someone-else"}}
        result, calls = run([[other], [owned]])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(calls), 1)
        result, calls = run([[other], [owned | {"body": body.split("\n")[0] + "\nold"}]])
        self.assertEqual(result.returncode, 0, result.stderr)
        patch = next(call for call in calls if "PATCH" in call["args"])
        self.assertIn(f"repos/{REPO}/issues/comments/123", patch["args"])
        stale = owned | {"body": body.split("\n")[0] + "\nold"}
        for pages, success in (([[]], True), ([[other], [stale]], True), ([[stale], [stale]], False)):
            result, calls = self.run_apply("--dry-run", script=UPDATE, GITHUB_REF="refs/heads/main",
                                           GITHUB_REPOSITORY=REPO, GITHUB_REPOSITORY_ID=CANONICAL_ID,
                                           MOCK_COMMENTS=json.dumps(pages))
            self.assertEqual(result.returncode == 0, success)
            self.assertEqual([call["args"] for call in calls], [
                ["api", "--paginate", "--slurp", f"repos/{REPO}/issues/7/comments?per_page=100"]])

    def test_auto_merge_refuses_private_repo(self):
        result, calls = self.run_apply("auto-merge", "private")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any("PATCH" in call["args"] for call in calls))


if __name__ == "__main__":
    unittest.main()
