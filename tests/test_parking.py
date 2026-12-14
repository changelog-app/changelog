from datetime import datetime, timedelta, timezone
import unittest
from unittest.mock import patch

from scripts.factory import parking, watchdog


NOW = datetime(2026, 12, 11, 12, tzinfo=timezone.utc)


def ago(hours):
    return (NOW - timedelta(hours=hours)).isoformat()


class ParkingTests(unittest.TestCase):
    def test_daily_check_requires_live_completed_dependency(self):
        repo = "org/repo"
        issue = {"number": 4, "state": "open", "updated_at": ago(1), "user": {"login": "owner"},
                 "labels": [{"name": "factory:parked"}]}
        event = {"event": "labeled", "id": 33, "actor": {"id": watchdog.COPILOT_ID},
                 "created_at": ago(1), "label": issue["labels"][0]}
        notice = {"user": event["actor"], "created_at": ago(1), "updated_at": ago(1),
                  "body": "Parked: Waiting for storage.\nResume when: issue #7 is completed.\n"
                          "<!-- factory-parked:v1:33 -->"}
        completed = {"state": "closed", "state_reason": "completed", "number": 7,
                     "repository_url": "https://api.github.com/repos/org/repo"}
        halted = issue | {"labels": issue["labels"] + [{"name": "factory:halt"}]}
        for dependency, live, remove in (
            (completed, issue, True), (completed, halted, False),
            (completed | {"state_reason": "not_planned"}, issue, False),
            (completed | {"state": "open"}, issue, False),
            (completed | {"pull_request": {}}, issue, False),
            (completed | {"repository_url": "https://api.github.com/repos/org/elsewhere"}, issue, False),
        ):
            with self.subTest(dependency=dependency, live=live), \
                 patch.object(parking, "api", side_effect=[[notice], [event], dependency, live]) as api, \
                 patch.object(parking, "run") as run, patch.object(parking, "metric"):
                parking.resume(repo, issue, {"owner"})
                self.assertEqual(api.call_args_list[2].args, ("repos/org/repo/issues/7",))
                if remove:
                    run.assert_called_once_with("api", "--method", "DELETE", "repos/org/repo/issues/4/labels/factory%3Aparked")
                else:
                    run.assert_not_called()

    def test_decision_condition_requires_one_current_trusted_notice(self):
        event = {"event": "labeled", "id": 33, "actor": {"id": watchdog.BOT_ID},
                 "created_at": ago(1), "label": {"name": "factory:parked"}}
        notice = {"user": event["actor"], "created_at": ago(1), "updated_at": ago(1),
                  "body": "Parked: Waiting for a decision.\nResume when: the owner answers plan comment 42.\n"
                          "<!-- factory-parked:v1:33 -->"}
        with patch.object(parking, "api", return_value=[event]):
            self.assertTrue(parking.decision_matches("org/repo", 4, [notice], 42))
            self.assertTrue(parking.decision_matches("org/repo", 4, [notice], 42, event_id=33))
            self.assertFalse(parking.decision_matches("org/repo", 4, [notice], 42, event_id=32))
            self.assertFalse(parking.decision_matches("org/repo", 4, [notice], 43))
            for notices in ([], [notice, notice], [notice | {"user": {"id": 123}}], [notice | {"user": None}],
                            [notice | {"created_at": ago(2), "updated_at": ago(2)}],
                            [notice | {"updated_at": ago(0)}],
                            [notice | {"body": notice["body"].replace(":33", ":32")}],
                            [notice | {"body": notice["body"].replace("comment 42", "comment 42 or 43")}]):
                with self.subTest(notices=notices):
                    self.assertFalse(parking.decision_matches("org/repo", 4, notices, 42))
