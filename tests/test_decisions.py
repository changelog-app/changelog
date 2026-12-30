from datetime import datetime, timedelta, timezone
import json
import os
import unittest
from unittest.mock import patch

from scripts.factory import decisions as d

REPO = "example/changelog"
OWNER = {"login": "fixture-owner", "id": 7}
BOT = {"id": d.BOT_ID}
DATA = {**dict.fromkeys(("architecture", "design", "security", "test"), "Verify."), "risk": "high",
        "decision_needed": True, "question": "Which option?", "options": ["One — fast", "Two — safe"], "recommendation": "B",
        "decision_class": "privacy", "context": "Sync moves notes off the phone.\nOne keeps them local; Two uploads them."}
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
    """Owner 2026-12-22: no #79 hub; the ask and its answer live on the idea."""

    def setUp(self):
        self.issue = {"number": 2, "user": OWNER, "labels": [{"name": "plan:posted"}, {"name": "needs:decision"}]}
        self.source, self.reactions, self.extra = [comment(10, 1, PLAN)], [], {}

    def api(self, path, paginate=False):
        if path.endswith("/reactions?per_page=100"):
            return self.reactions
        root = f"repos/{REPO}/issues"
        extra = {f"{root}/{n}/comments?per_page=100": source for n, (_, source) in self.extra.items()}
        return {f"{root}?state=open&per_page=100": [self.issue, *(i for i, _ in self.extra.values())],
                f"{root}/2/comments?per_page=100": self.source, **extra}[path]

    def poll(self, parked_for=None):
        self.writes, self.runs = [], []
        with patch.object(d, "api", side_effect=self.api), \
                patch.object(d, "write_json", side_effect=lambda p, m, b: self.writes.append((m, p.split("/", 3)[3], b["body"]))), \
                patch.object(d, "run", side_effect=lambda *args: self.runs.append(args)), \
                patch.object(d.parking, "decision_event", return_value=parked_for), \
                patch.object(d, "remind", return_value=[]), \
                patch.object(d.sys, "argv", ["decisions", "reconcile"]):
            d.main()

    def card(self):
        self.poll()
        [(method, path, body)] = self.writes
        self.assertEqual((method, path), ("POST", "issues/2/comments"))
        self.source.append(comment(20, 2, body))
        return self.source[-1]

    def reply(self, n, day, text, user=OWNER):
        self.source.append(comment(n, day, text, user=user))

    def test_verified_factory_idea_gets_a_card_and_an_unverified_one_does_not(self):
        # #303: plan:posted + needs:decision since 11:14Z, no card: reconcile admitted allowlisted authors only.
        from tests.test_autonomy import red_idea
        idea = red_idea(number=2)
        self.issue = idea | {"labels": idea["labels"] + [{"name": "plan:posted"}, {"name": "needs:decision"}]}
        self.poll()
        self.assertEqual([(method, path) for method, path, _ in self.writes], [("POST", "issues/2/comments")])
        self.issue["title"] = "Something else"
        self.poll()
        self.assertEqual(self.writes, [])
        self.issue["user"] = {}
        with patch("builtins.print") as printed:
            self.poll()  # Unreadable: skipped with a warning, never a card.
        self.assertEqual(self.writes, [])
        printed.assert_called_once()

    def test_card_on_the_idea_carries_context_then_latest_owner_emoji_records_one_receipt(self):
        card = self.card()
        self.assertEqual(card["body"], "Which option?\n\nSync moves notes off the phone.\n"
                                       "One keeps them local; Two uploads them.\n\nA. One — fast\nB. Two — safe\n"
                                       "Recommendation: B\n\nReply here with a letter, `ok` for the recommendation, "
                                       "or your own words.\n\n<!-- factory-decision:v3:10 -->")
        self.assertEqual(self.runs, [])  # Already needs:decision.
        # Pre-card, out-of-range, outsider and tied answers all wait.
        self.reactions[:] = [reaction(1, 1, "rocket"), reaction(2, 3, "heart"), reaction(3, 4, "rocket", {"login": "x"}),
                             reaction(4, 4, "rocket"), reaction(5, 4, "hooray")]
        self.poll()
        self.assertEqual((self.writes, self.runs), ([], []))
        self.reactions.append(reaction(6, 5, "+1"))
        self.poll()
        receipt = RECEIPT.format("B", "2026-01-05T00:00:00Z", 6, "B")
        self.assertEqual(self.writes, [("POST", "issues/2/comments", receipt),
                                       ("PATCH", "issues/comments/20", "✅ Decided: B (2026-01-05)\n\n<!-- factory-decision:v3:10 -->")])
        self.assertEqual(self.runs, [FLIP])
        self.source.append(comment(30, 6, receipt))
        card.update(body=self.writes[1][2], updated_at="2026-01-06T00:00:00Z")
        self.issue["labels"] = [{"name": "plan:posted"}, {"name": "decision:made"}]
        self.reactions.append(reaction(7, 7, "rocket"))
        self.reply(40, 7, "C")
        self.poll()
        self.assertEqual((self.writes, self.runs), ([], []))

    def test_owner_reply_on_the_idea_records_receipt_after_hold_question_and_bad_letter_notes(self):
        self.reply(15, 1, "A")  # Before the card: not an answer.
        self.card()
        self.reply(50, 3, "no")
        self.reply(51, 3, "?", user={"login": "someone", "id": 9})  # Not the owner.
        self.poll()
        self.assertEqual(self.writes, [("POST", "issues/2/comments", "On hold. This stays paused until you reply with a "
                                        "letter.\n\n<!-- factory-note:v1:50:hold -->")])
        self.source.append(comment(60, 3, self.writes[0][2]))
        self.reply(52, 4, "?")
        self.reply(53, 4, "e")
        self.poll()
        self.assertEqual(self.writes, [
            ("POST", "issues/2/comments", "Paused. Ask your question here, then reply with a letter.\n\n"
                                          "<!-- factory-note:v1:52:question -->"),
            ("POST", "issues/2/comments", "This decision only has options A, B.\n\n<!-- factory-note:v1:53:option -->")])
        self.source += [comment(61 + i, 4, b) for i, (_, _, b) in enumerate(self.writes)]
        self.reply(54, 5, "a.")
        self.poll()
        self.assertEqual(self.writes, [
            ("POST", "issues/2/comments", "Recorded your choice: A (2026-01-05T00:00:00Z).\n\n"
                                          "<!-- factory-answer:v1:10:20:source:54:A -->"),
            ("PATCH", "issues/comments/20", "✅ Decided: A (2026-01-05)\n\n<!-- factory-decision:v3:10 -->")])
        self.assertEqual(self.runs, [FLIP])

    def test_written_answer_is_recorded_verbatim_and_a_too_long_one_gets_a_note(self):
        self.card()
        self.reply(50, 3, "x" * (d.CUSTOM_MAX + 1))
        self.poll()
        self.assertEqual(self.writes[0][2].split("\n\n")[-1], "<!-- factory-note:v1:50:long -->")
        self.assertEqual(len(self.writes), 1)
        self.source.append(comment(60, 3, self.writes[0][2]))
        self.reply(51, 4, "Keep notes local,\r\nbut sync the timeline")
        self.poll()
        self.assertEqual(self.writes[0], ("POST", "issues/2/comments", "Recorded your answer (2026-01-04T00:00:00Z):\n\n"
                                          "> Keep notes local,\n> but sync the timeline\n\n"
                                          "<!-- factory-answer:v1:10:20:source:51:custom -->"))
        self.assertEqual(self.writes[1][1:], ("issues/comments/20", "✅ Decided: your own answer (2026-01-04)\n\n"
                                              "<!-- factory-decision:v3:10 -->"))
        self.source.append(comment(70, 5, self.writes[0][2]))
        self.assertEqual(d.receipt(self.source, 10)[:2], ("custom", d.timestamp("2026-01-04T00:00:00Z")))

    def test_a_factory_note_is_no_answer_and_a_too_long_one_keeps_the_question_open(self):
        # #884: his answer was too long, and the factory's note 19 s later was recorded as his.
        self.card()
        self.reply(50, 3, "Always show a number. " * 60)
        self.reply(51, 3, "Decided by factory: the files go into docs first.")
        self.reply(52, 3, "And one more thing: keep the colors.")  # He doesn't know yet that the first one wasn't recorded.
        self.poll()
        [(_, path, told)] = self.writes
        self.assertEqual((path, told.split("\n\n")[-1], self.runs), ("issues/2/comments", "<!-- factory-note:v1:50:long -->", []))
        self.source.append(comment(60, 3, told))
        self.reply(53, 4, "Summary for the build, all decisions in one place.")
        self.poll()
        self.assertEqual((self.writes, self.runs), ([], []))
        self.reply(54, 5, "Always show a number.")
        self.reply(55, 6, "Decided by factory: a later note changes nothing.")
        self.poll()
        self.assertIn("\n\n> Always show a number.\n\n<!-- factory-answer:v1:10:20:source:54:custom -->", self.writes[0][2])

    def test_a_too_long_answer_counts_as_the_letter_it_clearly_starts_with(self):
        rest = "Under the 1st percentile it shows a number. Tests compare both. " * 20
        said = "Owner, 2026-12-29 (from chat):"
        for text, letter in ((f"B. {rest}", "B"), (f"**B.** {rest}", "B"), (f"**A**: {rest}", "A"), (f"**A:** {rest}", "A"),
                             (f"B\r\n\r\n{rest}", "B"), (f"{said} B. {rest}", "B"), (f"{said}\n\n**B.** {rest}", "B"),
                             (f"A longer line. {rest}", None), (f"B is wrong. {rest}", None), (f"I take B. {rest}", None),
                             (f"A. and B. are both wrong. {rest}", None), (f"A. Too slow.\nB. Too big.\n{rest}", None), (rest, None),
                             (f"B. No wait, take A instead. {rest}", None), (f"B. Or A, if cheaper. {rest}", None), (f"B. Should it be A? {rest}", None),
                             (f"B. No. A is better. {rest}", None), (f"B. {rest} A test compares both.", None)):  # An article, but who can tell.
            with self.subTest(text[:50]):
                self.assertEqual(d.led(text), letter)
        self.card()
        self.reply(50, 3, f"{said}\n\n**B.** {rest}")
        self.reply(51, 3, "Decided by factory: the files go into docs first.")
        self.poll()
        self.assertEqual(self.writes[0][2], "Recorded your choice: B (2026-01-03T00:00:00Z).\n\n<!-- factory-answer:v1:10:20:source:50:B -->")
        self.source[-2] = comment(50, 3, "**B.** Yes, but keep the colors.", OWNER)  # Short enough: his words are recorded with it.
        self.poll()
        self.assertIn("\n\n> **B.** Yes, but keep the colors.\n\n", self.writes[0][2])

    def test_plan_header_may_carry_a_title(self):
        # #284: "Factory plan (v1): QR invite, …" passed publishing but every decisions run skipped it (no card).
        self.source[0]["body"] = PLAN.replace("Factory plan (v1)\n", "Factory plan (v1): QR invite\n", 1)
        self.poll()
        self.assertEqual([p for _, p, _ in self.writes], ["issues/2/comments"])

    def test_plan_without_context_points_at_the_plan(self):
        legacy = {k: v for k, v in DATA.items() if k not in ("context", "decision_class")}
        self.source[0]["body"] = PLAN.replace(json.dumps(DATA), json.dumps(legacy))
        self.poll()
        self.assertIn("\n\nWhat is being built and why: the factory plan above.\n\n", self.writes[0][2])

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
        self.assertEqual(text, "- #2: Which option? → B. Two — safe\n- #3: Which option? → own words: Keep it local")

    def test_answer_words_parse_case_insensitively(self):
        for text, expected in (("b", "B"), (" OK ", "recommendation"), ("Yes", "recommendation"), ("👎", "hold"),
                               ("e", "E"), ("?", "question"), ("B.", "B"), ("A please", "custom"), ("f", "custom"),
                               ("#228 A", "custom"), ("", None), ("  ", None),
                               # Owner 2026-12-24: his chat answer, posted for him. This one suffix, once, exactly.
                               ("B (from chat)", "B"), ("ok (from chat)\n", "recommendation"), ("B (From chat)", "custom"),
                               ("B(from chat)", "custom"), ("B (from chat) (from chat)", "custom"), ("B (from email)", "custom")):
            self.assertEqual(d.parse_answer(text), expected, text)

    def test_hub_era_receipt_migrates_without_rewrites_and_unparks_only_a_decision_park(self):
        self.source += [comment(21, 2, "Decision: https://github.com/old/name/issues/79#issuecomment-20\n\n"
                                       "<!-- factory-inbox:v1:10:79:20 -->"),
                        comment(22, 3, RECEIPT.format("A", "2026-01-03T00:00:00Z", 4, "A"))]
        self.issue["labels"].append({"name": "factory:parked"})
        self.poll()
        self.assertEqual((self.writes, self.runs), ([], [FLIP]))
        self.poll(parked_for=10)
        self.assertEqual(self.runs, [("api", "--method", "DELETE", f"repos/{REPO}/issues/2/labels/factory%3Aparked"), FLIP])

    def test_command_era_decision_without_receipt_is_asked_again_on_a_card(self):
        self.source += [comment(11, 2, "Which option?\n\n<!-- factory-decision:v2:10 -->"), comment(12, 3, "/decide A", OWNER)]
        self.issue["labels"] = [{"name": "plan:posted"}, {"name": "decision:made"}]
        self.poll()
        self.assertEqual([w[:2] for w in self.writes], [("POST", "issues/2/comments")])
        self.assertTrue(self.writes[0][2].endswith("<!-- factory-decision:v3:10 -->"))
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
        self.issue["labels"].append({"name": "factory:halt"})
        self.poll()
        self.assertEqual((self.writes, self.runs), ([], []))


if __name__ == "__main__":
    unittest.main()


class ReminderTests(unittest.TestCase):
    """Owner 2026-12-23 02:35Z: asks post without a mention; one ping after 24 h unanswered, never repeated."""

    def setUp(self):
        self.enterContext(patch.dict(os.environ, FACTORY_OWNER_LOGIN=OWNER["login"]))
        self.now = datetime(2026, 12, 23, 12, tzinfo=timezone.utc)
        self.items = [{"number": 5, "labels": [{"name": "needs:decision"}]}]
        self.events = {5: [{"event": "labeled", "id": 900, "created_at": "2026-12-22T11:00:00Z",
                            "label": {"name": "needs:decision"}},
                           {"event": "labeled", "id": 901, "created_at": "2026-12-22T10:00:00Z",
                            "label": {"name": "plan:posted"}}]}
        self.comments = {5: [comment(1, 1, "Which option?\n\n<!-- factory-decision:v3:1 -->", issue=5),
                             comment(2, 1, "earlier thought", OWNER, issue=5)]}

    def api(self, path, paginate=False):
        path = path.removeprefix(f"repos/{REPO}/")
        if path == "issues?state=open&labels=needs%3Adecision&per_page=100":
            return self.items
        n = int(path.split("/")[1])
        return self.events[n] if "/timeline?" in path else self.comments[n]

    def remind(self, now=None):
        writes = []
        def write(path, method, body):
            writes.append(body["body"])
            self.comments[5].append({"id": 99, "user": BOT, "body": body["body"], "created_at": "2026-12-23T12:00:00Z"})
        with patch.object(d, "api", side_effect=self.api), patch.object(d, "write_json", side_effect=write):
            return d.remind(REPO, now or self.now), writes

    def test_one_ping_per_ask_after_a_day_unanswered(self):
        self.assertEqual(self.remind(self.now - timedelta(hours=2)), ([], []))  # 23 h: not yet.
        pinged, writes = self.remind()
        self.assertEqual(pinged, [5])
        self.assertTrue(writes[0].startswith("@fixture-owner This has waited a day for your decision."))
        self.assertTrue(writes[0].endswith("<!-- factory-ask-reminder:v1:900 -->"))
        self.assertEqual(self.remind(self.now + timedelta(days=3)), ([], []))  # Never repeated.
        self.events[5].append({"event": "labeled", "id": 950, "created_at": "2026-12-23T12:30:00Z",
                               "label": {"name": "needs:decision"}})  # A new ask on the same item.
        self.assertEqual(self.remind(self.now + timedelta(days=2))[0], [5])

    def test_an_owner_reply_since_the_ask_means_no_ping(self):
        self.comments[5].append(comment(3, 1, "?", OWNER, issue=5) | {"created_at": "2026-12-22T15:00:00Z"})
        self.assertEqual(self.remind(), ([], []))
        self.comments[5][-1]["body"] = "Decided by factory: the files go into docs first."  # Not a word from him.
        self.assertEqual(self.remind()[0], [5])
