from datetime import timedelta
import unittest
from unittest.mock import patch

from scripts.factory import queue_metrics as metrics


REPO = "example/synthetic"
START = "2026-01-01T00:00:00Z"
OPENED = metrics.timestamp(START)
MERGED = metrics.timestamp("2026-01-01T01:00:00Z")
SHA = "a" * 40
CONTEXTS = {"ci-core": {10}, "ci-ios": {10}}


def check(identifier, name, complete, *, start=START, conclusion="success", app=10):
    return {"id": identifier, "name": name, "started_at": start, "completed_at": complete,
            "conclusion": conclusion, "app": {"id": app}}


class QueueMetricsTests(unittest.TestCase):
    def test_green_requires_trusted_concurrent_success_on_final_head(self):
        checks = [
            check(1, "ci-core", "2026-01-01T00:10:00Z"),
            check(2, "ci-core", "2026-01-01T00:25:00Z", start="2026-01-01T00:20:00Z", conclusion="failure"),
            check(3, "ci-ios", "2026-01-01T00:30:00Z"),
            check(4, "ci-core", "2026-01-01T00:31:00Z", app=99),
            check(5, "ci-core", "2026-01-01T00:40:00Z", start="2026-01-01T00:35:00Z"),
        ]
        self.assertIsNone(metrics.first_green(checks[:-1], CONTEXTS, OPENED, MERGED))
        self.assertEqual(metrics.first_green(checks, CONTEXTS, OPENED, MERGED),
                         metrics.timestamp("2026-01-01T00:40:00Z"))

    def test_rechecks_count_superseded_heads_and_only_premerge_attempts(self):
        pull = {"number": 7, "head": {"ref": "copilot/synthetic", "repo": {"full_name": REPO}}}
        first = {"id": 1, "head_sha": "b" * 40, "created_at": START, "run_attempt": 1,
                 "head_repository": {"full_name": REPO}, "pull_requests": [{"number": 7}]}
        second = first | {"id": 2, "head_sha": SHA, "run_attempt": 3, "pull_requests": []}
        unrelated = first | {"id": 3, "pull_requests": [{"number": 8}]}
        with (patch.object(metrics, "items", side_effect=[[first, second, unrelated], [first]]),
              patch.object(metrics, "api", side_effect=[
                  {"run_started_at": "2026-01-01T00:30:00Z"}, {"run_started_at": "2026-01-01T02:00:00Z"}])):
            self.assertEqual(metrics.rechecks(f"repos/{REPO}", pull, OPENED, MERGED), 2)

    def test_cohort_outputs_numeric_p95_and_missing_sample_counts(self):
        pull = {"number": 7, "merged_at": MERGED.isoformat(), "created_at": START,
                "user": {"id": metrics.COPILOT_ID}, "assignees": [],
                "head": {"sha": SHA, "ref": "copilot/synthetic", "repo": {"full_name": REPO}}}
        current_rules = [{"type": "required_status_checks", "parameters": {"required_status_checks": [
            {"context": context, "integration_id": 10} for context in CONTEXTS]}}]
        cohort = [pull | {"number": number} for number in range(1, 21)]
        delays = [MERGED - timedelta(minutes=minute) for minute in range(1, 21)]
        with (patch.object(metrics, "api", side_effect=[current_rules, cohort]),
              patch.object(metrics, "items", return_value=[]) as checks,
              patch.object(metrics, "rechecks", side_effect=[None] + [2] * 19),
              patch.object(metrics, "first_green", side_effect=delays)):
            result = metrics.collect(REPO, OPENED, MERGED + timedelta(days=1))
        checks.assert_called_with(f"repos/{REPO}/commits/{SHA}/check-runs?filter=all&per_page=100", "check_runs")
        self.assertEqual(result, {"merged_prs": 20, "rechecks_per_merge": 2, "recheck_samples": 19,
                                  "green_to_merge_p95_min": 19, "green_to_merge_samples": 20})

    def test_empty_cohort_is_unknown(self):
        with patch.object(metrics, "api", return_value=[]):
            result = metrics.collect(REPO, OPENED, MERGED)
        self.assertIsNone(result["rechecks_per_merge"])
        self.assertIsNone(result["green_to_merge_p95_min"])

    def test_unavailable_pr_does_not_skip_later_prs_or_publish_partial_cohort(self):
        pull = {"number": 7, "merged_at": MERGED.isoformat(), "created_at": START,
                "user": {"id": metrics.COPILOT_ID}, "head": {}}
        with patch.object(metrics, "api", side_effect=[[], [pull, pull | {"number": 9, "head": {"sha": SHA}}]]), \
                patch.object(metrics, "rechecks", side_effect=[RuntimeError(), None]) as rechecks:
            with self.assertRaises(metrics.IncompleteSweep) as result:
                metrics.collect(REPO, OPENED, MERGED + timedelta(days=1))
            self.assertEqual(result.exception.items, {"7"})
            self.assertEqual(rechecks.call_count, 2)
