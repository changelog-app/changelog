import json
import os
import unittest
from unittest.mock import patch

from scripts.factory import decisions as d

REPO = "example/changelog"
OWNER = {"login": "fixture-owner", "id": 7}
BOT = {"id": d.BOT_ID}
DATA = {**dict.fromkeys(("architecture", "design", "security", "test"), "Verify."), "risk": "high",
        "decision_needed": True, "question": "Which option?", "options": ["One", "Two"], "recommendation": "B"}
PLAN = ("Factory plan (v1)\n" + "\n".join(f"- [ ] {lens}: verify" for lens in (
    "Architecture/simplicity", "Design/accessibility", "Security/privacy", "Test")) + f"\n```json\n{json.dumps(DATA)}\n```")
FLIP = ("issue", "edit", "2", "--repo", REPO, "--add-label", "decision:made", "--remove-label", "needs:decision")
RECEIPT = "Recorded your choice: {} ({}).\n\n<!-- factory-answer:v1:10:20:reaction:{}:{} -->"


def comment(n, day, body, user=BOT, issue=2):
    stamp = f"2026-01-{day:02d}T00:00:00Z"
    return {"id": n, "created_at": stamp, "updated_at": stamp, "user": user, "body": body,
            "issue_url": f"https://api.github.com/repos/{REPO}/issues/{issue}"}


def reaction(n, day, content, user=OWNER):
    return {"id": n, "created_at": f"2026-01-{day:02d}T00:00:00Z", "user": user, "content": content}


@patch.dict(os.environ, {"GH_REPO": REPO, "FACTORY_OWNER_LOGIN": OWNER["login"],
                         "FACTORY_ALLOWED_AUTHORS": json.dumps([OWNER["login"]])})
class DecisionTests(unittest.TestCase):
    def setUp(self):
        self.issue = {"number": 2, "user": OWNER, "labels": [{"name": "plan:posted"}, {"name": "needs:decision"}]}
        self.inbox = {"number": 79, "user": BOT, "state": "open", "labels": []}
        self.source, self.cards, self.reactions, self.extra = [comment(10, 1, PLAN)], [], [], {}

    def api(self, path, paginate=False):
        if path.endswith("/reactions?per_page=100"):
            return self.reactions
        root = f"repos/{REPO}/issues"
        extra = {f"{root}/{n}/comments?per_page=100": source for n, (_, source) in self.extra.items()}
        return {f"{root}/79": self.inbox, f"{root}?state=open&per_page=100": [self.issue, *(i for i, _ in self.extra.values())],
                f"{root}/79/comments?per_page=100": self.cards, f"{root}/2/comments?per_page=100": self.source, **extra}[path]

    def poll(self, parked_for=None):
        self.writes, self.runs = [], []
        with patch.object(d, "api", side_effect=self.api), \
                patch.object(d, "write_json", side_effect=lambda p, m, b: self.writes.append((m, p.split("/", 3)[3], b["body"]))), \
                patch.object(d, "run", side_effect=lambda *args: self.runs.append(args)), \
                patch.object(d.parking, "decision_event", return_value=parked_for), \
                patch.object(d.sys, "argv", ["decisions", "reconcile"]):
            d.main()

    def test_verified_judge_idea_gets_a_card_and_an_unverified_one_does_not(self):
        # #303: plan:posted + needs:decision since 11:14Z, no card: reconcile admitted allowlisted authors only.
        from tests import test_agent_qa as qa
        self.issue = {"number": 2, "user": qa.BOT, "title": "QA: Bottle in fl oz", "created_at": "2026-12-16T10:05:00Z",
                      "body": qa.body().replace(qa.REPO, REPO), "repository_url": f"https://api.github.com/repos/{REPO}",
                      "labels": [{"name": "plan:posted"}, {"name": "needs:decision"}, {"name": "factory:qa"}]}
        runs = {f"repos/{REPO}/actions/runs/{n}": run for n, run in qa.RUNS.items()}
        base = self.api
        self.api = lambda path, paginate=False: runs[path] if path in runs else base(path, paginate)
        self.poll()
        self.assertEqual([(method, path) for method, path, _ in self.writes], [("POST", "issues/79/comments")])
        runs[f"repos/{REPO}/actions/runs/{qa.JUDGE_RUN}"] = qa.RUNS[qa.JUDGE_RUN] | {"head_branch": "feature"}
        self.poll()
        self.assertEqual(self.writes, [])
        del runs[f"repos/{REPO}/actions/runs/{qa.JUDGE_RUN}"]
        with patch("builtins.print") as printed:
            self.poll()  # Unreadable run: skipped with a warning, never a card.
        self.assertEqual(self.writes, [])
        printed.assert_called_once()

    def test_card_then_latest_owner_emoji_records_one_final_receipt(self):
        self.poll()
        [(method, path, body)] = self.writes
        self.assertEqual((method, path), ("POST", "issues/79/comments"))
        self.assertEqual(body, "@fixture-owner Which option?\n\nA. One\nB. Two\nRecommendation: B\n\n"
                               "Reply with the letter or 👍. With several cards open, start each line with the idea number, e.g. #231 A.\n\n"
                               f"Source: https://github.com/{REPO}/issues/2#issuecomment-10\n\n<!-- factory-decision:v2:10 -->")
        card = comment(20, 2, body, issue=79)
        self.cards.append(card)
        # Pre-card, out-of-range, outsider and tied answers all wait.
        self.reactions[:] = [reaction(1, 1, "rocket"), reaction(2, 3, "heart"), reaction(3, 4, "rocket", {"login": "x"}),
                             reaction(4, 4, "rocket"), reaction(5, 4, "hooray")]
        self.poll()
        self.assertEqual((self.writes, self.runs), ([], []))
        self.reactions.append(reaction(6, 5, "+1"))
        self.poll()
        receipt = RECEIPT.format("B", "2026-01-05T00:00:00Z", 6, "B")
        self.assertEqual(self.writes, [("POST", "issues/2/comments", receipt),
                                       ("PATCH", "issues/comments/20", "✅ Decided: B (2026-01-05)\n\n<!-- factory-decision:v2:10 -->")])
        self.assertEqual(self.runs, [FLIP])
        self.source.append(comment(30, 6, receipt))
        card.update(body=self.writes[1][2], updated_at="2026-01-06T00:00:00Z")
        self.issue["labels"] = [{"name": "plan:posted"}, {"name": "decision:made"}]
        self.reactions.append(reaction(7, 7, "rocket"))
        self.poll()
        self.assertEqual((self.writes, self.runs), ([], []))

    def card(self, number=2, n=20):
        self.poll()
        body = next(b for m, p, b in self.writes if p == "issues/79/comments" and f"/issues/{number}#" in b)
        self.cards.append(comment(n, 2, body, issue=79))
        return self.cards[-1]

    def reply(self, n, day, text, user=OWNER):
        self.cards.append(comment(n, day, text, user=user, issue=79))

    def test_owner_reply_on_inbox_records_receipt_hold_and_question_wait(self):
        self.card()
        self.reply(50, 1, "B")  # Before the card.
        self.reply(51, 3, "A", {"login": "outsider"})
        self.reactions.append(reaction(1, 3, "rocket"))
        self.reply(52, 4, " No ")
        self.reply(53, 5, "?")
        self.reply(54, 5, "c")
        self.poll()
        self.assertEqual([(m, p, b.split("\n\n")[-1]) for m, p, b in self.writes],
                         [("POST", "issues/79/comments", f"<!-- factory-note:v1:{n}:{k} -->")
                          for n, k in ((52, "hold"), (53, "question"), (54, "option"))])
        self.assertIn("On hold. #2 stays paused", self.writes[0][2])
        self.assertIn("#2 only has options A, B.", self.writes[2][2])
        self.cards += [comment(60 + i, 6, b, issue=79) for i, (_, _, b) in enumerate(self.writes)]
        self.poll()
        self.assertEqual((self.writes, self.runs), ([], []))  # One note per comment; still waiting.
        self.reply(55, 7, "a\r\n")
        self.poll()
        receipt = "Recorded your choice: A (2026-01-07T00:00:00Z).\n\n<!-- factory-answer:v1:10:20:inbox:55:A -->"
        self.assertEqual(self.writes[0], ("POST", "issues/2/comments", receipt))
        self.assertEqual(self.runs, [FLIP])
        self.assertEqual(d.receipt([comment(70, 8, receipt)], 10), ("A", d.timestamp("2026-01-07T00:00:00Z"), 70, 20))

    def test_several_waiting_cards_need_source_number(self):
        third = {"number": 3, "user": OWNER, "labels": [{"name": "plan:posted"}, {"name": "needs:decision"}]}
        self.extra[3] = (third, [comment(11, 1, PLAN, issue=3)])
        self.card()
        self.cards.append(comment(21, 2, next(b for m, p, b in self.writes if "/issues/3#" in b), issue=79))
        for n, text in ((50, "A"), (51, "#9 A")):
            with self.subTest(text=text):
                self.reply(n, 3, text)
                self.poll()
                [(method, path, body)] = self.writes
                self.assertEqual(body, "More than one decision is waiting (#2, #3). Start your reply with the issue, "
                                       f"like `#2 A` or `#2 your answer`.\n\n<!-- factory-note:v1:{n}:ambiguous -->")
                self.cards.append(comment(60 + n, 3, body, issue=79))
        self.reply(52, 4, "#3 a")
        self.poll()
        receipt = "Recorded your choice: A (2026-01-04T00:00:00Z).\n\n<!-- factory-answer:v1:11:21:inbox:52:A -->"
        self.assertEqual(self.writes[0], ("POST", "issues/3/comments", receipt))
        self.assertEqual([r[2] for r in self.runs], ["3"])
        self.cards[1].update(body=self.writes[1][2], updated_at="2026-01-04T00:00:00Z")
        third["labels"] = [{"name": "plan:posted"}, {"name": "decision:made"}]
        self.extra[3][1].append(comment(31, 4, receipt, issue=3))
        self.poll()
        self.assertEqual((self.writes, self.runs), ([], []))  # Stale bare "A" never answers #2 later.
        self.reply(53, 5, "👍🏽")
        self.poll()
        self.assertEqual(self.writes[0][1:], ("issues/2/comments", RECEIPT.format("B", "2026-01-05T00:00:00Z", 53, "B")
                                              .replace(":reaction:", ":inbox:")))
        self.assertEqual(self.runs, [FLIP])

    def test_written_answer_is_recorded_verbatim_and_collapses_the_card(self):
        # #228: owner replied "All shortcuts should run on locked phone"; it fit no option and was ignored.
        self.card()
        self.reply(50, 3, "x" * (d.CUSTOM_MAX + 1))
        self.reply(51, 3, "thanks <!-- sneaky -->")
        self.poll()
        self.assertEqual([b.split("\n\n")[-1] for _, _, b in self.writes],
                         ["<!-- factory-note:v1:50:long -->", "<!-- factory-note:v1:51:long -->"])
        self.cards += [comment(60 + i, 3, b, issue=79) for i, (_, _, b) in enumerate(self.writes)]
        self.reply(52, 4, "  All shortcuts should run on locked phone.\r\nIncluding the last-feed query.  ")
        self.poll()
        receipt = ("Recorded your answer (2026-01-04T00:00:00Z):\n\n> All shortcuts should run on locked phone.\n"
                   "> Including the last-feed query.\n\n<!-- factory-answer:v1:10:20:inbox:52:custom -->")
        self.assertEqual(self.writes, [("POST", "issues/2/comments", receipt),
                                       ("PATCH", "issues/comments/20",
                                        "✅ Decided: your own answer (2026-01-04)\n\n<!-- factory-decision:v2:10 -->")])
        self.assertEqual(self.runs, [FLIP])
        self.assertEqual(d.receipt([comment(70, 5, receipt)], 10), ("custom", d.timestamp("2026-01-04T00:00:00Z"), 70, 20))

    def test_written_answer_with_several_cards_needs_the_issue_number(self):
        third = {"number": 3, "user": OWNER, "labels": [{"name": "plan:posted"}, {"name": "needs:decision"}]}
        self.extra[3] = (third, [comment(11, 1, PLAN, issue=3)])
        self.card()
        self.cards.append(comment(21, 2, next(b for m, p, b in self.writes if "/issues/3#" in b), issue=79))
        self.reply(50, 3, "Use the bigger button")
        self.poll()
        [(_, _, note)] = self.writes
        self.assertTrue(note.endswith("<!-- factory-note:v1:50:ambiguous -->"))
        self.cards.append(comment(61, 3, note, issue=79))
        self.reply(51, 4, "#3 Use the bigger button")
        self.poll()
        self.assertEqual(self.writes[0][1:], ("issues/3/comments", "Recorded your answer (2026-01-04T00:00:00Z):\n\n"
                                              "> Use the bigger button\n\n<!-- factory-answer:v1:11:21:inbox:51:custom -->"))

    def test_one_reply_answers_several_cards_line_by_line(self):
        # Six cards open at once: one comment, one line per idea. Bad lines get one note; good lines still count.
        third = {"number": 3, "user": OWNER, "labels": [{"name": "plan:posted"}, {"name": "needs:decision"}]}
        self.extra[3] = (third, [comment(11, 1, PLAN, issue=3)])
        self.card()
        self.cards.append(comment(21, 2, next(b for m, p, b in self.writes if "/issues/3#" in b), issue=79))
        self.reply(50, 3, "#2 a\n\n  #3 C\n#9 B\n")
        self.poll()
        self.assertEqual(self.writes[0], ("POST", "issues/79/comments",
                                          "I couldn't use these lines: `#3 C`, `#9 B`. Waiting: #2, #3. Check the number "
                                          "and the letter, then send just those lines again.\n\n<!-- factory-note:v1:50:lines -->"))
        self.assertEqual(self.writes[1], ("POST", "issues/2/comments", RECEIPT.format("A", "2026-01-03T00:00:00Z", 50, "A")
                                          .replace(":reaction:", ":inbox:")))
        self.assertEqual([r[2] for r in self.runs], ["2"])
        self.cards.append(comment(60, 3, self.writes[0][2], issue=79))
        self.cards[0].update(body=self.writes[2][2], updated_at="2026-01-03T00:00:00Z")
        self.issue["labels"] = [{"name": "plan:posted"}, {"name": "decision:made"}]
        self.source.append(comment(30, 3, self.writes[1][2]))
        self.poll()
        self.assertEqual((self.writes, self.runs), ([], []))
        self.reply(51, 4, "#3 Use the bigger button\n#9 A")
        self.poll()
        self.assertEqual(self.writes[1][1:], ("issues/3/comments", "Recorded your answer (2026-01-04T00:00:00Z):\n\n"
                                              "> Use the bigger button\n\n<!-- factory-answer:v1:11:21:inbox:51:custom -->"))
        self.assertIn("`#9 A`", self.writes[0][2])

    def test_prose_lines_beside_numbered_answers_are_ignored(self):
        # #79 7884643717: "#478 A\n#483 A\n\n(coordinator note…)" was recorded as one written answer for #478.
        third = {"number": 3, "user": OWNER, "labels": [{"name": "plan:posted"}, {"name": "needs:decision"}]}
        self.extra[3] = (third, [comment(11, 1, PLAN, issue=3)])
        self.card()
        self.cards.append(comment(21, 2, next(b for m, p, b in self.writes if "/issues/3#" in b), issue=79))
        self.reply(50, 3, "#2 A\n#3 b\n\n(coordinator note: owner picked these in the form)")
        self.poll()
        self.assertEqual([w[1:] for w in self.writes if w[0] == "POST"], [
            ("issues/2/comments", RECEIPT.format("A", "2026-01-03T00:00:00Z", 50, "A").replace(":reaction:", ":inbox:")),
            ("issues/3/comments", "Recorded your choice: B (2026-01-03T00:00:00Z).\n\n"
                                  "<!-- factory-answer:v1:11:21:inbox:50:B -->")])
        self.assertEqual(d.per_line("#2 a\nthanks"), ["#2 a"])
        self.assertIsNone(d.per_line("#2 Use the bigger button\nand a label"))

    def test_plan_header_may_carry_a_title(self):
        # #284: "Factory plan (v1): QR invite, …" passed publishing but every decisions run skipped it (no card).
        self.source[0]["body"] = PLAN.replace("Factory plan (v1)\n", "Factory plan (v1): QR invite\n", 1)
        self.poll()
        self.assertEqual([p for _, p, _ in self.writes], ["issues/79/comments"])

    def test_prior_answers_list_recorded_choices_and_own_words_for_the_planner(self):
        self.source.append(comment(30, 3, RECEIPT.format("B", "2026-01-03T00:00:00Z", 6, "B")))
        third = {"number": 3, "user": OWNER, "labels": [{"name": "decision:made"}]}
        self.extra[3] = (third, [comment(11, 1, PLAN, issue=3), comment(31, 4, "Recorded your answer "
                                 "(2026-01-04T00:00:00Z):\n\n> Keep it local\n\n<!-- factory-answer:v1:11:21:inbox:9:custom -->",
                                 issue=3)])
        listed = f"repos/{REPO}/issues?state=all&labels=decision%3Amade&sort=updated&direction=desc&per_page=100"
        with patch.object(d, "api", side_effect=lambda path, paginate=False: [self.issue, third] if path == listed
                          else self.api(path, paginate)):
            text = d.prior_answers(REPO)
        self.assertEqual(text, "- #2: Which option? → B. Two\n- #3: Which option? → own words: Keep it local")

    def test_reply_written_before_another_cards_collapse_is_still_read(self):
        # #79, 2026-12-15: "#243 B" (12:00:51) was recorded and its card collapsed at 12:01:29, after
        # "#244 A but also …" (12:01:27) was written. The next run read only replies after the newest collapse.
        third = {"number": 3, "user": OWNER, "labels": [{"name": "plan:posted"}, {"name": "needs:decision"}]}
        self.extra[3] = (third, [comment(11, 1, PLAN, issue=3)])
        self.card()
        self.cards.append(comment(21, 2, next(b for m, p, b in self.writes if "/issues/3#" in b), issue=79))
        self.reply(52, 3, "#3 b")
        self.poll()
        self.assertEqual(self.writes[0][1], "issues/3/comments")
        self.cards[1].update(body=self.writes[1][2], updated_at="2026-01-04T00:00:00Z")
        third["labels"] = [{"name": "plan:posted"}, {"name": "decision:made"}]
        self.extra[3][1].append(comment(31, 4, self.writes[0][2], issue=3))
        self.reply(53, 3, "#2 A but also convert to growth later")
        self.poll()
        self.assertEqual(self.writes[0][1:], ("issues/2/comments", "Recorded your answer (2026-01-03T00:00:00Z):\n\n"
                                              "> A but also convert to growth later\n\n"
                                              "<!-- factory-answer:v1:10:20:inbox:53:custom -->"))
        self.cards[0].update(body=self.writes[1][2], updated_at="2026-01-05T00:00:00Z")
        self.issue["labels"] = [{"name": "plan:posted"}, {"name": "decision:made"}]
        self.source.append(comment(30, 5, self.writes[0][2]))
        # Nothing waiting: a late answer to a decided card stays quiet; an unknown `#N` gets a note, never silence.
        # Old history (before the newest collapse) is not re-noted.
        self.reply(54, 6, "#2 C")
        self.reply(55, 6, "#9 A")
        self.reply(56, 1, "#8 A")
        self.poll()
        self.assertEqual(self.writes, [("POST", "issues/79/comments", "No decision is waiting for #9. Check the number "
                                        "on the card.\n\n<!-- factory-note:v1:55:none -->")])
        self.assertEqual(self.runs, [])

    def test_answer_words_parse_case_insensitively(self):
        for text, expected in (("b", (None, "B")), (" OK ", (None, "recommendation")), ("Yes", (None, "recommendation")),
                               ("👎", (None, "hold")), ("#205 e", (205, "E")), ("?", (None, "question")),
                               ("A please", (None, "custom")), ("f", (None, "custom")), ("#228 Run it locked", (228, "custom")),
                               ("#0 A", (None, "custom")), ("", None), ("  ", None)):
            self.assertEqual(d.parse_answer(text), expected, text)

    def test_existing_receipt_migrates_without_rewrites_and_unparks_only_a_decision_park(self):
        self.source += [comment(21, 2, "Decision: https://github.com/old/name/issues/79#issuecomment-20\n\n"
                                       "<!-- factory-inbox:v1:10:79:20 -->"),
                        comment(22, 3, RECEIPT.format("A", "2026-01-03T00:00:00Z", 4, "A"))]
        self.cards.append(comment(20, 2, "✅ Decided: A (2026-01-03)\n\n<!-- factory-decision:v2:10 -->", issue=79)
                          | {"updated_at": "2026-01-03T00:00:00Z"})
        self.issue["labels"].append({"name": "factory:parked"})
        self.poll()
        self.assertEqual((self.writes, self.runs), ([], [FLIP]))
        self.poll(parked_for=10)
        self.assertEqual(self.runs, [("api", "--method", "DELETE", f"repos/{REPO}/issues/2/labels/factory%3Aparked"), FLIP])

    def test_command_era_decision_without_receipt_is_asked_again_on_a_card(self):
        self.source += [comment(11, 2, "Which option?\n\n<!-- factory-decision:v2:10 -->"), comment(12, 3, "/decide A", OWNER)]
        self.issue["labels"] = [{"name": "plan:posted"}, {"name": "decision:made"}]
        self.poll()
        self.assertEqual([w[1] for w in self.writes], ["issues/79/comments"])
        self.assertEqual(self.runs, [("issue", "edit", "2", "--repo", REPO, "--add-label", "needs:decision",
                                      "--remove-label", "decision:made")])
        self.issue["labels"].append({"name": "factory:parked"})
        self.poll()
        self.assertEqual((self.writes, self.runs), ([], []))

    def test_bad_record_warns_and_halt_writes_nothing(self):
        self.source.append(comment(11, 2, RECEIPT.format("A", "2026-01-02T00:00:00Z", 4, "A") + "\nedited"))
        with patch("builtins.print") as printed:
            self.poll()
        printed.assert_called_once_with("::warning::Decision skipped for issue #2.")
        self.assertEqual((self.writes, self.runs), ([], []))
        self.source.pop()
        self.inbox["labels"] = [{"name": "factory:halt"}]
        self.poll()
        self.assertEqual((self.writes, self.runs), ([], []))


if __name__ == "__main__":
    unittest.main()
