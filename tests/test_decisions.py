import json
import os
from pathlib import Path
import subprocess
import sys
import unittest
from datetime import datetime, timezone
from unittest.mock import mock_open, patch

from scripts.factory import decisions
from scripts.factory.decisions import state, valid_reply
from tests.test_planner import example
from tests.test_assignment_isolation import WORKFLOWS, load_workflow


class DecisionTests(unittest.TestCase):
    def test_reminder_triggers_share_a_concurrency_group(self):
        workflow = Path(__file__).resolve().parents[1] / ".github/workflows/factory-decisions.yml"
        result = subprocess.run(
            ["ruby", "-ryaml", "-rjson", "-e",
             'puts JSON.generate(YAML.safe_load(File.read(ARGV[0]))["concurrency"])', str(workflow)],
            check=True, stdout=subprocess.PIPE, text=True,
        )
        concurrency = json.loads(result.stdout)
        self.assertTrue(concurrency["group"])
        self.assertIs(concurrency["cancel-in-progress"], False)

    def test_tick_owns_decision_wakeups(self):
        worker = load_workflow(WORKFLOWS / "factory-decisions.yml")
        self.assertEqual(set(worker["true"]), {"workflow_dispatch", "workflow_call"})
        tick = load_workflow(WORKFLOWS / "factory-tick.yml")
        self.assertEqual(tick["jobs"]["decisions"]["uses"], "./.github/workflows/factory-decisions.yml")
        self.assertEqual(set(tick["true"]["issue_comment"]["types"]), {"created", "edited", "deleted"})
        self.assertIn("Factory Planner", tick["true"]["workflow_run"]["workflows"])

    def setUp(self):
        data = example()
        data.update(decision_needed=True, question="Which option?", options=["One", "Two"], recommendation="One")
        plan = (
            "Factory plan (v1)\n"
            "- [ ] Architecture/simplicity: review\n"
            "- [ ] Design/accessibility: review\n"
            "- [ ] Security/privacy: review\n"
            "- [ ] Test: review\n"
            "```json\n" + json.dumps(data) + "\n```"
        )
        self.comments = [
            {"id": 42, "user": {"id": 41898282}, "body": plan, "issue_url": "https://api.github.com/repos/kivarsha/changelog/issues/2",
             "created_at": "2026-01-01T00:00:00Z", "updated_at": "2026-01-01T00:00:00Z"},
            {"id": 44, "user": {"id": 41898282}, "issue_url": self.comments_url(2), "body":
             ("Which option? @kivarsha\n\nA. One\nB. Two\n\nRecommendation: One\n\n"
              "Reply `/decide A`, `/decide B`, `/decide C` or `/approve`.\n\n<!-- factory-decision:v2:42 -->\n"),
             "created_at": "2026-01-02T00:00:00Z", "updated_at": "2026-01-02T00:00:00Z"},
        ]

    def test_owner_reply_must_be_current_and_match_an_option(self):
        when = datetime(2026, 1, 2, tzinfo=timezone.utc)
        reply = {"user": {"login": "kivarsha"}, "body": "/decide B",
                 "created_at": "2026-01-03T00:00:00Z", "updated_at": "2026-01-03T00:00:00Z"}
        self.assertTrue(valid_reply(reply, when, 2))
        self.assertFalse(valid_reply(reply | {"body": "/decide C"}, when, 2))
        self.assertFalse(valid_reply(reply | {"user": {"login": "other"}}, when, 2))
        self.assertFalse(valid_reply(reply | {"updated_at": "2026-01-04T00:00:00Z"}, when, 2))
        self.assertTrue(valid_reply(reply | {"body": "/approve"}, when, 2))

    def test_probe_verifies_existing_card_without_ensuring_inbox_or_card(self):
        source = {"number": 2, "user": {"login": "fixture"}, "labels": [
            {"name": "needs:decision"}, {"name": "plan:posted"}]}
        inbox = {"number": 7}
        card = {"id": 123}
        with patch.dict(os.environ, {"GH_REPO": self.repo, "FACTORY_ALLOWED_AUTHORS": '["fixture"]'}), \
                patch.object(sys, "argv", ["decisions.py", "probe"]), \
                patch.object(decisions, "api", return_value=[source]) as inventory, \
                patch.object(decisions, "comments", side_effect=[[card], self.comments]) as comments, \
                patch.object(decisions.decision_inbox, "find_inbox", return_value=inbox), \
                patch.object(decisions.decision_inbox, "find_card", return_value=card), \
                patch.object(decisions, "reconcile_card") as reconcile, \
                patch.object(decisions, "run", side_effect=AssertionError), \
                patch.object(decisions.transport, "command", side_effect=AssertionError):
            decisions.main()
            inventory.assert_called_once_with(f"repos/{self.repo}/issues?state=open&per_page=100", paginate=True)
            self.assertEqual([call.args[-1] for call in comments.call_args_list], [7, 2])
            self.assertTrue(reconcile.call_args.kwargs["verify_only"])

    def test_state_identifies_replies_and_one_reminder(self):
        _, _, answered, reminded, _, _ = state(self.comments)
        self.assertFalse(answered)
        self.assertFalse(reminded)
        reminder = {"user": {"id": 41898282}, "body": "<!-- factory-decision-reminder:v2:42 -->"}
        self.assertTrue(state(self.comments + [reminder])[3])
        with self.assertRaises(ValueError):
            state(self.comments + [self.comments[1]])
        reply = {"id": 74, "user": {"login": "kivarsha"}, "body": "/decide A",
                 "created_at": "2026-01-03T00:00:00Z", "updated_at": "2026-01-03T00:00:00Z"}
        self.assertTrue(state(self.comments + [reply])[2])
        self.assertFalse(state(self.comments + [reply, reply | {"body": "/decide B"}])[2])
        self.assertTrue(state(self.comments + [reply, reply | {"body": "/decide B"}])[4])
        rejected = reply | {"body": "/reject"}
        self.assertTrue(state(self.comments + [rejected])[2])
        self.assertTrue(state(self.comments + [reply, rejected])[4])
        self.assertFalse(state(self.comments + [rejected | {"user": {"login": "other"}}])[2])
        with self.assertRaises(ValueError):
            state([self.comments[0] | {"id": 43}, self.comments[1]])

    def test_bad_issue_does_not_block_other_reminders(self):
        issues = [{"number": number, "state": "open", "user": {"login": "kivarsha"},
                   "labels": [{"name": "needs:decision"}]} for number in (1, 2)]
        with patch.object(decisions, "api", side_effect=[issues, issues[0], issues[0], issues[1], issues[1]]), \
             patch.object(decisions.decision_inbox, "find_inbox", return_value=None), \
             patch.object(decisions, "comments", side_effect=[[], self.comments]), \
             patch.object(decisions.subprocess, "run") as post, \
             patch.dict(os.environ, {"GH_REPO": "kivarsha/changelog", "FACTORY_ALLOWED_AUTHORS": '["kivarsha"]'}), \
             patch.object(sys, "argv", ["decisions.py", "remind"]):
            with self.assertRaises(ValueError):
                decisions.main()
            self.assertEqual(post.call_args.args[0][:4], ["gh", "issue", "comment", "2"])

    def test_conflict_gets_one_reminder_with_resolution(self):
        issues = [{"number": 2, "state": "open", "user": {"login": "kivarsha"}, "labels": [{"name": "needs:decision"}]}]
        reply = {"id": 74, "user": {"login": "kivarsha"}, "body": "/decide A",
                 "created_at": "2026-01-03T00:00:00Z", "updated_at": "2026-01-03T00:00:00Z"}
        with patch.object(decisions, "api", side_effect=[issues, *issues, *issues]), \
             patch.object(decisions.decision_inbox, "find_inbox", return_value=None), \
             patch.object(decisions, "comments", return_value=self.comments + [reply, reply | {"body": "/decide B"}]), \
             patch.object(decisions.subprocess, "run") as post, \
             patch.object(decisions, "metric") as metric, \
             patch.dict(os.environ, {"GH_REPO": "kivarsha/changelog", "FACTORY_ALLOWED_AUTHORS": '["kivarsha"]'}), \
             patch.object(sys, "argv", ["decisions.py", "remind"]):
            decisions.main()
            self.assertIn("Conflicting replies", post.call_args.args[0][-1])
            metric.assert_called_once_with("decision_reminded", 2)

    def test_tick_reports_bad_item_and_reconciles_next_without_assignment_dispatch(self):
        issue = {"number": 2, "user": {"login": "kivarsha"}, "state": "open",
                 "labels": [{"name": "plan:posted"}, {"name": "needs:decision"}]}
        reply = self.comment(71, 3, "/approve")
        with patch.object(decisions, "api", return_value=[issue | {"number": 1, "user": None}, issue]), \
             patch.object(decisions, "live_labels", return_value={"plan:posted", "needs:decision"}), \
             patch.object(decisions, "comments", return_value=self.comments + [reply]), \
             patch.object(decisions.decision_inbox, "find_inbox", return_value=None), \
             patch.object(decisions, "update_labels") as update, patch.object(decisions, "run") as dispatch, \
             patch.dict(os.environ, {"GH_REPO": self.repo, "FACTORY_ALLOWED_AUTHORS": '["kivarsha"]',
                                     "FACTORY_ASSIGN_ENABLED": "true", "FACTORY_TICK": "true",
                                     "GITHUB_OUTPUT": "outputs"}), patch("builtins.open", mock_open()) as output, \
             patch.object(sys, "argv", ["decisions.py", "reconcile"]):
            decisions.main()
            output().write.assert_any_call("skipped=1")
            update.assert_called_once_with(self.repo, 2, {"plan:posted", "needs:decision"}, True)
            dispatch.assert_not_called()

    repo = "kivarsha/changelog"

    def comments_url(self, number):
        return f"https://api.github.com/repos/{self.repo}/issues/{number}"

    @staticmethod
    def comment(event_id, day, body, bot=False):
        when = f"2026-01-{day:02d}T00:00:00Z"
        return {"id": event_id, "body": body, "user": {"id": 41898282} if bot else {"login": "kivarsha"},
                "created_at": when, "updated_at": when}

    def inbox_fixture(self):
        plan = decisions.parse_comment(self.comments[0]["body"])
        card = self.comment(55, 2, decisions.decision_inbox.card_body(self.repo, 5, plan, 42), bot=True)
        card["issue_url"] = f"https://api.github.com/repos/{self.repo}/issues/8"
        self.comments = self.comments[:1]
        self.comments[0]["issue_url"] = f"https://api.github.com/repos/{self.repo}/issues/5"
        return plan, card

    def poll(self, plan, card, reactions, inbox=None):
        with patch.object(decisions, "api", side_effect=[reactions, card]), patch.object(decisions, "run") as run:
            result = decisions.reconcile_card(self.repo, 5, plan, self.comments[0], self.comments, inbox or [], card, 8)
            return result, [c.args for c in run.call_args_list]

    def test_receipt_then_collapse_repeat_change_and_retract(self):
        plan, card = self.inbox_fixture()
        def reaction(event_id, day, emoji):
            return self.comment(event_id, day, "") | {"content": emoji}
        first = reaction(71, 3, "+1")
        result, calls = self.poll(plan, card, [first])
        self.assertTrue(result)
        self.assertEqual(calls[0][:3], ("issue", "comment", "5"))
        self.assertTrue(calls[0][-1].endswith("<!-- factory-answer:v1:42:55:reaction:71:A -->"))
        self.comments.append(self.comment(81, 4, calls[0][-1], bot=True))
        card.update(body=calls[1][-1].removeprefix("body="), updated_at=self.comments[-1]["created_at"])
        self.assertEqual(card["body"], "✅ Decided: A (2026-01-03)\n\n<!-- factory-decision:v2:42 -->")
        self.assertEqual(self.poll(plan, card, [first]), (True, []))
        self.assertFalse(self.poll(plan, card, [reaction(72, 4, "hooray")])[0])  # Same second as edit.
        second = reaction(73, 5, "hooray")
        result, calls = self.poll(plan, card, [first, second])
        self.assertTrue(result)
        self.assertTrue(calls[0][-1].endswith("<!-- factory-answer:v1:42:55:reaction:73:B -->"))
        self.comments.append(self.comment(82, 6, calls[0][-1], bot=True))
        card.update(body=calls[1][-1].removeprefix("body="), updated_at=self.comments[-1]["created_at"])
        result, calls = self.poll(plan, card, [first])
        self.assertFalse(result)
        self.assertIn("🚀 A.", calls[0][-1])
        card.update(body=calls[0][-1].removeprefix("body="), updated_at=self.comment(83, 7, "")["created_at"])
        self.assertEqual(self.poll(plan, card, [first]), (False, []))
        self.assertTrue(self.poll(plan, card, [first, reaction(74, 8, "rocket")])[0])

    def test_latest_input_scope_and_veto(self):
        plan, card = self.inbox_fixture()
        source = self.comment(71, 3, "/decide B")
        self.comments.append(source)
        for cmd in ("/approve", "/approve another/repo#5", "/approve kivarsha/changelog#7", "/approve #7", "/decide A #5"):
            result, calls = self.poll(plan, card, [], [self.comment(72, 4, cmd)])
            self.assertTrue(result)
            self.assertIn(":source:71:B -->", calls[0][-1])
        good = self.comment(72, 4, "/decide kivarsha/changelog#5 A")
        self.assertIn(":inbox:72:A -->", self.poll(plan, card, [], [good])[1][0][-1])
        short = good | {"body": "/decide #5 A"}
        self.assertIn(":inbox:72:A -->", self.poll(plan, card, [], [short])[1][0][-1])
        self.assertIn(":source:71:B -->", self.poll(plan, card, [], [good | {"updated_at": source["created_at"]}])[1][0][-1])
        self.assertIn(":source:71:B -->", self.poll(plan, card, [], [good | {"user": {"login": "other"}}])[1][0][-1])
        for choice in ("-1", "confused", "heart"):
            result, calls = self.poll(plan, card, [self.comment(73, 5, "") | {"content": choice}], [good])
            self.assertFalse(result)
            self.assertEqual(calls[0][2], "8")
        self.assertFalse(self.poll(plan, card, [self.comment(73, 4, "") | {"content": "hooray"}], [good])[0])
        self.comments.append(self.comment(74, 2, "/reject"))
        conflicted, calls = self.poll(plan, card, [], [good])
        self.assertIs(conflicted, False)
        self.assertIn("Conflicting answers", calls[0][-1])
        self.comments.remove(source)
        rejected, calls = self.poll(plan, card, [])
        self.assertIsNone(rejected)
        ack = self.comment(90, 5, calls[0][-1], bot=True)
        self.assertIn("You rejected this plan", ack["body"])
        self.assertEqual(self.poll(plan, card, [], [ack]), (None, []))

    def test_scoped_malformed_command_blocks_older_approval(self):
        plan, card = self.inbox_fixture()
        self.comments.append(self.comment(80, 3, "/approve"))
        for invalid in ("/decide kivarsha/changelog#5 D", "/hold kivarsha/changelog#5", "/hold #5\nreason",
                        "/approve kivarsha/changelog#5\tinvalid",
                        "/question kivarsha/changelog#5"):
            self.assertFalse(self.poll(plan, card, [], [self.comment(81, 5, invalid)])[0])

    def test_inbox_unpark_rechecks_live_choice_after_receipt(self):
        plan, card = self.inbox_fixture()
        binding = self.comment(56, 2, decisions.decision_inbox.source_body(self.repo, 8, 42, 55),
                               bot=True) | {"issue_url": self.comments_url(5)}
        self.comments.append(binding)
        reaction = self.comment(71, 3, "") | {"content": "rocket"}
        _, calls = self.poll(plan, card, [reaction])
        receipt = self.comment(81, 4, calls[0][-1], bot=True)
        self.comments.append(receipt)
        card.update(body=calls[1][-1].removeprefix("body="), updated_at=receipt["created_at"])
        labels = {"factory:parked", "decision:made"}
        for case, reactions, cmds, remove in (
            ("unchanged", [reaction], [], True),
            ("revoked", [], [], False),
            ("new hold", [reaction], [self.comment(91, 5, "/hold #5")], False),
            ("reject conflicts with approval", [reaction], [self.comment(91, 5, "/reject #5")], False),
            ("ambiguous", [reaction, reaction | {"id": 72, "content": "hooray"}], [], False),
            ("invalid choice", [reaction], [self.comment(91, 5, "/decide #5 C")], False),
        ):
            with self.subTest(case=case), patch.object(decisions, "live_labels", return_value=labels), \
                 patch.object(decisions, "comments", side_effect=[[card, *cmds], self.comments]), \
                 patch.object(decisions.decision_inbox, "find_inbox", return_value={"number": 8}), \
                 patch.object(decisions, "api", side_effect=[reactions, card]), \
                 patch.object(decisions.parking, "decision_event", return_value=33), \
                 patch.object(decisions.parking, "decision_matches", return_value=True) as matches, \
                 patch.object(decisions, "update_labels") as update, patch.object(decisions.subprocess, "run") as edit:
                self.assertIs(decisions.unpark_answered(self.repo, 5, 42, 55, self.comments, inbox_number=8), remove)
                if remove:
                    update.assert_not_called()
                    matches.assert_called_once_with(self.repo, 5, self.comments, 42, event_id=33)
                    self.assertTrue(edit.call_args.args[0][-1].endswith("/labels/factory%3Aparked"))
                else:
                    update.assert_called_once_with(self.repo, 5, labels, False)
                    edit.assert_not_called()
                    matches.assert_not_called()

    def test_inbox_reject_marks_answered_without_assignment(self):
        plan, card = self.inbox_fixture()
        binding = self.comment(56, 2, decisions.decision_inbox.source_body(self.repo, 8, 42, 55),
                               bot=True) | {"issue_url": self.comments_url(5)}
        self.comments.append(binding)
        issue = {"number": 5, "user": {"login": "kivarsha"}, "labels": [{"name": "needs:decision"}]}
        inbox_entries = [card, self.comment(72, 4, "/reject #5")]
        with patch.object(decisions, "api", side_effect=[[issue], [], card]), \
             patch.object(decisions, "live_labels", return_value={"needs:decision"}), \
             patch.object(decisions, "comments", side_effect=[self.comments, inbox_entries]), \
             patch.object(decisions.decision_inbox, "ensure_inbox", return_value={"number": 8}), \
             patch.object(decisions.decision_inbox, "notify") as notify, \
             patch.object(decisions, "update_labels") as update, patch.object(decisions, "run") as run, \
             patch.dict(os.environ, {"GH_REPO": self.repo, "FACTORY_ALLOWED_AUTHORS": '["kivarsha"]',
                                     "FACTORY_ASSIGN_ENABLED": "true"}), patch.object(sys, "argv", ["decisions", "reconcile"]):
            decisions.main()
            update.assert_called_once_with(self.repo, 5, {"needs:decision"}, True)
            self.assertEqual(notify.call_args.args[2], [])
            self.assertEqual([call.args[:3] for call in run.call_args_list], [("issue", "comment", "8")])

    def test_decided_without_live_posted_plan_does_not_dispatch(self):
        labels = {"decision:made"}
        issue = {"number": 2, "user": {"login": "kivarsha"}, "labels": [{"name": "decision:made"}]}
        reply = self.comment(71, 3, "/approve")
        for first in (labels, labels | {"plan:posted"}):
            with self.subTest(first=first), patch.object(decisions, "api", return_value=[issue]), \
                 patch.object(decisions, "live_labels", side_effect=[first, first, labels]), \
                 patch.object(decisions, "comments", return_value=self.comments + [reply]), \
                 patch.object(decisions.decision_inbox, "find_inbox", return_value=None), patch.object(decisions, "run") as run, \
                 patch.dict(os.environ, {"GH_REPO": self.repo, "FACTORY_ALLOWED_AUTHORS": '["kivarsha"]',
                                         "FACTORY_ASSIGN_ENABLED": "true"}), patch.object(sys, "argv", ["decisions", "reconcile"]):
                decisions.main()
                run.assert_not_called()

    def test_invalid_legacy_choice_reminds_once_after_48_hours(self):
        choice = self.comment(75, 4, "/decide C")
        plan = decisions.parse_comment(self.comments[0]["body"])
        answer = decisions.legacy_answer(self.repo, 2, [choice], plan, *self.comments)
        with patch.object(decisions.subprocess, "run") as post, patch.object(decisions, "metric"):
            decisions.remind(2, self.comments, 42, self.comments[1], answer)
            post.assert_called_once()
            reminder = self.comment(80, 5, post.call_args.args[0][-1], bot=True)
            decisions.remind(2, self.comments + [reminder], 42, self.comments[1], answer)
            post.assert_called_once()

    def test_command_between_previous_poll_and_receipt_wins_even_after_interrupted_write(self):
        plan, card = self.inbox_fixture()
        original = self.comment(71, 3, "/decide A")
        correction = self.comment(72, 4, "/decide B")
        self.comments.append(original)
        _, calls = self.poll(plan, card, [])
        self.comments.extend([correction, self.comment(73, 5, calls[0][-1], bot=True)])
        self.assertIn("2026-01-03T00:00:00Z", calls[0][-1])
        for folded in (False, True):
            with self.subTest(folded=folded):
                current = (card | {"body": calls[1][-1].removeprefix("body="),
                                   "updated_at": self.comment(74, 6, "")["created_at"]} if folded else card)
                ok, writes = self.poll(plan, current, [])
                self.assertTrue(ok)
                self.assertIn("2026-01-04T00:00:00Z", writes[0][-1])
                self.assertIn(":source:72:B -->", writes[0][-1])
        # A restore raced the correction, and posting its receipt succeeded but collapsing failed.
        restored = card | {"updated_at": self.comment(74, 6, "")["created_at"]}
        ok, writes = self.poll(plan, restored, [])
        self.assertTrue(ok)
        self.comments.append(self.comment(75, 6, writes[0][-1], bot=True))
        ok, retry = self.poll(plan, restored, [])
        self.assertTrue(ok)
        self.assertEqual(len(retry), 1)
        self.assertIn("✅ Decided: B", retry[0][-1])

    def test_tied_reactions_clarify_once_and_removal_resolves_on_canonical_card(self):
        plan, card = self.inbox_fixture()
        first = self.comment(71, 3, "") | {"content": "rocket"}
        second = self.comment(72, 3, "") | {"content": "hooray"}
        ok, calls = self.poll(plan, card, [first, second])
        self.assertFalse(ok)
        notice = self.comment(73, 4, calls[0][-1], bot=True)
        self.assertEqual(self.poll(plan, card, [first, second], [notice]), (False, []))
        ok, calls = self.poll(plan, card, [second], [notice])
        self.assertTrue(ok)
        self.assertIn(":reaction:72:B -->", calls[0][-1])

    def test_source_plan_identity_and_immutability(self):
        published = self.comments[0]
        for changes in ({"user": {"id": 7}}, {"updated_at": "2026-03-01T00:00:00Z"},
                        {"issue_url": self.comments_url(5)}, {"body": "Intro\n" + published["body"]}):
            with self.assertRaises(ValueError):
                decisions.verified_plan(self.repo, 2, [published | changes])

    def test_tampered_card_and_racing_edit_never_receive_receipt(self):
        plan, card = self.inbox_fixture()
        with self.assertRaises(ValueError):
            self.poll(plan, card | {"body": "✅ Decided: A (2026-01-03)\n\n<!-- factory-decision:v2:42 -->"}, [])
        with self.assertRaises(ValueError), patch.object(decisions, "api", side_effect=[[], card | {"body": "edit"}]), \
                patch.object(decisions, "run") as write:
            decisions.reconcile_card(self.repo, 5, plan, self.comments[0], self.comments, [], card, 8)
        write.assert_not_called()

    def test_answered_legacy_issue_5_never_publishes_or_pings(self):
        plan, _ = self.inbox_fixture()
        brief = (f"{plan.question} @kivarsha\n\nA. One\nB. Two\n\nRecommendation: One\n\n"
                 "Reply `/decide A`, `/decide B`, `/decide C` or `/approve`.\n\n<!-- factory-decision:v2:42 -->\n")
        self.comments.extend([self.comment(55, 2, brief, bot=True) | {"issue_url": self.comments_url(5)},
                              self.comment(73, 3, "/decide A")])
        issue = {"number": 5, "state": "open", "user": {"login": "kivarsha"}, "assignees": [{"id": 198982749}],
                 "labels": [{"name": l} for l in ("plan:posted", "needs:decision", "decision:made")]}
        with patch.object(decisions, "api", side_effect=[[issue], issue, issue]), \
             patch.object(decisions.subprocess, "run") as edit, \
             patch.object(decisions, "comments", return_value=self.comments), \
             patch.object(decisions.decision_inbox, "find_inbox", return_value=None) as lookup, \
             patch.object(decisions, "run") as run, patch.object(decisions.decision_inbox, "ensure_inbox") as create, \
             patch.dict(os.environ, {"GH_REPO": self.repo, "FACTORY_ALLOWED_AUTHORS": '["kivarsha"]',
                                     "FACTORY_ASSIGN_ENABLED": "true"}), patch.object(sys, "argv", ["decisions", "reconcile"]):
            decisions.main()
            run.assert_not_called()
            self.assertEqual(edit.call_args.args[0][-2:], ["DELETE", f"repos/{self.repo}/issues/5/labels/needs%3Adecision"])
            create.assert_not_called()
            lookup.assert_called_once_with(self.repo)

    def test_orphan_legacy_card_recovers_when_owner_replied_before_anchor(self):
        plan = decisions.parse_comment(self.comments[0]["body"])
        issue = {"number": 2, "user": {"login": "kivarsha"}, "labels": [{"name": "plan:posted"}], "assignees": []}
        card = self.comment(55, 3, decisions.decision_inbox.card_body(self.repo, 2, plan, 42), bot=True)
        card["issue_url"] = self.comments_url(8)
        self.comments.append(self.comment(72, 4, "/decide B"))
        binding = self.comment(73, 5, decisions.decision_inbox.source_body(self.repo, 8, 42, 55),
                               bot=True) | {"issue_url": self.comments_url(2)}
        with patch.object(decisions, "api", side_effect=[[issue], [], card]), \
             patch.object(decisions, "live_labels", return_value={"plan:posted"}), \
             patch.object(decisions, "update_labels"), \
             patch.object(decisions, "comments", side_effect=lambda r, n: self.comments if n == 2 else [card]), \
             patch.object(decisions, "run") as run, \
             patch.object(decisions.decision_inbox, "find_inbox", return_value={"number": 8}), \
             patch.object(decisions.decision_inbox, "ensure_inbox", return_value={"number": 8}), \
             patch.object(decisions.decision_inbox, "_post", return_value=binding) as publish, \
             patch.object(decisions.decision_inbox, "notify") as notify, \
             patch.dict(os.environ, {"GH_REPO": self.repo, "FACTORY_ALLOWED_AUTHORS": '["kivarsha"]'}), \
             patch.object(sys, "argv", ["decisions", "reconcile"]):
            decisions.main()
            publish.assert_called_once_with(f"repos/{self.repo}/issues/2/comments", body=binding["body"])
            self.assertIn(":source:72:B -->", run.call_args_list[0].args[-1])
            self.assertEqual(notify.call_args.args[2], [])

    def test_pristine_legacy_commands_migrate_and_new_inbox_answer_dispatches(self):
        plan = decisions.parse_comment(self.comments[0]["body"])
        issue = {"number": 2, "user": {"login": "kivarsha"}, "labels": [{"name": "plan:posted"}], "assignees": []}
        card = self.comment(55, 3, decisions.decision_inbox.card_body(self.repo, 2, plan, 42), bot=True)
        card["issue_url"] = f"https://api.github.com/repos/{self.repo}/issues/8"
        binding = self.comment(56, 3, decisions.decision_inbox.source_body(self.repo, 8, 42, 55),
                               bot=True) | {"issue_url": self.comments_url(2)}
        inbox_entries = []
        with patch.object(decisions, "api", side_effect=[[issue], [], card, [issue], [], card]), \
             patch.object(decisions, "live_labels", side_effect=[{"plan:posted"}] * 4 + [{"plan:posted", "decision:made"}]), \
             patch.object(decisions, "update_labels"), \
             patch.object(decisions, "comments", side_effect=lambda r, n: self.comments if n == 2 else inbox_entries), \
             patch.object(decisions, "run") as run, \
             patch.object(decisions.decision_inbox, "ensure_inbox", return_value={"number": 8}), \
             patch.object(decisions.decision_inbox, "_post", side_effect=[card, binding]) as publish, \
             patch.object(decisions.decision_inbox, "notify") as notify, \
             patch.dict(os.environ, {"GH_REPO": self.repo, "FACTORY_ALLOWED_AUTHORS": '["kivarsha"]',
                                     "FACTORY_ASSIGN_ENABLED": "true"}), patch.object(sys, "argv", ["decisions", "reconcile"]):
            decisions.main()
            self.assertEqual(publish.call_count, 2)
            self.assertEqual(notify.call_args.args[2], [(issue, card)])
            self.comments.append(binding)
            inbox_entries.extend([card, self.comment(75, 4, "/approve kivarsha/changelog#2")])
            decisions.main()
            self.assertEqual(publish.call_count, 2)
            self.assertEqual(notify.call_args.args[2], [])
            self.assertEqual(run.call_args.args[:3], ("workflow", "run", "factory-assign.yml"))

    def test_parked_condition_is_bound_to_active_label_event_and_plan(self):
        event = {"id": 91, "event": "labeled", "label": {"name": "factory:parked"},
                 "actor": {"id": 41898282}, "created_at": self.comment(1, 1, "")["created_at"]}
        notice = self.comment(92, 2, "Parked: waiting\nResume when: the owner answers plan comment 42.\n"
                                     "<!-- factory-parked:v1:91 -->", bot=True)
        with patch.object(decisions.parking, "api", return_value=[event]):
            self.assertTrue(decisions.parking.decision_matches(self.repo, 5, [notice], 42))
            self.assertFalse(decisions.parking.decision_matches(self.repo, 5, [notice], 43))
            self.assertFalse(decisions.parking.decision_matches(self.repo, 5, [notice | {"user": {"id": 1}}], 42))

    def test_ack_is_idempotent_and_ambiguous_choice_asks_once(self):
        choice = ("B", 101, "hooray")
        previous = {"user": {"id": 41898282},
                    "body": "<!-- factory-reaction-ack:v1:42:101 -->"}
        with patch.object(decisions.subprocess, "run") as calls:
            decisions.acknowledge_reaction(2, [previous], 42, choice, True)
            calls.assert_not_called()
            decisions.acknowledge_reaction(2, [], 42, ("ambiguous", None, None), True)
            self.assertIn("@kivarsha", calls.call_args.args[0][-1])
            self.assertIn("remove all but your choice", calls.call_args.args[0][-1])
            marker = {"user": {"id": 41898282},
                      "body": "<!-- factory-reaction-ack:v1:42:ambiguous -->"}
            decisions.acknowledge_reaction(2, [marker], 42, ("ambiguous", None, None), True)
            self.assertEqual(calls.call_count, 1)

    def test_hold_does_not_claim_to_pause_an_assigned_agent(self):
        with patch.object(decisions.subprocess, "run") as calls:
            decisions.acknowledge_reaction(2, [], 42, ("hold", 101, "-1"), True, assigned=True)
            self.assertIn("already assigned", calls.call_args.args[0][-1])
            self.assertNotIn("paused", calls.call_args.args[0][-1])
    def test_decision_labels_and_parked_follow_live_answer(self):
        reply = {"id": 74, "user": {"login": "kivarsha"}, "body": "/decide A",
                 "created_at": "2026-01-03T00:00:00Z", "updated_at": "2026-01-03T00:00:00Z"}
        reminder = {"user": {"id": 41898282}, "body": "<!-- factory-decision-reminder:v2:42 -->"}
        repo = "kivarsha/changelog"
        path = f"repos/{repo}/issues/2/labels"
        mark = ["gh", "api", "--method", "POST", path, "-f", "labels[]=decision:made"]
        reopen = ["gh", "api", "--method", "POST", path, "-f", "labels[]=needs:decision"]
        remove = ["gh", "api", "--method", "DELETE"]
        no_longer_needed = remove + [path + "/needs%3Adecision"]
        no_longer_made = remove + [path + "/decision%3Amade"]
        unpark = remove + [path + "/factory%3Aparked"]
        # None means the parking record must not even be consulted.
        cases = [
            ("matched", ["needs:decision", "factory:parked"], [reply], True, [mark, no_longer_needed, unpark]),
            ("daily parked only", ["factory:parked"], [reply], True, [mark, unpark]),
            ("unmatched", ["needs:decision", "factory:parked"], [reply], False, [mark, no_longer_needed]),
            ("rejected", ["decision:made", "factory:parked"], [reply | {"body": "/reject"}], True, [unpark]),
            ("invalid choice", ["decision:made", "factory:parked"], [reply | {"body": "/decide C"}], None,
             [reopen, no_longer_made]),
            ("deleted answer", ["decision:made"], [], None, [reopen, no_longer_made]),
            ("conflict", ["decision:made", "factory:parked"], [reply, reply | {"body": "/reject"}], None,
             [reopen, no_longer_made]),
            ("halt wins", ["factory:halt", "needs:decision", "factory:parked"], [reply], None, []),
        ]
        for case, labels, replies, matched, expected in cases:
            issue = {"number": 2, "state": "open", "user": {"login": "kivarsha"},
                     "labels": [{"name": name} for name in labels]}
            issue_comments = self.comments + [reminder] + replies
            repo_labels = [{"name": "needs:decision"}, {"name": "decision:made"}]
            after = issue | {"labels": [{"name": "decision:made"}, {"name": "factory:parked"}]}
            responses = [[issue], issue, issue] + ([repo_labels] if mark in expected or reopen in expected else [])
            fresh_comments = issue_comments + [{"user": {"login": "other"}, "body": "new notice"}]
            with self.subTest(case=case), patch.object(decisions, "api", side_effect=responses + [after, after]), \
                 patch.object(decisions, "comments", side_effect=[issue_comments, fresh_comments]), \
                 patch.object(decisions.decision_inbox, "find_inbox", return_value=None), \
                 patch.object(decisions.parking, "condition", return_value=("decision", 42)), \
                 patch.object(decisions.parking, "decision_event", return_value=33), \
                 patch.object(decisions.parking, "decision_matches", return_value=matched) as matches, \
                 patch.object(decisions.subprocess, "run") as edit, \
                 patch.dict(os.environ, {"GH_REPO": repo, "FACTORY_ALLOWED_AUTHORS": '["kivarsha"]'}), \
                 patch.object(sys, "argv", ["decisions.py", "remind"]):
                decisions.main()
                if matched is None:
                    matches.assert_not_called()
                else:
                    matches.assert_called_once_with(repo, 2, fresh_comments, 42, event_id=33)
                self.assertEqual([call.args[0] for call in edit.call_args_list], expected)

    def test_new_repository_creates_decision_label_before_removing_needs_decision(self):
        repo = "kivarsha/changelog"
        with patch.object(decisions, "api", return_value=[{"name": "needs:decision"}]) as catalog, \
             patch.object(decisions.subprocess, "run") as edit:
            decisions.update_labels(repo, 2, {"needs:decision"}, True)
            catalog.assert_called_once_with(f"repos/{repo}/labels?per_page=100", paginate=True)
            commands = [call.args[0] for call in edit.call_args_list]
            self.assertEqual(commands[0][:6], ["gh", "label", "create", "decision:made", "--repo", repo])
            self.assertEqual([command[3] for command in commands[1:]], ["POST", "DELETE"])

    def test_invalid_decision_reopens_but_failed_comment_read_does_not(self):
        labels = [{"name": "decision:made"}, {"name": "factory:parked"}]
        issue = {"number": 2, "user": {"login": "kivarsha"}, "state": "open", "labels": labels}
        repo = "kivarsha/changelog"
        edited = self.comments[1] | {"updated_at": "2026-01-03T00:00:00Z"}
        cases = [
            ("missing", []),
            ("ambiguous", self.comments + [self.comments[1]]),
            ("edited", [self.comments[0], edited]),
            ("failed read", subprocess.CalledProcessError(1, ["gh", "api"])),
            ("invalid API data", RuntimeError("invalid API response")),
            ("invalid API JSON", json.JSONDecodeError("invalid JSON", "", 0)),
        ]
        for case, response in cases:
            with self.subTest(case=case), patch.object(decisions, "comments", side_effect=[response]), \
                 patch.object(decisions, "api", side_effect=[[issue], issue, issue, [{"name": "needs:decision"}]]), \
                 patch.dict(os.environ, {"GH_REPO": repo, "FACTORY_ALLOWED_AUTHORS": '["kivarsha"]'}), \
                 patch.object(sys, "argv", ["decisions.py", "reconcile"]), \
                 patch.object(decisions.subprocess, "run") as edit:
                with self.assertRaises(ValueError):
                    decisions.main()
                commands = [call.args[0] for call in edit.call_args_list]
                expected = [] if isinstance(response, Exception) else [
                    ["gh", "api", "--method", "POST", f"repos/{repo}/issues/2/labels", "-f", "labels[]=needs:decision"],
                    ["gh", "api", "--method", "DELETE", f"repos/{repo}/issues/2/labels/decision%3Amade"],
                ]
                self.assertEqual(commands, expected)

    def test_stale_listing_cannot_change_closed_or_halted_issue(self):
        repo = "kivarsha/changelog"
        issue = {"number": 2, "user": {"login": "kivarsha"}, "state": "open", "labels": [{"name": "decision:made"}]}
        for live in (issue | {"state": "closed"}, issue | {"labels": issue["labels"] + [{"name": "factory:halt"}]}):
            with self.subTest(live=live), patch.object(decisions, "api", side_effect=[[issue], live]), \
                 patch.object(decisions, "comments", return_value=self.comments), \
                 patch.object(decisions.subprocess, "run") as edit, \
                 patch.dict(os.environ, {"GH_REPO": repo, "FACTORY_ALLOWED_AUTHORS": '["kivarsha"]'}), \
                 patch.object(sys, "argv", ["decisions.py", "remind"]):
                decisions.main()
                edit.assert_not_called()

    def test_unpark_rechecks_answer_plan_and_final_live_labels(self):
        issue = {"state": "open", "labels": [{"name": "decision:made"}, {"name": "factory:parked"}]}
        reply = {"id": 74, "user": {"login": "kivarsha"}, "body": "/approve",
                 "created_at": "2026-01-03T00:00:00Z", "updated_at": "2026-01-03T00:00:00Z"}
        changed_plan = [self.comments[0] | {"id": 43},
                        self.comments[1] | {"body": "<!-- factory-decision:v2:43 -->"}, reply]
        for case, evidence, latest, checked in [
            ("withdrawn", self.comments, issue, False),
            ("replaced plan", changed_plan, issue, False),
            ("halt after match", self.comments + [reply],
             issue | {"labels": issue["labels"] + [{"name": "factory:halt"}]}, True),
            ("closed after match", self.comments + [reply], issue | {"state": "closed"}, True),
        ]:
            with self.subTest(case=case), patch.object(decisions, "api", side_effect=[issue, latest]), \
                 patch.object(decisions, "comments", return_value=evidence), \
                 patch.object(decisions.decision_inbox, "find_inbox", return_value=None), \
                 patch.object(decisions, "update_labels") as update, \
                 patch.object(decisions.parking, "decision_event", return_value=33), \
                 patch.object(decisions.parking, "decision_matches", return_value=True) as matches, \
                 patch.object(decisions.subprocess, "run") as edit:
                if case == "replaced plan":
                    with self.assertRaises(decisions.InvalidDecision):
                        decisions.unpark_answered("kivarsha/changelog", 2, 42, 44, self.comments)
                else:
                    decisions.unpark_answered("kivarsha/changelog", 2, 42, 44, self.comments)
                self.assertEqual(matches.called, checked)
                self.assertEqual(update.called, case == "withdrawn")
                edit.assert_not_called()

    def test_repark_for_same_plan_during_final_read_keeps_new_park(self):
        labels = {"factory:parked", "decision:made"}
        event = {"id": 91, "event": "labeled", "label": {"name": "factory:parked"},
                 "actor": {"id": 41898282}, "created_at": self.comment(1, 1, "")["created_at"]}
        notice = self.comment(95, 4, "Parked: waiting\nResume when: the owner answers plan comment 42.\n"
                                     "<!-- factory-parked:v1:91 -->", bot=True)
        original = self.comments + [self.comment(74, 3, "/approve"), notice]
        fresh = original + [notice | {"id": 96, "body": notice["body"].replace(":91", ":92")}]
        with patch.object(decisions, "live_labels", return_value=labels), \
             patch.object(decisions.parking, "api", side_effect=[[event], [event | {"id": 92}]]) as events, \
             patch.object(decisions.decision_inbox, "find_inbox", return_value=None) as lookup, \
             patch.object(decisions, "comments") as comments, patch.object(decisions.subprocess, "run") as edit:
            def read_source(repo, number):
                events.assert_called_once()
                lookup.assert_called_once()
                return fresh
            comments.side_effect = read_source
            self.assertFalse(decisions.unpark_answered(self.repo, 2, 42, 44, original))
            edit.assert_not_called()


if __name__ == "__main__":
    unittest.main()
