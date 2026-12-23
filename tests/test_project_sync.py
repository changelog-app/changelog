import unittest
from datetime import datetime, timedelta, timezone
from subprocess import CompletedProcess
from unittest.mock import patch

from scripts.factory import project_sync as ps

NOW = datetime(2026, 12, 20, 12, tzinfo=timezone.utc)
FIELDS = {name: {"id": f"F_{i}", "databaseId": i, "options": [{"id": f"O_{o}", "name": o} for o in (opts or [])]}
          for i, (name, _, opts) in enumerate(ps.FIELDS)}
FIELDS["Shipped week"]["configuration"] = {"iterations": [{"id": "it2", "startDate": "2026-12-21"}],
                                           "completedIterations": [{"id": "it1", "startDate": "2026-12-14"}]}


def rec(**kw):
    base = {"stage": "Shipped", "kind": "Idea", "filed": NOW - timedelta(days=2), "design_approved": None,
            "planned": NOW - timedelta(days=1, hours=20), "build_started": NOW - timedelta(days=1),
            "pr_opened": NOW - timedelta(hours=20), "merged": NOW - timedelta(hours=2), "testflight": None,
            "build": None, "rounds": 3, "red": 1, "mac": 140, "lead_h": 46.04, "prs": [7], "closed": None}
    return base | kw


def item(n, **kw):
    return {"n": n, "pr": False, "idea": True, "state": "open", "labels": [], "updated": "2026-12-19T00:00:00Z"} | kw


class ValuesTests(unittest.TestCase):
    def test_shipped_idea_values_and_blank_numbers_without_a_pr(self):
        v = ps.values(rec(testflight=NOW, build=2301), FIELDS, NOW)
        self.assertEqual((v["Stage"], v["Merged"], v["Until"], v["Lead time (h)"], v["TestFlight build"],
                          v["Shipped week"]), ("Shipped", "2026-12-20", "2026-12-20", 46.0, "2301", "it1"))
        v = ps.values(rec(stage="Planned", merged=None, lead_h=None, prs=[], rounds=0, red=0, mac=0), FIELDS, NOW)
        self.assertEqual((v["CI rounds"], v["Mac minutes"], v["Until"], v["Shipped week"]), (None, None, "2026-12-20", None))
        shelved = ps.values(rec(stage="Shelved", merged=None, closed=NOW - timedelta(days=1)), FIELDS, NOW)
        self.assertEqual(shelved["Until"], "2026-12-19")

    def test_changes_write_only_differences_and_reject_free_text(self):
        want = {"Stage": "Fixing", "Red rounds": 2, "Lead time (h)": 10.0, "Merged": None, "TestFlight build": None}
        have = {"Stage": "In CI", "Red rounds": 2.0, "Lead time (h)": 10.04, "Merged": "2026-12-19"}
        ops = ps.changes("I_1", want, have, FIELDS)
        self.assertEqual(len(ops), 2)
        self.assertIn('singleSelectOptionId:"O_Fixing"', ops[0])
        self.assertNotIn("value:", ops[1])
        with self.assertRaises(ValueError):
            ps.changes("I_1", {"TestFlight build": "12 }){x}"}, {}, FIELDS)

    def test_writes_batch_updates_and_clears(self):
        ops = ps.changes("I_1", {"Stage": "Fixing", "Merged": None}, {"Merged": "2026-12-19"}, FIELDS) * 15
        with patch.object(ps, "graphql", return_value={}) as gql, patch.object(ps, "PAUSE", 0):
            ps.write("P_1", ops)
        self.assertEqual(gql.call_count, 2)
        query = gql.call_args_list[0].args[0]
        self.assertEqual((query.count("updateProjectV2ItemFieldValue"), query.count("clearProjectV2ItemFieldValue")),
                         (10, 10))


class GitHubTests(unittest.TestCase):
    def test_errors_carry_githubs_message_and_new_projects_skip_visibility(self):
        body = '{"data":null,"errors":[{"type":"FORBIDDEN","message":"Resource not accessible by integration"}]}'
        with patch.object(ps, "command", return_value=CompletedProcess([], 1, body, "gh: HTTP 403")):
            with self.assertRaisesRegex(ps.GitHubOperationError, "FORBIDDEN Resource not accessible by integration"):
                ps.graphql("query{viewer{login}}")
        replies = [{"organization": {"id": "O_1", "projectsV2": {"nodes": []}}},
                   {"createProjectV2": {"projectV2": {"id": "P_1", "number": 1, "title": ps.TITLE}}},
                   ps.GitHubOperationError("GitHub request failed: FORBIDDEN")]
        with patch.object(ps, "graphql", side_effect=replies) as gql:
            self.assertEqual(ps.ensure_project("example")["number"], 1)
        self.assertNotIn("public", " ".join(c.args[0] for c in gql.call_args_list))


class SelectTests(unittest.TestCase):
    def test_missing_first_then_open_then_waiting_uploads_and_skips_finished(self):
        known = {1: item(1), 2: item(2), 3: item(3, state="closed"), 4: item(4, state="closed"),
                 5: item(5, idea=False), 6: item(6, idea=False, labels=["needs:decision"]),
                 7: item(7, state="closed", updated="2026-12-20T11:00:00Z")}
        current = {2: {"id": "I2", "values": {"Stage": "Building"}},
                   3: {"id": "I3", "values": {"Stage": "Shipped", "Merged": "2026-12-19"}},
                   4: {"id": "I4", "values": {"Stage": "Shipped", "Merged": "2026-12-10"}},
                   7: {"id": "I7", "values": {"Stage": "Shelved"}}}
        self.assertEqual(ps.select(known, current, NOW, 10), [6, 1, 7, 2, 3])
        self.assertEqual(ps.select(known, current, NOW, 2), [6, 1])


if __name__ == "__main__":
    unittest.main()
