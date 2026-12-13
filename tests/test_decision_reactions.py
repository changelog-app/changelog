import unittest
from datetime import datetime, timezone
from unittest.mock import patch

from scripts.factory.decision_reactions import select


class DecisionReactionTests(unittest.TestCase):
    def setUp(self):
        self.brief_time = datetime(2026, 1, 1, tzinfo=timezone.utc)

    def reaction(self, content, time, *, user="kivarsha", reaction_id=1):
        return {"content": content, "created_at": time, "id": reaction_id, "user": {"login": user}}

    def test_latest_owner_reaction_wins(self):
        reactions = [
            self.reaction("rocket", "2026-01-02T00:00:00Z"),
            self.reaction("hooray", "2026-01-03T00:00:00Z", reaction_id=2),
            self.reaction("-1", "2026-01-04T00:00:00Z", user="outsider"),
            self.reaction("eyes", "2026-01-05T00:00:00Z"),
        ]
        self.assertEqual(select(reactions, self.brief_time, 2), ("B", 2, "hooray"))

    def test_recommendation_hold_question_and_invalid_option(self):
        for content, expected in (("+1", "recommendation"), ("-1", "hold"),
                                  ("confused", "question"), ("heart", "invalid")):
            with self.subTest(content=content):
                reaction = self.reaction(content, "2026-01-02T00:00:00Z")
                self.assertEqual(select([reaction], self.brief_time, 2)[0], expected)

    def test_configured_owner_reaction_not_default_owner(self):
        reactions = [
            self.reaction("rocket", "2026-01-02T00:00:00Z", user="factory-lead"),
            self.reaction("hooray", "2026-01-03T00:00:00Z", reaction_id=2),
        ]
        with patch.dict("os.environ", FACTORY_OWNER_LOGIN="Factory-Lead"):
            self.assertEqual(select(reactions, self.brief_time, 2), ("A", 1, "rocket"))

    def test_same_timestamp_is_ambiguous(self):
        first = self.reaction("rocket", "2026-01-02T00:00:00Z")
        second = self.reaction("hooray", "2026-01-02T00:00:00Z", reaction_id=2)
        self.assertEqual(select([first, second], self.brief_time, 2)[0], "ambiguous")

    def test_old_or_malformed_reactions_never_authorize(self):
        self.assertIsNone(select([self.reaction("rocket", "2025-12-31T23:59:59Z")],
                                 self.brief_time, 2))
        self.assertEqual(select([self.reaction("rocket", "2026-01-01T00:00:00Z")],
                                self.brief_time, 2)[0], "A")
        with self.assertRaises(ValueError):
            select([self.reaction("rocket", "bad")], self.brief_time, 2)


if __name__ == "__main__":
    unittest.main()
