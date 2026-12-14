import os
import unittest
from datetime import datetime, timezone
from unittest.mock import patch

from scripts.factory import factory_status, guardrail_report, retro, status_signals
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
                        stall(26, "2026-12-14T01:00:00Z"), stall(27, "2026-12-07T00:00:00Z") | {"updated_at": "edited"},
                        stall(28, "2026-12-10T00:00:00Z") | {"issue_url": "https://api.github.com/repos/other/repo/issues/28"}]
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

    def test_status_replay_reuses_verified_daily_evidence_and_respects_late_halt(self):
        body = factory_status.MARKER + "\nlegacy header"
        now = datetime(2026, 12, 14, tzinfo=timezone.utc)
        item = {"number": 2, "labels": [], "assignees": [], "user": {"id": 29, "login": "fixture"},
                "updated_at": "2026-12-13T04:05:06Z", "title": "Never copy raw issue text"}
        def patch_issue(path, method, data):
            nonlocal body
            self.assertEqual((path, method), (f"repos/{REPO}/issues/147", "PATCH"))
            body = data["body"]
        def read(path, **kwargs):
            if "/issues?" in path:
                return [item]
            return []
        with patch.dict(os.environ, FACTORY_ALLOWED_AUTHORS='["fixture"]', FACTORY_CONTROLS_ISSUE=""), \
                patch.object(retro, "live_status", side_effect=lambda _: body), patch.object(retro, "api", side_effect=read), \
                patch.object(retro, "controls", return_value=True) as controls, \
                patch.object(guardrail_report, "merged_changes", return_value=[(3, "workflow configuration")]) as history, \
                patch.object(retro.health_cards, "publish"), patch.object(retro, "digest"), \
                patch.object(retro, "write_json", side_effect=patch_issue) as publish:
            for _ in range(2):
                retro.report(REPO, now)
            self.assertEqual(publish.call_count, 1)
            self.assertEqual(history.call_count, 1)
            self.assertNotIn(item["title"], body)
            item["labels"] = [{"name": "factory:halt"}]
            controls.side_effect = [True, False]
            retro.report(REPO, now)
            self.assertEqual(publish.call_count, 1)

    def test_guardrail_categories_cover_control_plane_paths_only(self):
        self.assertEqual(guardrail_report.categories([".github/workflows/ci.yml", "App/View.swift"]), "workflow configuration")
        self.assertEqual(guardrail_report.categories(["Packages/Core/Tests/CoreTests/X.swift", "docs/ARCHITECTURE.md"]), "")
        self.assertEqual(guardrail_report.categories(["scripts/factory/repair.py", "tests/test_x.py", "CODEOWNERS"]),
                         "factory policy code, guardrail tests, repository guardrail configuration")
        self.assertEqual(guardrail_report.categories(["tests/test_assignment_isolation.py"]),
                         "assignment-secret isolation or its reviewed job allowlist")

    def test_status_checks_mode_and_live_admission_reasons(self):
        head, base = "a" * 40, "b" * 40
        item = {"number": 2, "head": {"sha": head}, "base": {"sha": base}, "labels": [], "draft": True,
                "auto_merge": None, "updated_at": "2026-12-12T00:00:00Z"}
        for reasons, verified, expected in (({"2:checks_waiting:" + head + ":" + base}, True, "Draft; Waiting for required CI"),
                                           ({"2:checks_failed:" + head + ":" + head}, True, "Draft"),
                                           ({"2:queue_failed:" + head}, True, "Draft; Merge-group checks failed on this head"),
                                           ({"2:queue_failed:" + base}, True, "Draft"),
                                           ({"2:checks_failed:" + head + ":" + base}, True, "Draft; Required CI failed"),
                                           (set(), False, "Draft; Cannot verify admission")):
            row = factory_status.row(item, True, reasons, verified)
            self.assertEqual(row[3], expected)
        rules = [{"type": "required_status_checks", "parameters": {"required_status_checks": [
            {"context": "ci-core"}, {"context": "ci-ios"}]}}]
        self.assertEqual(status_signals.setup(rules), status_signals.CI)
        self.assertEqual(status_signals.setup([]), status_signals.CHECK_SETUP)
