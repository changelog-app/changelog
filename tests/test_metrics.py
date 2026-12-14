import json
import os
import unittest
from unittest.mock import patch
from datetime import datetime, timezone

from scripts.factory import metrics
from tests.factory_fixtures import REPO
from tests.test_planner import example


START, END = "2026-12-11T00:00:00Z", "2026-12-14T00:00:00Z"
NOW = datetime.fromisoformat(END)
OWNER = {"login": "fixture", "id": 101, "type": "User"}
OTHER = {"login": "another", "id": 102, "type": "User"}
COORD = {"login": "operator", "id": 103, "type": "User"}
BOT = {"login": "github-actions[bot]", "id": metrics.BOT_ID, "type": "Bot"}


def comment(key, body, *, number=15, actor=OWNER, stamp=START):
    return {"id": key, "body": body, "user": actor, "created_at": stamp, "updated_at": stamp,
            "issue_url": f"https://api.github.com/repos/{REPO}/issues/{number}"}


class MetricsTests(unittest.TestCase):
    def setUp(self):
        env = patch.dict(os.environ, FACTORY_OWNER_LOGIN="fixture", FACTORY_ALLOWED_AUTHORS='["operator"]')
        env.start()
        self.addCleanup(env.stop)
        self.dispatch = {"total_count": 0, "workflow_runs": []}
        self.events, self.comments, self.reviews = [], [], []
        self.issue = {"number": 15}

    def read(self, path, *, paginate=False):
        if not paginate:
            if path == "users/fixture":
                return OWNER
            if path == "users/operator":
                return COORD
            self.assertIn("/actions/runs?", path)
            return self.dispatch
        if "/issues?" in path:
            self.assertIn("state=all", path)
            self.assertIn("since=2026-12-10T23%3A59%3A59", path)
            return [self.issue]
        if "/issues/15/events?" in path:
            return self.events
        if "/issues/comments?" in path:
            return self.comments
        self.assertIn("/pulls/comments?", path)
        return self.reviews

    def count(self):
        with patch.object(metrics, "api", side_effect=self.read):
            return metrics.recent_interventions(REPO, NOW)

    def test_dispatch_count_never_turns_incomplete_or_ambiguous_evidence_into_zero(self):
        now = datetime(2026, 12, 14, tzinfo=timezone.utc)
        user = {"event": "workflow_dispatch", "path": ".github/workflows/factory-controller.yml",
                "id": 40, "actor": {"type": "User", "id": 10}}
        bot = user | {"id": 41, "actor": {"type": "Bot", "id": metrics.BOT_ID}}
        for total, runs, expected in [(2, [user, bot], 1), (2, [bot], None), (1001, [], None),
                                      (1, [bot | {"actor": {"type": "Bot", "id": 9}}], None), (0, [], 0)]:
            with self.subTest(total=total), patch.object(metrics, "api", return_value={"total_count": total,
                                                                                       "workflow_runs": runs}) as get:
                self.assertEqual(metrics.recent_human_dispatches("example/project", now), expected)
                self.assertIn("2026-12-11T00%3A00%3A00Z..2026-12-13T23%3A59%3A59Z", get.call_args.args[0])

    def test_counts_only_in_window_owner_and_coordinator_including_removed_labels_and_assignees(self):
        self.dispatch = {"total_count": 2, "workflow_runs": [
            {"id": k, "event": "workflow_dispatch", "created_at": START, "actor": actor}
            for k, actor in enumerate([OWNER, OTHER], 1)]}
        self.events = [{"id": k, "event": event, "actor": actor, "assignee": OTHER, "created_at": stamp}
                       for k, (event, actor, stamp) in enumerate([
                           ("assigned", OWNER, START), ("unassigned", COORD, START), ("labeled", BOT, START),
                           ("unlabeled", COORD, START), ("labeled", OWNER, END)], 1)]
        self.comments = [comment(31, "reply"), comment(32, "reply", actor=OTHER),
                         comment(33, "reply", stamp="2026-12-10T23:59:59Z")]
        self.reviews = [comment(34, "review", actor=COORD)]
        self.assertEqual(self.count(), 6)

    def test_exempts_only_verified_original_controller_assignment(self):
        self.events = [{"id": 1, "event": "assigned", "actor": OWNER, "created_at": START,
                        "assignee": {"id": 198982749}}]
        with patch.object(metrics, "assigned", return_value=205) as run:
            self.assertEqual(self.count(), 0)
            run.assert_called_once_with(REPO, 15, datetime.fromisoformat(START))
            self.events.append(self.events[0] | {"id": 2, "event": "unassigned"})
            self.assertEqual(self.count(), 2)
        self.events.pop()
        with patch.object(metrics, "assigned", return_value=None):
            self.assertEqual(self.count(), 1)

    def test_bad_evidence_never_returns_zero(self):
        for broken in (None, {}, [{"id": True}], [{"event": "", "id": 2}],
                       [{"id": 1, "event": "labeled", "created_at": START, "actor": None}],
                       [{"id": 1, "event": "labeled", "created_at": START, "actor": OWNER | {"id": 12}}]):
            with self.subTest(events=broken):
                self.events = broken
                self.assertIsNone(self.count())
        self.events = []
        self.assertEqual(self.count(), 0)
        with patch.object(metrics, "api", side_effect=RuntimeError):
            self.assertIsNone(metrics.recent_interventions(REPO, NOW))
        with patch.dict(os.environ, FACTORY_ALLOWED_AUTHORS="null"):
            self.assertIsNone(self.count())

    def test_edits_in_window_use_editor_not_original_author(self):
        row = comment(18, "edited", actor=BOT, stamp="2026-12-01T00:00:00Z") | {"updated_at": START, "node_id": "c1"}
        self.comments = [row]
        for editor, expected in ((COORD, 1), (BOT, 0), (None, None)):
            actor = {"__typename": editor["type"], "login": editor["login"], "databaseId": editor["id"]} if editor else None
            edits = {"totalCount": 1, "pageInfo": {"hasNextPage": False}, "nodes": [
                {"id": "e1", "editedAt": START, "editor": actor}]}
            with self.subTest(editor=editor), patch.object(metrics, "run", return_value=json.dumps(
                {"data": {"node": {"updatedAt": START, "userContentEdits": edits}}})):
                self.assertEqual(self.count(), expected)

    def test_submitted_review_bodies_count_once_separately_from_inline_comments(self):
        self.issue["pull_request"] = {}
        self.events = [{"event": "reviewed"}]  # Review submission has its own timestamp, not created_at.
        self.reviews = [comment(21, "inline reply", actor=COORD)]
        author = {"__typename": "User", "login": OWNER["login"], "databaseId": OWNER["id"]}
        review = dict(state="COMMENTED", submittedAt=START, body="Review summary", author=author, lastEditedAt=None)
        first = [review | {"id": "r1"}, review | {"id": "r2", "body": ""},
                 review | {"id": "r3", "submittedAt": END}, {"id": "r4", "state": "PENDING"}]
        second = [review | {"id": "r5", "state": "CHANGES_REQUESTED"},
                  review | {"id": "r6", "author": author | {"login": OTHER["login"], "databaseId": OTHER["id"]}}]
        def page(rows, more):
            return json.dumps({"data": {"repository": {"pullRequest": {"reviews": {
                "nodes": rows, "totalCount": 6, "pageInfo": {"hasNextPage": more, "endCursor": "next"}}}}}})
        with patch.object(metrics, "run", side_effect=[page(first, True), page(second, False)]) as fetch:
            self.assertEqual(self.count(), 3)
            self.assertIn("cursor=next", fetch.call_args.args)
        with patch.object(metrics, "run", return_value=page(first, False)):
            self.assertIsNone(self.count())
        self.events = [{"event": "assigned", "id": 8, "assignee": OTHER}]  # Relevant event still needs its timestamp.
        with patch.object(metrics, "run", side_effect=[page(first, True), page(second, False)]):
            self.assertIsNone(self.count())

    def test_decision_exception_binds_immutable_owner_command_to_exact_card_and_plan(self):
        data = example() | dict(decision_needed=True, question="Which option?", options=["One", "Two"], recommendation="One")
        plan = comment(5, "Factory plan (v1)\n- [ ] Architecture/simplicity: review\n"
                       "- [ ] Design/accessibility: review\n- [ ] Security/privacy: review\n"
                       "- [ ] Test: review\n```json\n" + json.dumps(data) + "\n```", actor=BOT)
        parsed, _ = metrics.decisions.verified_plan(REPO, 15, [plan])
        card = comment(6, metrics.decision_inbox.card_body(REPO, 15, parsed, 5), number=79, actor=BOT)
        binding = comment(7, metrics.decision_inbox.source_body(REPO, 79, 5, 6), actor=BOT)
        for body, number, actor, expected in [("/decide #15 A", 79, OWNER, 0), ("/decide A", 15, OWNER, 0),
                                              ("/decide #15 C", 79, OWNER, 1), ("/decide #15 A", 16, OWNER, 1),
                                              ("/decide #15 A", 79, COORD, 1), ("other", 79, OWNER, 1)]:
            row = comment(8, body, number=number, actor=actor, stamp="2026-12-12T00:00:00Z")
            self.comments = [row]
            with self.subTest(body=body, number=number, actor=actor), \
                    patch.object(metrics.decision_inbox, "find_inbox", return_value={"number": 79}), \
                    patch.object(metrics.decisions, "comments", side_effect=lambda _, n: (
                        [card] if n == 79 else [plan, binding]) + ([row] if number == n else [])):
                self.assertEqual(self.count(), expected)
