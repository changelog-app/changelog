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
        self.source, self.cards, self.reactions = [comment(10, 1, PLAN)], [], []

    def api(self, path, paginate=False):
        if path.endswith("/reactions?per_page=100"):
            return self.reactions
        root = f"repos/{REPO}/issues"
        return {f"{root}/79": self.inbox, f"{root}?state=open&per_page=100": [self.issue],
                f"{root}/79/comments?per_page=100": self.cards, f"{root}/2/comments?per_page=100": self.source}[path]

    def poll(self, parked_for=None):
        self.writes, self.runs = [], []
        with patch.object(d, "api", side_effect=self.api), patch.object(d, "metric"), \
                patch.object(d, "write_json", side_effect=lambda p, m, b: self.writes.append((m, p.split("/", 3)[3], b["body"]))), \
                patch.object(d, "run", side_effect=lambda *args: self.runs.append(args)), \
                patch.object(d.parking, "decision_event", return_value=parked_for), \
                patch.object(d.sys, "argv", ["decisions", "reconcile"]):
            d.main()

    def test_card_then_latest_owner_emoji_records_one_final_receipt(self):
        self.poll()
        [(method, path, body)] = self.writes
        self.assertEqual((method, path), ("POST", "issues/79/comments"))
        self.assertEqual(body, "@fixture-owner Which option?\n\n🚀 A. One\n🎉 B. Two\n👍 Recommendation: B\n\nReact to answer.\n\n"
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
