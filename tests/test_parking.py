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
                 patch.object(parking, "run") as run:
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

    def test_repair_parked_pr_unparks_itself_once_green_and_clean(self):
        # #296, #291: parked 02:01Z/02:04Z, unparked by hand at 03:08Z. Coordinator 2026-12-16: no owner in the loop.
        repo, head = "org/repo", "a" * 40
        item = {"number": 9, "pull_request": {}, "labels": [{"name": "factory:parked"}]}
        event = {"event": "labeled", "id": 40, "actor": {"id": watchdog.BOT_ID}, "created_at": ago(2),
                 "label": {"name": "factory:parked"}}
        notice = {"user": {"id": watchdog.BOT_ID}, "created_at": ago(2), "updated_at": ago(2),
                  "body": f"Parked: two repair requests did not fix this PR.\n\n<!-- factory-repair:parked:v1:{'b' * 40} -->"}
        pr = {"state": "open", "draft": False, "base": {"ref": "main"}, "mergeable_state": "clean", "mergeable": True,
              "head": {"sha": head, "repo": {"full_name": repo}}, "labels": item["labels"]}
        owner = event | {"actor": {"id": 17}}
        nudges = [{"user": {"id": 17}, "created_at": ago(1), "updated_at": ago(1),
                   "body": f"@copilot x\n\n<!-- factory-watchdog:conflict:v1:{head}:{k * 40} -->"} for k in "cde"]
        same = notice | {"body": f"Parked: two repair requests did not fix this PR.\n\n<!-- factory-repair:parked:v1:{head} -->"}
        draft = pr | {"draft": True, "mergeable_state": "blocked"}
        for events, comments, live, unpark, green in (
            ([event], [notice], pr, True, False),  # "clean" alone suffices.
            ([event], [notice], draft, True, True),  # #296 11:35-11:44Z: green draft, REST not "clean" yet.
            ([event], [notice], draft | {"mergeable_state": "unstable"}, True, True),
            ([event], [notice], draft | {"mergeable": None}, False, True),  # Mergeability still computing.
            ([event], [notice], draft, False, False),  # Blocked by red or pending CI.
            ([event], [same], pr, False, False),  # #301: parked on this green head (merge group failed); wait for a push.
            ([event], [notice | {"body": notice["body"].replace(".\n\n", ". Owner review needed.\n\n")}], pr, True, False),
            ([event], [notice], pr | {"mergeable_state": "blocked"}, False, False),
            ([event], [notice], pr | {"mergeable_state": "dirty"}, True, False),  # #291: parked 03:16Z while only DIRTY.
            ([event], [notice, *nudges[:2]], pr | {"mergeable_state": "dirty"}, True, False),
            ([event], [notice, *nudges], pr | {"mergeable_state": "dirty"}, False, False),  # Conflict budget spent.
            ([event], [notice, *(c | {"body": c["body"].replace(head, "f" * 40)} for c in nudges)],
             pr | {"mergeable_state": "dirty"}, True, False),  # #328: spent on older heads; Copilot resolved those.
            ([event], [notice], pr | {"draft": True}, True, False),  # #296: Copilot PRs are drafts until admission.
            ([event], [notice], pr | {"labels": item["labels"] + [{"name": "factory:halt"}]}, False, False),
            ([event, owner | {"created_at": ago(1), "id": 41}], [notice], pr, False, False),  # Owner re-parked: stays.
            ([event], [notice | {"updated_at": ago(1)}], pr, False, False),
            ([event], [], pr, False, False),
        ):
            with self.subTest(events=len(events), live=live, notice=comments), \
                 patch.object(parking, "api", side_effect=[events, comments, live]), \
                 patch.object(parking.diagnose, "failures", return_value=[]), \
                 patch.object(parking.diagnose, "green", return_value=green), \
                 patch.object(parking, "run") as run, patch.object(parking, "write_json") as write:
                self.assertEqual(parking.resume_pr(repo, item), "unparked" if unpark else None)
                if unpark:
                    run.assert_called_once_with("api", "--method", "DELETE", "repos/org/repo/issues/9/labels/factory%3Aparked")
                    why = ("only conflicts with `main`; conflict repair applies" if live["mergeable_state"] == "dirty"
                           else "is green and clean")
                    self.assertEqual(write.call_args.args[2]["body"],
                                     f"Unparked: head {head} {why}.\n\n<!-- factory-repair:unparked:v1:{head} -->")
                else:
                    run.assert_not_called()
                    write.assert_not_called()
        self.assertIsNone(parking.resume_pr(repo, {"number": 3, "labels": item["labels"]}))  # Issue parks: parking.resume.

    def test_red_pre_311_park_gets_one_diagnosis_then_unparks_for_its_fix_round(self):
        # #296, #300, #301: parked before #311; the diagnose path never reached them (coordinator 2026-12-16).
        from scripts.factory import diagnose
        repo, head = "org/repo", "a" * 40
        item = {"number": 9, "pull_request": {}, "labels": [{"name": "factory:parked"}]}
        event = {"event": "labeled", "id": 40, "actor": {"id": watchdog.BOT_ID}, "created_at": ago(2),
                 "label": {"name": "factory:parked"}}
        bot = {"user": {"id": watchdog.BOT_ID}, "created_at": ago(2), "updated_at": ago(2),
               "html_url": "https://github.com/org/repo/pull/9#issuecomment-5"}
        notice = bot | {"body": "Parked: two repair requests did not fix this PR. Owner review needed.\n\n"
                                f"<!-- factory-repair:parked:v1:{head} -->"}
        asked = bot | {"body": diagnose.REQUEST.format(head), "created_at": ago(1), "updated_at": ago(1)}
        ready = bot | {"body": f"Factory diagnosis (v1) {head}\n\nRoot cause:\n\n- x\n\nFix:\n\n- App/A.swift:1: y\n\n"
                               "Check:\n\n- z\n"}
        fixed = {"user": {"id": 17}, "created_at": ago(1), "updated_at": ago(1),
                 "body": f"@copilot go\n\n<!-- factory-diagnose-fix:v1:{head} -->"}
        pr = {"state": "open", "draft": True, "base": {"ref": "main"}, "mergeable_state": "blocked",
              "head": {"sha": head, "repo": {"full_name": repo}}, "labels": item["labels"]}  # Draft, like #296.
        for comments, red, result, unparked, writes in (
            ([notice], [("ci-ios", [])], "diagnosing", False, 2),  # Request marker + dispatch; stays parked.
            ([notice], [], None, False, 0),  # Not red (still running): wait.
            ([notice, asked], [("ci-ios", [])], None, False, 0),  # One diagnosis per PR.
            ([notice, asked, ready], [("ci-ios", [])], "unparked", True, 1),
            ([notice, asked, ready, fixed], [("ci-ios", [])], None, False, 0),  # Its round is spent: final.
        ):
            with self.subTest(comments=len(comments), red=bool(red)), \
                 patch.object(parking, "api", side_effect=[[event], comments, pr]), \
                 patch.object(parking.diagnose, "failures", return_value=red), \
                 patch.object(parking, "run") as run, patch.object(parking, "write_json") as write, \
                 patch.dict("os.environ", FACTORY_OWNER_LOGIN="lead"):
                self.assertEqual(parking.resume_pr(repo, item), result)
                self.assertEqual(run.called, unparked)
                self.assertEqual(write.call_count, writes)
                if result == "diagnosing":
                    self.assertEqual(write.call_args_list[0].args[2]["body"], diagnose.REQUEST.format(head))
                    self.assertTrue(write.call_args_list[1].args[0].endswith("/factory-diagnose.lock.yml/dispatches"))
                if unparked:
                    self.assertIn("has a factory diagnosis; one fix round", write.call_args.args[2]["body"])
