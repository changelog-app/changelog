import unittest
from unittest.mock import patch
from datetime import datetime, timezone

from scripts.factory import metrics


class MetricsTests(unittest.TestCase):
    def test_dispatch_count_never_turns_incomplete_or_ambiguous_evidence_into_zero(self):
        now = datetime(2026, 12, 14, tzinfo=timezone.utc)
        user = {"event": "workflow_dispatch", "path": ".github/workflows/factory-controller.yml",
                "id": 40, "actor": {"type": "User", "id": 10}}
        bot = user | {"id": 41, "actor": {"type": "Bot", "id": metrics.BOT_ID}}
        for total, runs, expected in [(2, [user, bot], 1), (2, [bot], None), (1001, [], None),
                                      (1, [bot | {"actor": {"type": "Bot", "id": 9}}], None), (0, [], 0)]:
            with self.subTest(total=total), patch.object(metrics, "api", return_value={"total_count": total,
                                                                                       "workflow_runs": runs}) as get:
                self.assertEqual(metrics.recent_human_dispatches("example/project", now), expected)
                self.assertIn("2026-12-11T00%3A00%3A00Z..2026-12-13T23%3A59%3A59Z", get.call_args.args[0])
