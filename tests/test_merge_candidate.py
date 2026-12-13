import json
import os
import subprocess
import sys
import unittest
from copy import deepcopy
from datetime import datetime, timedelta, timezone
from unittest.mock import mock_open, patch

from scripts.factory import merge_candidate as election
from scripts.factory import watchdog as wd


REPO = "org/repo"
BASE = "a" * 40
NOW = datetime(2026, 12, 12, 12, tzinfo=timezone.utc)


class ElectionTests(unittest.TestCase):
    def setUp(self):
        self.pulls = {}
        self.nominations = {}
        self.behind = {}
        self.status = {}
        self.report = None
        self.comments = []
        self.main = BASE
        patch.object(wd, "api", side_effect=self.api).start()
        patch.object(wd, "write_json", side_effect=self.write).start()
        patch.object(election, "checks", side_effect=lambda _, n: self.status[n]).start()
        self.addCleanup(patch.stopall)

    def add(self, n, *, armed=False, behind=True, **extra):
        head = f"{n:040x}"
        self.pulls[n] = {
            "number": n, "state": "open", "draft": False,
            "created_at": (NOW + timedelta(minutes=n)).isoformat(),
            "head": {"sha": head, "ref": f"feat/change-{n}", "repo": {"full_name": REPO}},
            "base": {"sha": self.main, "ref": "main"}, "labels": [],
            "user": {"id": 1, "login": "owner", "type": "User"},
            "mergeable": True, "mergeable_state": "behind" if behind else "blocked",
            "auto_merge": {"merge_method": "merge"} if armed else None,
        } | extra
        self.behind[head] = behind
        self.status[str(n)] = False, 0
        self.nominations[str(n)] = head
        return self.pulls[n]

    def api(self, path, *, paginate=False):
        sub = path.removeprefix(f"repos/{REPO}/")
        if sub == "git/ref/heads/main":
            return {"object": {"sha": self.main}}
        if sub == "issues?state=open&per_page=100" and paginate:
            return [self.report] if self.report else []
        if sub == "issues/99/comments?per_page=100" and paginate:
            return self.comments
        if sub == "pulls?state=open&base=main&per_page=100" and paginate:
            return [deepcopy(p) for p in self.pulls.values() if p["state"] == "open" and p["base"]["ref"] == "main"]
        if sub.startswith("pulls/"):
            return deepcopy(self.pulls[int(sub.split("/")[1])])
        if sub.startswith(f"compare/{self.main}..."):
            return {"behind_by": int(self.behind[sub.split("...")[1]])}
        self.fail(f"unexpected GET {sub}")

    def write(self, path, method, data):
        if path.startswith(f"repos/{REPO}/issues/comments/"):
            self.assertEqual(method, "PATCH")
            [comment] = [c for c in self.comments if str(c["id"]) == path.split("/")[-1]]
            comment.update(data)
            return json.dumps(comment)
        self.assertEqual(method, "POST")
        if path == f"repos/{REPO}/issues":
            self.assertIsNone(self.report)
            self.report = data | {"number": 99, "user": {"id": wd.BOT_ID}}
            self.assertEqual(wd.report_state(data["body"]), {})
            return json.dumps(self.report)
        self.assertEqual(path, f"repos/{REPO}/issues/99/comments")
        self.comments.append(data | {"user": {"id": wd.BOT_ID}, "id": len(self.comments) + 1})
        return json.dumps(self.comments[-1])

    def tick(self, minutes=0, event=None, *, commit=True):
        result = election.elect(REPO, {"owner"}, self.nominations, "workflow_run" if event else "schedule",
                                event or {}, NOW + timedelta(minutes=minutes))
        if commit and "record" in result:
            self.assertTrue(election.record(REPO, json.loads(result.pop("record"))))
        return result

    def event(self, pr=None):
        return {"action": "completed", "workflow_run": {
            "name": "CI", "status": "completed", "head_repository": {"full_name": REPO},
            "event": "pull_request" if pr else "push", "head_sha": self.pulls[pr]["head"]["sha"] if pr else BASE,
            "head_branch": self.pulls[pr]["head"]["ref"] if pr else "main",
            "pull_requests": [{"number": pr}] if pr else [], "conclusion": "failure",
        }}

    def test_main_elects_oldest_once_then_pr_wake_leaves_in_flight_alone(self):
        self.add(9, armed=True)
        pr = self.add(3, armed=True)
        result = self.tick(event=self.event())
        self.assertEqual(result, {"candidate": "3", "head": pr["head"]["sha"], "base": BASE,
                                  "update": "true", "valid": "true"})
        self.assertEqual(self.tick(event=self.event(9)), result | {"update": "false"})
        self.assertEqual(len(self.comments), 1)

    def test_tick_49070740240_elects_oldest_behind_green_head_and_updates_once(self):
        self.main = "2339684".ljust(40, "0")
        for n in (131, 129):
            self.add(n)
            self.status[str(n)] = False, 4
        self.main = "0e62616".ljust(40, "0")
        head = self.nominations["129"]
        result = self.tick()
        self.assertEqual(result, dict(candidate="129", head=head, base=self.main, update="true", valid="true"))
        with patch.object(wd, "run") as request, patch.object(wd, "metric"):
            wd.update_behind(REPO, {"owner"}, result["candidate"], head, result["base"])
            request.assert_called_once_with("api", "--method", "PUT", f"repos/{REPO}/pulls/129/update-branch",
                                            "-f", f"expected_head_sha={head}")
        self.assertEqual(self.tick(), result | {"update": "false"})

        updated = "b" * 40
        self.pulls[129]["head"]["sha"] = self.nominations["129"] = updated
        self.pulls[129]["base"]["sha"] = self.main
        self.pulls[129]["mergeable_state"] = "clean"
        self.behind[updated] = False
        self.assertEqual(self.tick(), result | {"head": updated, "update": "false"})

    def test_armed_current_head_takes_initial_slot_then_stays_until_departure(self):
        self.add(1)
        self.add(5, behind=False)  # Up to date, but not previously armed.
        self.add(6, behind=False, armed=True)
        self.assertEqual(self.tick()["candidate"], "6")
        self.add(2, behind=False, armed=True)
        self.assertEqual(self.tick(event=self.event(2))["candidate"], "6")
        self.pulls[6]["labels"] = [{"name": "factory:halt"}]
        self.assertEqual(self.tick()["candidate"], "2")

    def test_armed_behind_precedes_older_unarmed_nominees(self):
        self.add(1, behind=False)
        self.add(5, armed=True)
        self.add(4, armed=True)
        self.assertEqual(self.tick()["candidate"], "4")

    def test_red_rotates_to_triaged_dependabot_then_merge_hands_off_same_tick(self):
        bot = {"id": wd.DEPENDABOT_ID, "login": "dependabot[bot]", "type": "Bot"}
        self.add(1, user=bot)
        self.add(4, user=bot, labels=[{"name": "factory:dependabot-ready"}])
        self.add(3)
        self.assertEqual(self.tick()["candidate"], "3")
        self.status["3"] = True, 2
        self.assertEqual(self.tick(event=self.event(3))["candidate"], "4")
        self.status["3"] = False, 3
        self.pulls[4]["state"] = "closed"
        del self.nominations["4"]
        result = self.tick(event=self.event(4))
        self.assertEqual((result["candidate"], result["update"]), ("3", "false"))

    def test_timeout_measures_head_or_check_progress_not_repeated_wakes(self):
        self.add(4)
        self.assertEqual(self.tick()["update"], "true")
        self.status["4"] = False, 1
        self.assertEqual(self.tick(55)["candidate"], "4")
        self.assertEqual(self.tick(114)["candidate"], "4")
        self.assertEqual(self.tick(115), election.NONE | {"valid": "true"})
        self.assertEqual(self.tick(116), election.NONE | {"valid": "true"})
        self.add(5)
        self.assertEqual(self.tick(117)["candidate"], "5")
        self.pulls[5]["state"] = "closed"
        result = self.tick(180)
        self.assertEqual((result["candidate"], result["update"]), ("4", "false"))

    def test_new_head_after_update_keeps_slot_and_progress_timer(self):
        self.add(2)
        self.tick()
        self.add(1, armed=True, behind=False)
        self.pulls[2]["head"]["sha"] = self.nominations["2"] = "b" * 40
        self.pulls[2]["mergeable_state"] = "blocked"
        self.behind["b" * 40] = False
        result = self.tick(65)
        self.assertEqual((result["candidate"], result["update"]), ("2", "false"))
        self.assertEqual(self.tick(115)["candidate"], "2")

    def test_base_advance_starts_new_progress_window_and_allows_one_new_update(self):
        self.add(4)
        self.tick()
        self.add(1)
        self.main = "c" * 40
        result = self.tick(65)
        self.assertEqual((result["candidate"], result["update"]), ("4", "true"))
        self.assertEqual(self.tick(124)["update"], "false")
        self.assertEqual(self.tick(125)["candidate"], "1")

    def test_stale_pr_run_with_no_associated_pulls_wakes_live_queue(self):
        self.add(3)
        event = self.event(3)
        event["workflow_run"].update(head_sha="e" * 40, pull_requests=[])
        self.assertEqual(self.tick(event=event)["candidate"], "3")

    def test_foreign_stale_or_non_ci_events_leave_no_journal_or_disarm_signal(self):
        self.add(3)
        for pr, changes in (
            (None, {"head_branch": "feat/not-main"}), (None, {"head_sha": "f" * 40}),
            (3, {"head_repository": {"full_name": "fork/repo"}}),
            (3, {"name": "Other workflow"}), (3, {"status": "in_progress"}),
        ):
            with self.subTest(changes=changes):
                event = self.event(pr)
                event["workflow_run"].update(changes)
                self.assertEqual(self.tick(event=event), election.NONE)
                self.assertIsNone(self.report)

    def test_stops_and_non_nominees_cannot_enter_election(self):
        self.add(1, draft=True)
        self.add(2, labels=[{"name": "factory:parked"}])
        self.add(3)["head"]["repo"]["full_name"] = "fork/repo"
        self.add(4, user={"id": 17, "login": "stranger"})
        self.add(5)
        del self.nominations["5"]
        self.assertEqual(self.tick(), election.NONE | {"valid": "true"})
        self.assertIsNone(self.report)

    def test_trusted_tick_wakes_live_lane_independent_of_caller_event(self):
        self.add(1)
        for name in ("workflow_run", "issues", "issue_comment", "pull_request", "schedule", "workflow_dispatch"):
            with self.subTest(name=name):
                result = election.elect(REPO, {"owner"}, self.nominations, name, {}, NOW, tick=True)
                self.assertEqual(result["candidate"], "1")

    def test_failed_nominee_skipped_without_evicting_unverified_incumbent(self):
        self.add(1)
        self.add(2)
        del self.status["1"]
        skipped = wd.Skipped()
        result = election.elect(REPO, {"owner"}, self.nominations, "schedule", {}, NOW, skipped=skipped)
        self.assertEqual(result["candidate"], "2")
        self.assertEqual(skipped.items, {"1"})
        self.assertEqual(skipped.reasons, {"1:merge_error"})
        self.tick()
        del self.status["2"]
        self.assertEqual(self.tick(), election.NONE)
        self.assertEqual(election.elect(REPO, {"owner"}, {}, "schedule", {}, NOW, prepare_skipped=["2"]), election.NONE)

    def test_main_head_or_eligibility_race_blocks_output(self):
        self.add(1)
        with patch.object(election, "main_sha", side_effect=[BASE, "f" * 40]):
            self.assertEqual(self.tick(), election.NONE)
        self.nominations["1"] = "d" * 40
        self.assertEqual(self.tick(), election.NONE)
        self.nominations["1"] = self.pulls[1]["head"]["sha"]
        with patch.object(election, "checks", side_effect=lambda *_: (self.pulls[1].update(draft=True), 0)):
            self.assertEqual(self.tick(), election.NONE)
        self.assertIsNone(self.report)

    def test_moving_nominee_cannot_block_verified_candidate_or_evict_unverified_incumbent(self):
        moving = self.add(1, armed=True)
        self.add(2)
        moving["head"]["sha"] = "e" * 40
        self.assertEqual(self.tick()["candidate"], "2")
        moving["head"]["sha"] = self.nominations["1"]
        self.pulls[2]["head"]["sha"] = "b" * 40
        before = deepcopy(self.comments)
        self.assertEqual(self.tick(), election.NONE)
        self.assertEqual(self.comments, before)

    def test_lost_receipt_response_suppresses_retry_and_ignores_forged_comment(self):
        self.add(1)
        proposal = json.loads(self.tick(commit=False)["record"])

        def lose_response(path, method, data):
            output = self.write(path, method, data)
            if path.endswith("/comments"):
                raise wd.GitHubOperationError("HTTP status unavailable")
            return output

        with patch.object(wd, "write_json", side_effect=lose_response), self.assertRaises(wd.GitHubOperationError):
            election.record(REPO, proposal)
        self.comments.append({"id": 100, "user": {"id": 17}, "body": election.MARKER + "invalid"})
        self.assertFalse(election.record(REPO, proposal))
        self.assertEqual(self.tick()["update"], "false")
        self.assertEqual(len(self.comments), 2)

    def test_failed_disarm_leaves_prior_candidate_and_reservations_intact(self):
        self.add(1, armed=True)
        self.add(2)
        self.tick()
        original = deepcopy(self.comments)
        self.status["1"] = True, 2
        proposed = self.tick(commit=False)
        self.assertEqual(proposed["candidate"], "2")
        self.assertEqual(self.comments, original)
        self.assertEqual(election.journal(REPO)[1]["candidate"], "1")
        self.assertEqual(self.tick(5, commit=False)["update"], "true")
        with patch.object(election, "main_sha", side_effect=wd.GitHubOperationError("HTTP 403")), \
                self.assertRaises(wd.GitHubOperationError):
            election.record(REPO, json.loads(proposed["record"]))
        self.assertEqual(self.comments, original)

    def test_stale_record_after_arm_writes_nothing(self):
        self.add(1)
        proposal = json.loads(self.tick(commit=False)["record"])
        self.main = "f" * 40
        self.assertFalse(election.record(REPO, proposal))
        self.main = BASE
        self.pulls[1]["state"] = "closed"
        self.assertFalse(election.record(REPO, proposal))
        self.assertIsNone(self.report)

    def test_duplicate_bot_journals_fail_closed(self):
        self.add(1)
        self.tick()
        self.comments.append(deepcopy(self.comments[0]) | {"id": 100})
        with self.assertRaisesRegex(ValueError, "ambiguous candidate journal"):
            self.tick()

    def test_release_removes_only_current_unsubmitted_reservation(self):
        first = self.add(1)["head"]["sha"]
        second = self.add(2)["head"]["sha"]
        self.tick()
        self.status["1"] = True, 0
        with patch.dict(os.environ, GITHUB_RUN_ID="81", GITHUB_RUN_ATTEMPT="1"):
            self.assertEqual(self.tick()["update"], "true")
            original = deepcopy(self.comments)
            election.release(REPO, "1", first, BASE)
            election.release(REPO, "2", second, "f" * 40)
            with patch.dict(os.environ, GITHUB_RUN_ID="80"):
                election.release(REPO, "2", second, BASE)
            self.assertEqual(self.comments, original)
            election.release(REPO, "2", second, BASE)
            self.assertEqual(election.journal(REPO)[1]["reserved"], {"1": first})
            self.assertEqual(self.tick()["update"], "true")

    def test_cli_emits_proposal_then_records_once_and_accepts_release(self):
        head = self.add(1)["head"]["sha"]
        env = dict(GH_REPO=REPO, NOMINEES=json.dumps(self.nominations), GITHUB_EVENT_NAME="workflow_dispatch",
                   FACTORY_ALLOWED_AUTHORS='["owner"]', GITHUB_OUTPUT="outputs")
        with patch.dict(os.environ, env), patch.object(sys, "argv", ["merge_candidate"]), \
                patch("builtins.open", mock_open()) as output:
            election.main()
            text = "".join(call.args[0] for call in output().write.call_args_list)
            fields = dict(line.split("=", 1) for line in text.splitlines())
            proposal = fields.pop("record")
            self.assertEqual(fields, dict(candidate="1", head=head, base=BASE, update="true", valid="true"))
        self.assertIsNone(self.report)
        with patch.dict(os.environ, GH_REPO=REPO, QUEUE_RECORD=proposal, GITHUB_OUTPUT="outputs"), \
                patch.object(sys, "argv", ["merge_candidate", "--record"]), patch("builtins.open", mock_open()) as output:
            election.main()
            text = "".join(call.args[0] for call in output().write.call_args_list)
            self.assertEqual(text, "recorded=true\n")
            output.reset_mock()
            election.main()
            output.assert_not_called()
        with patch.dict(os.environ, GH_REPO=REPO, CANDIDATE="1", CANDIDATE_HEAD=head, CANDIDATE_BASE=BASE), \
                patch.object(sys, "argv", ["merge_candidate", "--release"]):
            election.main()
        self.assertEqual(election.journal(REPO)[1]["reserved"], {})


class RequiredChecksTests(unittest.TestCase):
    def test_inspects_all_required_states_not_triggering_workflow_conclusion(self):
        for status, rows, expected in (
            (1, [{"name": "ci-core", "state": "SUCCESS"}, {"name": "factory/review", "state": "FAILURE"}],
             (True, 1)),
            (8, [{"name": "factory/review", "state": "IN_PROGRESS"}], (False, 0)),
            (1, [{"name": "ci-ios", "state": "CANCELLED"}], (True, 0)),
        ):
            with self.subTest(rows=rows), patch.object(subprocess, "run", return_value=subprocess.CompletedProcess(
                    [], status, json.dumps(rows), "")) as run:
                self.assertEqual(election.checks(REPO, "4"), expected)
                self.assertIn("--required", run.call_args.args[0])

    def test_api_failure_is_not_pending(self):
        with patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], 1, "", "HTTP 403")):
            with self.assertRaises(wd.GitHubOperationError):
                election.checks(REPO, "4")
        for message in ("no required checks reported on the 'feat/demo' branch",
                        "no required checks reported on 'feat/demo'"):
            with self.subTest(message=message), patch.object(subprocess, "run", return_value=subprocess.CompletedProcess(
                    [], 1, "", message)):
                self.assertEqual(election.checks(REPO, "4"), (False, 0))
