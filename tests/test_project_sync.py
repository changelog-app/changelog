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
            "build": None, "rounds": 3, "red": 1, "mac": 140, "lead_h": 46.04, "prs": [7], "closed": None, "now": None}
    return base | kw


def item(n, **kw):
    return {"n": n, "pr": False, "idea": True, "state": "open", "labels": [], "updated": "2026-12-19T00:00:00Z",
            "title": f"Idea {n}", "created": f"2026-12-{10 + n % 9:02d}T00:00:00Z"} | kw


class ValuesTests(unittest.TestCase):
    def test_shipped_idea_values_and_blank_numbers_without_a_pr(self):
        v = ps.values(rec(testflight=NOW, build=2301), FIELDS, NOW)
        self.assertEqual((v["Stage"], v["Merged"], v["Until"], v["Lead time (h)"], v["TestFlight build"],
                          v["Shipped week"]), ("Shipped", "2026-12-20", "2026-12-20", 46.0, "2301", "it1"))
        v = ps.values(rec(stage="Planned", merged=None, lead_h=None, prs=[], rounds=0, red=0, mac=0), FIELDS, NOW)
        self.assertEqual((v["CI rounds"], v["Mac minutes"], v["Until"], v["Shipped week"]), (None, None, "2026-12-20", None))
        building = ps.values(rec(stage="Building", merged=None, lead_h=None, prs=[], mac=48, now=("Waits for #8", NOW)), FIELDS, NOW)
        self.assertEqual((building["Mac minutes"], building["Right now"], v["Right now"]), (48, "Waits for #8", None))
        shelved = ps.values(rec(stage="Shelved", merged=None, closed=NOW - timedelta(days=1)), FIELDS, NOW)
        self.assertEqual(shelved["Until"], "2026-12-19")

    def test_changes_write_only_differences_and_reject_free_text(self):
        want = {"Stage": "Fixing", "Red rounds": 2, "Lead time (h)": 10.0, "Merged": None, "TestFlight build": None}
        have = {"Stage": "In CI", "Red rounds": 2.0, "Lead time (h)": 10.04, "Merged": "2026-12-19"}
        ops = ps.changes("I_1", want, have, FIELDS)
        self.assertEqual(len(ops), 2)
        # Stage goes last, so a run that stops midway leaves the row non-terminal and it is retried.
        self.assertNotIn("value:", ops[0])
        self.assertIn('singleSelectOptionId:"O_Fixing"', ops[1])
        with self.assertRaises(ValueError):
            ps.changes("I_1", {"TestFlight build": "12 }){x}"}, {}, FIELDS)
        says = lambda text: ps.changes("I_1", {"Right now": text}, {}, FIELDS)
        self.assertIn('text:"Fix round 1 of 2, waits for a free Mac"', says("Fix round 1 of 2, waits for a free Mac")[0])
        self.assertIn("the next Mac goes to #868's tests", says("Waits: the next Mac goes to #868's tests")[0])
        self.assertIn('text:"Waits for #7, #8 and #9"', says("Waits for #7, #8 and #9")[0])
        for text in ("See https://example.test", "Waits for @someone", "Waits for <b>#8</b>", "waits", "Waits\nfor #8", 'Waits" for #8'):
            with self.subTest(text=text), self.assertRaises(ValueError):
                says(text)

    def test_writes_batch_updates_and_clears(self):
        ops = ps.changes("I_1", {"Stage": "Fixing", "Merged": None}, {"Merged": "2026-12-19"}, FIELDS) * 15
        with patch.object(ps, "graphql", return_value={}) as gql, patch.object(ps, "PAUSE", 0):
            ps.write("P_1", ops)
        self.assertEqual(gql.call_count, 2)
        query = gql.call_args_list[0].args[0]
        self.assertEqual((query.count("updateProjectV2ItemFieldValue"), query.count("clearProjectV2ItemFieldValue")),
                         (10, 10))


class GitHubTests(unittest.TestCase):
    def test_errors_carry_codes_only_and_sync_refuses_a_public_or_other_board(self):
        body = '{"data":null,"errors":[{"type":"FORBIDDEN","message":"Resource not accessible by integration"}]}'
        with patch.object(ps, "command", return_value=CompletedProcess([], 1, body, "gh: HTTP 403")):
            with self.assertRaises(ps.GitHubOperationError) as caught:
                ps.graphql("query{viewer{login}}")
        self.assertEqual(str(caught.exception), "GitHub request failed: FORBIDDEN")
        board = {"id": "P_1", "number": 1, "title": ps.TITLE, "public": False, "closed": False}
        for bad in ({"public": True}, {"title": "Roadmap"}, {"closed": True}):
            with self.subTest(bad=bad), patch.object(ps, "graphql",
                                                     return_value={"organization": {"projectV2": board | bad}}):
                with self.assertRaises(SystemExit):
                    ps.ensure_project("example")
        with patch.object(ps, "graphql", return_value={"organization": {"projectV2": board}}):
            self.assertEqual(ps.ensure_project("example")["number"], 1)


class ViewTests(unittest.TestCase):
    def test_a_view_he_arranged_gets_the_line_after_the_title_and_keeps_the_rest(self):
        sent, line = [], FIELDS["Right now"]["id"]
        specs = {v["name"]: v for v in ps.views(FIELDS)}
        def view(name, *shown):
            return {"id": f"V_{name}", "name": name, "filter": specs[name].get("filter"), "fields": {"nodes": [{"id": f} for f in shown]}}
        have = [view(name, "F_title", "F_his") for name in specs if name != "Board"]
        for board in (view("Board", "F_title", "F_his"), view("Board", "F_title", "F_his", line)):
            sent.clear()
            answer = {"node": {"views": {"nodes": [board, *have]}}}
            with patch.object(ps, "graphql", side_effect=lambda query, **v: sent.append(v["i"]) if "i" in v else answer):
                ps.ensure_views("example", {"id": "P", "number": 1}, FIELDS)
            shown = {i["viewId"]: i["configuration"]["visibleFieldIds"] for i in sent}
            self.assertEqual(shown.get("V_Board"), ["F_title", line, "F_his"] if line not in [f["id"] for f in board["fields"]["nodes"]] else None)
            self.assertNotIn("V_Off-factory PRs", shown)


class FullTests(unittest.TestCase):
    def test_a_new_stage_gets_its_column_where_it_belongs_and_the_others_keep_theirs(self):
        def field(name, kind, options):
            return {"id": f"F_{name}", "databaseId": 1, "name": name, "options": [{"id": f"O_{o}", "name": o} for o in options or ()],
                    "configuration": {"iterations": [{"id": "W", "startDate": "2099-01-04"}], "completedIterations": []}}
        stages = [stage for stage in reversed(ps.flow.STAGES) if stage != "Built, waiting"]  # His own order.
        have = [field(name, kind, stages if name == "Stage" else options) for name, kind, options in ps.FIELDS]
        sent = []
        with patch.object(ps, "graphql", side_effect=lambda query, **v: sent.append(v.get("i")) or {"node": {"fields": {"nodes": have}}}):
            ps.ensure_fields("P")
        (change,) = filter(None, sent)
        names = [o["name"] for o in change["singleSelectOptions"]]
        self.assertEqual([name for name in names if name != "Built, waiting"], stages)
        self.assertEqual(names[names.index("Building") + 1], "Built, waiting")
        self.assertEqual([o["name"] for o in change["singleSelectOptions"] if "id" not in o], ["Built, waiting"])

    def test_a_mac_build_and_its_minutes_count_before_the_idea_has_a_pr(self):
        run = {"id": 9, "path": ".github/workflows/mac-builder.yml", "event": "workflow_dispatch", "run_attempt": 1,
               "run_number": 1, "head_sha": "a", "html_url": "https://example.test/run", "status": "in_progress",
               "display_title": "Mac builder pilot, idea 1", "created_at": "2026-12-20T11:00:00Z",
               "updated_at": "2026-12-20T11:30:00Z"}
        idea = item(1, node="N1", url="https://example.test/1", closed=None, assignees=[], labels=["plan:posted"])
        early = run | {"id": 8, "status": "completed", "conclusion": "failure", "created_at": "2026-12-20T09:00:00Z"}
        mac = {"id": 1, "name": "build", "labels": ["xcode-27"], "runner_name": "Mac", "created_at": "2026-12-20T09:00:00Z",
               "started_at": "2026-12-20T09:00:00Z", "completed_at": "2026-12-20T09:48:00Z", "conclusion": "failure"}
        jobs = {8: [mac], 9: [mac | {"started_at": "2026-12-20T11:10:00Z", "completed_at": None, "conclusion": None}]}
        def get(_, path):
            if "/jobs?" in path:
                return {"jobs": jobs[int(path.split("/runs/")[1].split("/")[0])]}
            return [] if "/matching-refs/" in path else {"total_count": 2, "workflow_runs": [run, early]}
        with patch.multiple(ps, ensure_project=lambda org: {"id": "P", "number": 1}, ensure_fields=lambda pid: FIELDS,
                            ensure_views=lambda *_: None, project_items=lambda *_: {}, report=lambda lines: None,
                            add_items=lambda pid, nodes: {1: "I1"}), \
                patch.multiple(ps.flow_fetch, items=lambda source: {1: idea}, timelines=lambda source, rows: {1: []}, first=lambda source: ("", [])), \
                patch.object(ps.flow_fetch.Source, "get", get), \
                patch.object(ps, "write") as write:
            ps.sync("example/project", NOW, 10, 100)
        ops = write.call_args[0][1]
        self.assertIn('"O_Building"', ops[-1])
        self.assertTrue(any("number:48.0" in op for op in ops))
        self.assertTrue(any('text:"Being built on a Mac"' in op for op in ops))


class SelectTests(unittest.TestCase):
    def test_asks_then_open_or_incomplete_then_recent_and_uploads_then_history_with_a_share(self):
        known = {1: item(1), 2: item(2), 3: item(3, state="closed"), 4: item(4, state="closed"),
                 5: item(5, idea=False), 6: item(6, idea=False, labels=["needs:decision"]), 7: item(7, state="closed"),
                 8: item(8, state="closed", updated="2026-12-20T11:00:00Z"),
                 9: item(9, state="closed", title="Factory canary 2026-12-20")}
        current = {1: {"id": "I1", "values": {"Stage": "Building", "Kind": "Idea"}},
                   3: {"id": "I3", "values": {"Stage": "Shipped", "Kind": "Idea", "Merged": "2026-12-19"}},
                   4: {"id": "I4", "values": {"Stage": "Shipped", "Kind": "Idea", "Merged": "2026-12-10"}},
                   8: {"id": "I8", "values": {"Stage": "Shelved"}},
                   9: {"id": "I9", "values": {"Stage": "Shipped", "Kind": "Idea"}}}
        # 6 ask; 1, 2 open (2 not on the board yet); 8 incomplete (no Kind); 3 waits for its upload; 7 history.
        self.assertEqual(ps.select(known, current, NOW, 10), [6, 8, 2, 1, 3, 7])
        self.assertEqual(ps.select(known, current, NOW, 3), [6, 8, 7])
        self.assertEqual(ps.stale(current, known), {9: "I9"})

    def test_an_old_row_whose_part_of_pr_merged_is_written_again(self):
        old = "2026-12-10T11:00:00Z"
        known = {1: item(1, state="closed", updated=old), 2: item(2, state="closed", updated=old),
                 3: item(3, state="closed", updated=old, pr=True, head="copilot/x", merged=old, part=[1])}
        row = {"Stage": "Done, no PR", "Kind": "Idea"}
        current = {1: {"id": "I1", "values": row}, 2: {"id": "I2", "values": row},
                   3: {"id": "I3", "values": {"Stage": "Shipped", "Kind": "App PR", "Merged": "2026-12-10"}}}
        self.assertEqual(ps.select(known, current, NOW, 10), [1])
        current[1]["values"] = row | {"Stage": "Shipped", "Merged": "2026-12-10"}
        self.assertEqual(ps.select(known, current, NOW, 10), [])


if __name__ == "__main__":
    unittest.main()
