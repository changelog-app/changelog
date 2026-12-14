import unittest
from datetime import datetime, timedelta, timezone
from unittest.mock import patch

from scripts.factory import autonomy as gate, health_cards


class AutonomyTests(unittest.TestCase):
    repo = "example/factory"
    now = datetime(2026, 12, 14, tzinfo=timezone.utc)

    def setUp(self):
        self.store = {79: [], 84: [], 147: []}
        self.enterContext(patch.object(gate, "comments", side_effect=lambda r, n, *a: self.store[n][:]))
        self.enterContext(patch.object(gate, "post", side_effect=self.post))

    def post(self, repo, n, body):
        self.store[n].append(dict(body=body, created_at=self.now.isoformat(), id=len(self.store[n]) + 1))

    def wake(self, n, event, resumed=False):
        return gate.drill(self.repo, self.now, str(n), event, resumed=resumed)

    def test_skip_only_one_event_then_measure_completed_reconciliation(self):
        observe = self.enterContext(patch.object(gate, "observed", return_value=True))
        self.assertEqual(self.wake(10, "issues"), "")
        self.assertEqual(self.wake(11, "schedule"), "armed")
        self.assertEqual(self.wake(12, "schedule"), "")
        self.assertEqual(self.wake(13, "issue_comment"), "skipped")
        self.assertEqual(self.wake(14, "workflow_run"), "")
        self.assertEqual(self.wake(14, "workflow_run", True), "")
        self.assertFalse(gate.drill_result(self.repo, self.now, self.store[84])[0])
        self.now += timedelta(minutes=30)
        self.assertEqual(self.wake(15, "schedule", True), "automatic")
        passed, result = gate.drill_result(self.repo, self.now, self.store[84])
        self.assertTrue(passed)
        self.assertIn("1800s", result)
        self.assertEqual(observe.call_count, 3)
        observe.return_value = False
        self.assertFalse(gate.drill_result(self.repo, self.now, self.store[84])[0])
        self.assertEqual(self.wake(16, "issues"), "")
        self.now += timedelta(days=7)
        self.assertEqual(self.wake(17, "schedule"), "armed")

    def test_skip_receipt_requires_controller_skip_not_just_a_matching_run_id(self):
        stamp = self.now.isoformat()
        run = dict(id=14, head_branch="main", head_repository={"full_name": self.repo}, run_attempt=1,
                   event="issues", path=".github/workflows/factory-controller.yml")
        jobs = {"total_count": 2, "jobs": [{"name": "wake", "conclusion": "skipped"},
                {"name": "signal", "steps": [{"name": "Observe missed-wake signal", "conclusion": "success",
                                               "started_at": stamp, "completed_at": stamp}]}]}
        with patch.object(gate, "api", side_effect=[run, jobs, run, jobs, run | {"event": "workflow_dispatch"}]):
            self.assertTrue(gate.observed(self.repo, "skipped", "14", self.now))
            jobs["jobs"][0]["conclusion"] = "success"
            self.assertFalse(gate.observed(self.repo, "skipped", "14", self.now))
            self.assertFalse(gate.observed(self.repo, "skipped", "14", self.now))

    def test_manual_restart_and_late_cron_fail(self):
        for event, result in (("schedule", "automatic"), ("workflow_dispatch", "manual")):
            with self.subTest(event=event):
                self.store[84].clear()
                self.wake(1, "schedule")
                self.wake(2, "pull_request")
                self.now += timedelta(minutes=30, seconds=1)
                self.assertEqual(self.wake(3, event, resumed=event == "schedule"), result)
                self.assertFalse(gate.drill_result(self.repo, self.now, self.store[84])[0])
                self.assertEqual(self.wake(4, "schedule"), "")

    def test_week_boundary_keeps_recent_proof_until_next_drill_misses_deadline(self):
        self.enterContext(patch.object(gate, "observed", return_value=True))
        self.now += timedelta(days=6, hours=23)
        self.wake(1, "schedule")
        self.wake(2, "issues")
        self.now += timedelta(minutes=10)
        self.wake(3, "schedule", True)
        self.now += timedelta(hours=1)
        self.wake(4, "schedule")
        self.wake(5, "issues")
        self.assertTrue(gate.drill_result(self.repo, self.now, self.store[84])[0])
        self.now += timedelta(minutes=30, seconds=1)
        ok, why = gate.drill_result(self.repo, self.now, self.store[84])
        self.assertFalse(ok)
        self.assertIn("no recovery within 30 minutes", why)

    def test_invalid_or_duplicate_receipt_never_suppresses_wake(self):
        self.wake(1, "schedule")
        self.store[84] *= 2
        self.assertEqual(self.wake(2, "issues"), "")
        with self.assertRaises(ValueError):
            gate.drill_result(self.repo, self.now, self.store[84])

    def test_unconfirmed_skip_does_not_drop_the_event(self):
        self.wake(1, "schedule")
        with patch.object(gate, "post", side_effect=RuntimeError) as write:
            self.assertEqual(self.wake(2, "issues"), "")
            write.assert_called_once()

    def test_pass_requires_all_three_observations_and_alert_only_on_fail(self):
        notify = self.enterContext(patch.object(health_cards, "autonomy_failure"))
        for days, drill, count in ((False, True, 0), (True, False, 0), (True, True, None), (True, True, 1)):
            gate.publish(self.repo, self.now, self.store[84][:], days, "daily", drill, "weekly", count)
            self.assertIn("FAIL", self.store[84][-1]["body"])
        self.assertEqual(notify.call_count, 4)
        for _ in range(2):
            gate.publish(self.repo, self.now, self.store[84][:], True, "daily", True, "weekly", 0)
        self.assertEqual(notify.call_count, 4)
        self.assertEqual(sum("PASS" in c["body"] for c in self.store[84]), 1)
        self.assertEqual(self.store[84], self.store[147])

    def test_incomplete_history_publishes_unknown_without_copying_api_errors(self):
        self.enterContext(patch("scripts.factory.retro.live_status"))
        self.enterContext(patch("scripts.factory.retro.controls", return_value=True))
        self.enterContext(patch("scripts.factory.canary_evidence.daily_results", return_value=(True, "3 daily merges")))
        self.enterContext(patch.object(gate, "drill_result", return_value=(True, "900s")))
        self.enterContext(patch("scripts.factory.metrics.recent_interventions", side_effect=ValueError("API detail")))
        notify = self.enterContext(patch.object(health_cards, "autonomy_failure"))
        gate.report(self.repo, self.now)
        body = self.store[84][0]["body"]
        self.assertIn("FAIL", body)
        self.assertIn("72 hours: unknown", body)
        self.assertNotIn("API detail", body)
        self.assertEqual(self.store[84], self.store[147])
        notify.assert_called_once_with(self.repo, 0)

    def test_one_decisions_card_per_failure_episode(self):
        inbox = dict(user={"id": gate.BOT_ID}, state="open", title="Decisions", labels=[], number=79,
                     body="<!-- factory-decisions-inbox:v1 -->")
        source = f"repos/{self.repo}/issues/79"
        card = {"user": {"id": gate.BOT_ID}, "issue_url": f"https://api.github.com/{source}"}
        with patch.object(health_cards, "api", side_effect=lambda path, **kw: inbox if path == source
                          else self.store[79]), patch.object(health_cards, "write_json",
                          side_effect=lambda path, method, data: self.store[79].append(card | data)):
            for last_pass in (0, 0, 99):
                health_cards.autonomy_failure(self.repo, last_pass)
        self.assertEqual(len(self.store[79]), 2)
