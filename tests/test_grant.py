import datetime as dt
import importlib.util
import json
import pathlib
import unittest

from tests.factory_fixtures import REPO


PATH = pathlib.Path(__file__).resolve().parents[1] / "scripts/factory/grant.py"
SPEC = importlib.util.spec_from_file_location("factory_grant", PATH)
grant = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(grant)


class GrantTests(unittest.TestCase):
    def setUp(self):
        created = "2026-01-01T00:00:00Z"
        payload = {"id": "plan-123", "issue": 123, "paths": ["App/Feed*.swift"]}
        self.args = {
            "repo": REPO,
            "issue_ids": [123],
            "changes": [("M", "App/FeedView.swift")],
            "plan": {
                "user": {"login": "planner[bot]"}, "created_at": created, "updated_at": created,
                "issue_url": f"https://api.github.com/repos/{REPO}/issues/123",
                "body": "<!-- factory-grant:v1\n" + json.dumps(payload) + "\n-->",
            },
            "approval": {
                "user": {"login": "owner"}, "created_at": created, "updated_at": created,
                "issue_url": f"https://api.github.com/repos/{REPO}/issues/123",
                "body": "/approve plan-123",
            },
            "owner": "owner",
            "planner": "planner[bot]",
            "labels": [],
            "now": dt.datetime(2026, 1, 2, tzinfo=dt.timezone.utc),
            "prior_uses": 0,
        }

    def test_exact_issue_author_and_paths_are_eligible(self):
        self.assertTrue(grant.evaluate(**self.args))

    def test_edited_or_expired_approval_and_consumed_grant_fail(self):
        self.args["approval"]["updated_at"] = "2026-01-02T00:00:00Z"
        self.assertFalse(grant.evaluate(**self.args))
        self.args["approval"]["updated_at"] = self.args["approval"]["created_at"]
        self.args["now"] = dt.datetime(2026, 1, 8, tzinfo=dt.timezone.utc)
        self.assertFalse(grant.evaluate(**self.args))
        self.args["now"] = dt.datetime(2026, 1, 2, tzinfo=dt.timezone.utc)
        for value in (1, None, False):
            self.args["prior_uses"] = value
            self.assertFalse(grant.evaluate(**self.args))

    def test_out_of_scope_rename_source_and_halt_fail(self):
        self.args["changes"] = [("D", "App/Settings.swift"), ("A", "App/FeedView.swift")]
        self.assertFalse(grant.evaluate(**self.args))
        self.args["changes"] = [("M", "App/FeedView.swift")]
        self.args["labels"] = ["factory:halt"]
        self.assertFalse(grant.evaluate(**self.args))

    def test_wildcards_never_cross_directories_and_broad_patterns_fail(self):
        self.args["changes"] = [("M", "App/FeedNested/View.swift")]
        self.assertFalse(grant.evaluate(**self.args))
        for pattern in ("**", "App/*", "../App/Feed.swift"):
            payload = {"id": "plan-123", "issue": 123, "paths": [pattern]}
            self.args["plan"]["body"] = "<!-- factory-grant:v1\n" + json.dumps(payload) + "\n-->"
            self.args["changes"] = [("M", "App/FeedView.swift")]
            self.assertFalse(grant.evaluate(**self.args))

    def test_multiple_issues_or_non_owner_approval_fail(self):
        self.args["issue_ids"] = [123, 456]
        self.assertFalse(grant.evaluate(**self.args))
        self.args["issue_ids"] = [123]
        self.args["approval"]["user"]["login"] = "other"
        self.assertFalse(grant.evaluate(**self.args))

    def test_brief_and_approval_must_be_unedited_and_belong_to_issue(self):
        self.args["plan"]["updated_at"] = "2026-01-02T00:00:00Z"
        self.assertFalse(grant.evaluate(**self.args))
        self.args["plan"]["updated_at"] = self.args["plan"]["created_at"]
        self.args["approval"]["issue_url"] = f"https://api.github.com/repos/{REPO}/issues/456"
        self.assertFalse(grant.evaluate(**self.args))

    def test_duplicate_grant_fields_are_rejected(self):
        self.args["plan"]["body"] = (
            '<!-- factory-grant:v1\n{"id":"wrong","id":"plan-123",'
            '"issue":123,"paths":["App/Feed*.swift"]}\n-->'
        )
        self.assertFalse(grant.evaluate(**self.args))

    def test_malformed_timestamps_fail_closed(self):
        self.args["plan"]["created_at"] = None
        self.args["plan"]["updated_at"] = None
        self.assertFalse(grant.evaluate(**self.args))


if __name__ == "__main__":
    unittest.main()
