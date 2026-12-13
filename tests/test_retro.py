import json
import os
import unittest
from datetime import datetime, timezone
from unittest.mock import patch

from scripts.factory import dashboard_guard, factory_status, guardrail_report, retro, status_signals
from tests.factory_fixtures import REPO


class ReportTests(unittest.TestCase):
    def test_only_source_bound_stalls_in_completed_week_and_no_duplicate_digest(self):
        now = datetime(2026, 12, 14, tzinfo=timezone.utc)
        base = f"https://api.github.com/repos/{REPO}/issues/"
        comments, calls = [], []
        def stall(n, stamp):
            return dict(body=guardrail_report.STALL + f"\n@fixture #{n} stopped after two red CI rounds. Please review the failed checks.",
                        user={"id": retro.BOT_ID}, issue_url=base + str(n), created_at=stamp, updated_at=stamp)
        notice = stall(23, "2026-12-10T10:00:00Z")
        def get(path, **kwargs):
            if "/issues/comments?" in path:
                return [notice, notice, notice | {"issue_url": base + "24"}, notice | {"user": {"id": 12}},
                        stall(26, "2026-12-14T01:00:00Z"), stall(27, "2026-12-07T00:00:00Z") | {"updated_at": "edited"}]
            return comments
        def post(path, method, data):
            calls.append(data["body"])
            comments.append(data | {"user": {"id": retro.BOT_ID}, "issue_url": base + "147"})
        with patch.dict(os.environ, ASSIGNMENT_EXPIRY="2027-01-11"), patch.object(retro, "api", side_effect=get), \
                patch.object(retro, "controls", return_value=True) as controls, \
                patch.object(guardrail_report, "merged_changes", return_value=[]), patch.object(retro, "write_json", side_effect=post):
            retro.digest(REPO, 147, now, None, dry_run=True)
            controls.return_value = False
            retro.digest(REPO, 147, now, None)
            self.assertEqual(calls, [])
            controls.return_value = True
            for _ in range(2):
                retro.digest(REPO, 147, now, None)
        self.assertEqual(len(calls), 1)
        self.assertIn("Stopped after two red CI rounds: #23.", calls[0])
        self.assertIn("factory-digest:v1 2026-W50", calls[0])

    def test_status_checks_mode_and_live_admission_reasons(self):
        head, base = "a" * 40, "b" * 40
        item = {"number": 2, "head": {"sha": head}, "base": {"sha": base}, "labels": [], "draft": True,
                "auto_merge": None, "updated_at": "2026-12-12T00:00:00Z"}
        reason = "2:trusted_failed_privacy:"
        for reasons, verified, expected in (({reason + head + ":" + base}, True, "Draft; Failed: factory/privacy"),
                                           ({reason + head + ":" + head}, True, "Draft"),
                                           ({"2:queue_failed:" + head}, True, "Draft; Merge-group checks failed on this head"),
                                           ({"2:queue_failed:" + base}, True, "Draft"),
                                           ({"2:checks_failed:" + head + ":" + base}, True, "Draft; Required CI failed"),
                                           (set(), False, "Draft; Cannot verify trusted checks")):
            row = factory_status.row(item, True, reasons, verified)
            self.assertEqual(row[3], expected)
        rules = [{"type": "required_status_checks", "parameters": {"required_status_checks": [
            {"context": "ci-core"}, {"context": "ci-ios"}]}}]
        self.assertEqual(status_signals.setup(rules), status_signals.CI)
        self.assertEqual(status_signals.setup([]), status_signals.CHECK_SETUP)

    def test_denylist_guard_checks_decoded_strings_and_tokens(self):
        self.assertTrue(dashboard_guard.safe('{"cards":[]}', "fixture-denied"))
        self.assertFalse(dashboard_guard.safe(r'{"title":"fixture\u0020denied"}', "fixture-denied"))
        self.assertFalse(dashboard_guard.safe(json.dumps("ghp_" + "Z" * 30), "fixture-denied"))
        with self.assertRaises(ValueError):
            dashboard_guard.safe("{}", "")
