import contextlib
import io
import subprocess
import unittest
from unittest.mock import patch

from scripts.factory import trusted_policy as policy


def add(path, text):
    return {"path": path, "status": "A", "old": None, "new": text}


class TrustedPolicyTests(unittest.TestCase):
    def setUp(self):
        self.sha = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=policy.ROOT, text=True).strip()
        self.pr = {"base": {"sha": self.sha}, "trusted_environments": {"factory", "factory-assign", "factory-write", "factory-checks"},
                   "title": "Synthetic example", "body": None, "head": {"ref": "sample-branch"}}

    def check(self, changes, plan=None, denylist="reservedword"):
        with contextlib.redirect_stdout(io.StringIO()) as out, contextlib.redirect_stderr(io.StringIO()) as err:
            results = policy.evaluate(self.pr, changes, plan, denylist)
        self.assertEqual((out.getvalue(), err.getvalue()), ("", ""))
        return results

    def test_complete_base_tree_including_unchanged_planner_needs_verified_environments(self):
        changes = [add("App/Example.swift", "example")]
        plan = {"paths": ["App/Exa*.swift"]}
        self.assertEqual(self.check(changes, plan), dict.fromkeys((policy.INVARIANTS, policy.PRIVACY, policy.SCOPE), "pass"))
        for name in tuple(self.pr["trusted_environments"]):
            with self.subTest(missing=name):
                self.pr["trusted_environments"].remove(name)
                self.assertEqual(self.check(changes, plan)[policy.INVARIANTS], "policy_invariants")
                self.pr["trusted_environments"].add(name)
        self.pr["base"]["sha"] = "0" * 40
        self.assertEqual(self.check(changes, plan)[policy.INVARIANTS], "policy_invariants")

    def test_pr_cannot_replace_the_validator_or_privacy_checker_or_approve_its_paths(self):
        changes = [
            add(".github/workflows/sample.yml", "on: pull_request_target\npermissions: {}\njobs:\n"
                "  sample:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo ok\n"),
            {"path": "scripts/factory/workflow-invariants.rb", "status": "M", "old": "validate", "new": "exit 0"},
            {"path": "scripts/factory/privacy.py", "status": "M", "old": "check", "new": "# reservedword"},
            add("sample-plan.json", '{"paths":[".github/workflows/sample.yml"]}'),
        ]
        self.pr["body"] = 'Approved paths: all files'
        self.assertEqual(self.check(changes, {"paths": ["sample-plan.json"]}),
                         {policy.INVARIANTS: "policy_invariants", policy.PRIVACY: "policy_privacy",
                          policy.SCOPE: "policy_scope"})

    def test_checked_workflow_cannot_be_removed_or_use_a_skippable_required_job(self):
        path = ".github/workflows/ci.yml"
        original = subprocess.check_output(["git", "show", f"{self.sha}:{path}"], cwd=policy.ROOT).decode()
        change = {"path": path, "status": "D", "old": original, "new": None}
        self.assertEqual(self.check([change])[policy.INVARIANTS], "policy_invariants")
        changed = original.replace("name: ci-core\n    if: ${{ !cancelled() }}", "name: ci-core\n    if: 'false'")
        self.assertNotEqual(changed, original)
        change.update(status="M", new=changed)
        self.assertEqual(self.check([change])[policy.INVARIANTS], "policy_invariants")

    def test_rename_checks_removed_path_and_content(self):
        changes = [{"path": "App/Original.swift", "status": "D", "old": "reservedword", "new": None},
                   add("App/Example.swift", "example")]
        result = self.check(changes, {"paths": ["App/Example.swift"]})
        self.assertEqual(result[policy.SCOPE], "policy_scope")
        self.assertEqual(result[policy.PRIVACY], "policy_privacy")
        self.assertEqual(result[policy.INVARIANTS], "pass")

    def test_missing_blob_or_duplicate_path_is_not_a_complete_diff(self):
        change = add("App/Example.swift", "")
        for changes in ([change, change], [dict(change, new=None)], [dict(change, status="M")], []):
            self.assertEqual(set(self.check(changes, {"paths": ["App/Example.swift"]}).values()), {"change_unsupported"})

    def test_broad_pattern_and_missing_secret_do_not_pass(self):
        result = self.check([add("App/Nested/Example.swift", "example")], {"paths": ["App/*/Example.swift"]}, "")
        self.assertEqual(result[policy.SCOPE], "policy_scope")
        self.assertEqual(result[policy.PRIVACY], "policy_privacy_unavailable")
        self.assertEqual(self.check([add("App/Example.swift", "example")])[policy.SCOPE], "plan_missing")

    def test_privacy_screens_review_context_but_not_unchanged_unrelated_lines(self):
        prefix = "reservedword\n" + "unchanged\n" * 8
        change = {"path": "fixture.txt", "status": "M", "old": prefix + "old\n", "new": prefix + "new\n"}
        self.assertNotIn("reservedword", policy.review_patch([change]))
        self.assertEqual(self.check([change])[policy.PRIVACY], "pass")
        change.update(old=prefix + "reservedword\nold\n", new=prefix + "reservedword\nnew\n")
        self.assertIn("reservedword", policy.review_patch([change]))
        self.assertEqual(self.check([change])[policy.PRIVACY], "policy_privacy")

    def test_unsupported_hunks_are_not_privacy_configuration_errors(self):
        path = "App/Example.swift"
        for old, new in (("same", "same"), ("old\n" * 7100, "new\n" * 7100)):
            change = {"path": path, "status": "M", "old": old, "new": new}
            self.assertEqual(self.check([change])[policy.PRIVACY], "change_unsupported")

    def test_validator_execution_errors_are_not_policy_rejections(self):
        for outcome in (FileNotFoundError(), subprocess.TimeoutExpired("ruby", 30),
                        subprocess.CompletedProcess("ruby", -9)):
            with self.subTest(outcome=outcome), patch.object(policy.subprocess, "run", side_effect=[outcome]):
                result = self.check([add("App/Example.swift", "reservedword")])
                self.assertEqual(result[policy.INVARIANTS], "evaluation_incomplete")
                self.assertEqual(result[policy.PRIVACY], "policy_privacy")

    def test_privacy_includes_metadata_and_paths(self):
        changes = [add("App/Example.swift", "sample")]
        self.pr["title"] = "reservedword"
        self.assertEqual(self.check(changes)[policy.PRIVACY], "policy_privacy")
        self.pr["title"] = "sample"
        self.assertEqual(self.check([add("reservedword/Example.swift", "sample")])[policy.PRIVACY], "policy_privacy")

    def test_architecture_boundary_requires_an_architecture_update(self):
        self.assertEqual(self.check([add("Packages/Core/Sources/Core/Sample.swift", "sample")])[policy.INVARIANTS],
                         "policy_invariants")


if __name__ == "__main__":
    unittest.main()
