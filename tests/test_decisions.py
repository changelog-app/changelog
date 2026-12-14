import contextlib
import io
import json
import os
import sys
import unittest
from unittest.mock import patch

from scripts.factory import decisions as d
from tests.factory_fixtures import REPO
from tests.test_planner import example


def event(n, day, body, *, bot=False, issue=2):
    stamp = f"2026-01-{day:02d}T00:00:00Z"
    return {"id": n, "body": body, "user": {"id": 41898282} if bot else {"login": "fixture"},
            "issue_url": f"https://api.github.com/repos/{REPO}/issues/{issue}",
            "created_at": stamp, "updated_at": stamp}


class DecisionTests(unittest.TestCase):
    def setUp(self):
        env = patch.dict(os.environ, FACTORY_OWNER_LOGIN="fixture", GH_REPO=REPO, FACTORY_ALLOWED_AUTHORS='["fixture"]')
        env.start()
        self.addCleanup(env.stop)
        data = example() | dict(decision_needed=True, question="Which option?", options=["One", "Two"], recommendation="One")
        self.published = event(42, 1, "Factory plan (v1)\n- [ ] Architecture/simplicity: review\n"
                               "- [ ] Design/accessibility: review\n- [ ] Security/privacy: review\n"
                               "- [ ] Test: review\n```json\n" + json.dumps(data) + "\n```", bot=True)
        self.plan, _ = d.verified_plan(REPO, 2, [self.published])
        self.card = event(55, 2, d.decision_inbox.card_body(REPO, 2, self.plan, 42), bot=True, issue=79)
        binding = event(56, 2, d.decision_inbox.source_body(REPO, 79, 42, 55), bot=True)
        self.source = [self.published, binding]
        self.card = d.decision_inbox.ensure_card(REPO, {"number": 79}, {"number": 2}, self.plan, 42,
                                                 self.source, [self.card])

    def poll(self, reactions=(), inbox=(), *, verify=False, live=None):
        with patch.object(d, "api", side_effect=[reactions, live or self.card]), patch.object(d, "run") as writes:
            result = d.reconcile_card(REPO, 2, self.plan, self.published, self.source, list(inbox), self.card, 79,
                                      verify_only=verify)
            return result, [call.args for call in writes.call_args_list]

    def test_emoji_source_and_scoped_inbox_commands_share_source_bound_receipt(self):
        choice = event(71, 3, "/decide A")
        for kind in ("reaction", "source", "inbox"):
            with self.subTest(kind=kind):
                original = self.card.copy()
                source = self.source.copy()
                if kind == "source":
                    self.source.append(choice)
                reactions = [choice | {"content": "rocket"}] if kind == "reaction" else []
                inbox = [choice | {"body": "/decide #2 A"}] if kind == "inbox" else []
                accepted, writes = self.poll(reactions, inbox)
                self.assertIs(accepted, True)
                self.assertEqual(writes[0][:5], ("issue", "comment", "2", "--repo", REPO))
                receipt = writes[0][-1]
                self.assertEqual(receipt, f"Recorded your choice: A (2026-01-03T00:00:00Z).\n\n"
                                          f"<!-- factory-answer:v1:42:55:{kind}:71:A -->")
                self.source.append(event(81, 4, receipt, bot=True))
                # Retry after the POST but before collapsing the card does not duplicate the receipt.
                self.assertEqual(self.poll(reactions, inbox), (True, [writes[1]]))
                self.card.update(body=writes[1][-1].removeprefix("body="), updated_at=self.source[-1]["created_at"])
                self.assertEqual(self.poll(reactions, inbox), (True, []))
                self.assertEqual(self.poll(reactions, inbox, verify=True), (True, []))
                self.source, self.card = source, original

    def test_only_live_owner_choice_on_exact_source_and_verified_card_counts(self):
        vote = event(80, 3, "", issue=79) | {"content": "rocket"}
        wrong_scope = event(81, 4, "/decide #3 B", issue=79)
        self.assertEqual(self.poll([], [wrong_scope]), (False, []))
        self.assertEqual(self.poll([vote | {"user": {"login": "someone-else"}}]), (False, []))
        self.assertEqual(self.poll([], [wrong_scope | {"body": "/decide #2 B", "updated_at": vote["created_at"]}]), (False, []))
        for latest in ([event(82, 5, "/hold #2", issue=79)], [event(83, 6, "/decide #2 C", issue=79)]):
            accepted, calls = self.poll([vote], latest)
            self.assertIs(accepted, False)
            self.assertEqual(calls[0][:3], ("issue", "comment", "79"))
        with self.assertRaises(ValueError):
            self.poll([vote], live=self.card | {"body": "edited"})
        with self.assertRaises(ValueError):
            d.verified_plan(REPO, 3, self.source)
        with self.assertRaises(ValueError):
            d.decision_inbox.ensure_card(REPO, {"number": 79}, {"number": 2}, self.plan, 42,
                                         self.source, [self.card | {"issue_url": wrong_scope["issue_url"] + "0"}])

    def test_halt_and_dry_run_never_write(self):
        box = {"number": 79, "labels": []}
        issue = {"number": 2, "user": {"login": "fixture"}, "labels": [{"name": "needs:decision"}, {"name": "plan:posted"}]}
        for op, halted in (("probe", False), ("reconcile", True)):
            with self.subTest(op=op), patch.object(sys, "argv", ["decisions", op]), \
                    patch.object(d, "api", return_value=[issue]), \
                    patch.object(d.decision_inbox, "find_inbox", return_value=box), \
                    patch.object(d, "live_labels", return_value=set() if halted else {"needs:decision", "plan:posted"}), \
                    patch.object(d, "comments", side_effect=[[self.card], self.source]), \
                    patch.object(d, "reconcile_card") as poll, patch.object(d, "update_labels") as labels, \
                    patch.object(d.decision_inbox, "ensure_card") as ensure:
                d.main()
                if halted:
                    poll.assert_not_called()
                else:
                    self.assertTrue(poll.call_args.kwargs["verify_only"])
                labels.assert_not_called()
                ensure.assert_not_called()

    def test_tied_votes_ask_once_and_removing_one_resolves(self):
        first = event(71, 3, "", issue=79) | {"content": "rocket"}
        second = first | {"id": 72, "content": "hooray"}
        ok, calls = self.poll([first, second])
        self.assertFalse(ok)
        clarification = event(73, 4, calls[0][-1], bot=True, issue=79)
        self.assertEqual(self.poll([first, second], [clarification]), (False, []))
        ok, calls = self.poll([second], [clarification])
        self.assertTrue(ok)
        self.assertIn(":reaction:72:B -->", calls[0][-1])

    def test_newer_correction_wins_after_interrupted_receipt_and_retraction_cannot_revive_old_choice(self):
        self.source.append(event(71, 3, "/decide A"))
        _, calls = self.poll()
        self.source.extend([event(72, 4, "/decide B"), event(73, 5, calls[0][-1], bot=True)])
        ok, correction = self.poll()
        self.assertTrue(ok)
        self.assertIn(":source:72:B -->", correction[0][-1])
        self.source.append(event(74, 6, correction[0][-1], bot=True))
        self.card.update(body=correction[1][-1].removeprefix("body="), updated_at=self.source[-1]["created_at"])
        self.source[:] = [c for c in self.source if c["id"] != 72]
        ok, reopen = self.poll()
        self.assertFalse(ok)
        self.assertEqual(len(reopen), 1)
        self.assertIn("React to answer", reopen[0][-1])

    def test_reject_veto_and_invalid_plan_provenance(self):
        self.source.append(event(72, 3, "/reject"))
        self.assertIsNone(self.poll()[0])
        self.source.append(event(73, 4, "/approve"))
        self.assertIs(self.poll()[0], False)
        for edit in ({"user": {"id": 7}}, {"updated_at": "edited"}, {"body": "preface\n" + self.published["body"]}):
            with self.assertRaises(ValueError):
                d.verified_plan(REPO, 2, [self.published | edit])

    def test_unparking_requires_same_vote_and_same_live_parking_event(self):
        vote = event(71, 3, "", issue=79) | {"content": "rocket"}
        _, calls = self.poll([vote])
        self.source.append(event(75, 4, calls[0][-1], bot=True))
        self.card.update(body=calls[1][-1].removeprefix("body="), updated_at=self.source[-1]["created_at"])
        for reactions, same_event, halted, expected in (([vote], True, False, True), ([], True, False, False),
                                                         ([vote], False, False, False), ([vote], True, True, False)):
            active = {"factory:parked", "decision:made"}
            with patch.object(d.parking, "decision_event", return_value=91), \
                    patch.object(d.parking, "decision_matches", return_value=same_event) as check, \
                    patch.object(d, "live_labels", side_effect=[active, set() if halted else active]), \
                    patch.object(d.decision_inbox, "find_inbox", return_value={"number": 79}), \
                    patch.object(d, "comments", side_effect=[[self.card], self.source]), \
                    patch.object(d, "api", side_effect=[reactions, self.card]), \
                    patch.object(d, "restore_waiting") as revoke, patch.object(d.transport, "command") as write:
                self.assertIs(d.unpark_answered(REPO, 2, 42, 55, self.source, inbox_number=79), expected)
                self.assertEqual(write.called, expected)
                self.assertEqual(revoke.called, not reactions)
                if reactions:
                    check.assert_called_once_with(REPO, 2, self.source, 42, event_id=91)

    def test_one_invalid_record_warns_without_failing_the_controller(self):
        issue = {"number": 2, "user": {"login": "fixture"}, "labels": [{"name": "needs:decision"}, {"name": "plan:posted"}]}
        for op in ("reconcile", "probe"):
            with self.subTest(op=op), patch.object(sys, "argv", ["decisions", op]), \
                    patch.object(d, "api", return_value=[issue]), \
                    patch.object(d.decision_inbox, "find_inbox", return_value={"number": 79, "labels": []}), \
                    patch.object(d, "live_labels", return_value={"needs:decision", "plan:posted"}), \
                    patch.object(d, "comments", side_effect=[[], ValueError("synthetic")]), \
                    patch.object(d, "restore_waiting"), patch.object(d.decision_inbox, "notify"), \
                    contextlib.redirect_stdout(io.StringIO()) as out, contextlib.redirect_stderr(io.StringIO()):
                if op == "probe":
                    self.assertRaises(ValueError, d.main)
                else:
                    d.main()
                self.assertIn("::warning::Decision follow-up skipped for issue #2.", out.getvalue())

    def test_legacy_orphan_recovers_without_second_card_or_owner_ping(self):
        brief = event(43, 2, d.decision_inbox.legacy_command_body(self.plan, 42), bot=True)
        issue = {"number": 2, "user": {"login": "fixture"}, "labels": [{"name": "plan:posted"}]}
        orphan = self.card | {"created_at": event(55, 3, "")["created_at"], "updated_at": event(55, 3, "")["created_at"]}
        entries = [self.published, brief, event(72, 4, "/decide B")]
        link = event(73, 5, d.decision_inbox.source_body(REPO, 79, 42, 55), bot=True)
        with patch.object(sys, "argv", ["decisions", "reconcile"]), \
                patch.object(d, "api", side_effect=[[issue], [], orphan]), patch.object(d, "update_labels"), \
                patch.object(d, "live_labels", return_value={"plan:posted"}), \
                patch.object(d, "comments", side_effect=[[orphan], entries]), \
                patch.object(d.decision_inbox, "find_inbox", return_value={"number": 79, "labels": []}), \
                patch.object(d.decision_inbox, "_post", return_value=link) as post, \
                patch.object(d.decision_inbox, "notify") as notify, patch.object(d, "run") as write:
            d.main()
            post.assert_called_once_with(f"repos/{REPO}/issues/2/comments", body=link["body"])
            self.assertIn(":source:72:B -->", write.call_args_list[0].args[-1])
            self.assertEqual(notify.call_args.args[2], [])
