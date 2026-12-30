import re
import unittest
from datetime import datetime, timezone
from unittest.mock import patch

from scripts.factory import flow, flow_fetch, project_sync as ps, project_update as pu

NOW = datetime(2026, 12, 23, 15, tzinfo=timezone.utc)
REPO = "example/project"
FIELDS = {name: {"id": f"F_{name}", "databaseId": i, "options": [{"id": f"O_{o}", "name": o} for o in (opts or [])]}
          for i, (name, _, opts) in enumerate(ps.FIELDS)}
FIELDS["Shipped week"]["configuration"] = {"iterations": [{"id": "it2", "startDate": "2026-12-21"}],
                                           "completedIterations": []}


def setUpModule():
    unittest.enterModuleContext(patch.object(flow_fetch, "starts", return_value={}))


def issue(n, state="open", reason=None, labels=(), assignees=(), pr=False, idea=True, closed=None):
    row = {"number": n, "node_id": f"N{n}", "title": f"Item {n}", "html_url": f"https://example.test/{n}",
           "user": {"login": "owner", "type": "User"}, "created_at": "2026-12-22T08:00:00Z",
           "updated_at": "2026-12-23T14:00:00Z", "closed_at": closed, "state": state, "state_reason": reason,
           "labels": [{"name": label} for label in labels], "assignees": [{"login": a} for a in assignees],
           "body": "### Problem\nx" if idea and not pr else "Body"}
    return row | ({"pull_request": {}} if pr else {})


def pull(n, merged=None, draft=False):
    return {"head": {"ref": f"copilot/pr-{n}"}, "merged_at": merged, "draft": draft, "merge_commit_sha": None,
            "body": ""}


def ci_run(rid, branch, conclusion="failure", status="completed"):
    return {"id": rid, "path": flow.CI, "event": "pull_request", "run_attempt": 1, "run_number": rid,
            "head_branch": branch, "head_sha": f"s{rid}", "created_at": "2026-12-23T13:00:00Z",
            "updated_at": "2026-12-23T14:30:00Z", "run_started_at": "2026-12-23T13:00:00Z", "status": status,
            "conclusion": conclusion, "triggering_actor": {"login": "Copilot", "type": "Bot"},
            "html_url": "https://example.test/run", "display_title": "x"}


class Source(flow_fetch.Source):
    """Fake reads: issues, pulls, CI runs by branch, Mac builds, the last successful sync run; counts calls."""

    def __init__(self, issues, pulls, runs, widen=(), builds=(), pushed=(), jobs=()):
        super().__init__(REPO, workers=1)
        self.issues, self.pulls, self.runs, self.widen, self.paths = issues, pulls, runs, widen, []
        self.builds, self.pushed, self.jobs = builds, pushed, jobs

    def get(self, path):
        self.calls += 1
        self.paths.append(path)
        if "factory-project.yml/runs" in path:
            return {"workflow_runs": [{"created_at": "2026-12-23T14:00:00Z", "run_started_at": "2026-12-23T14:00:00Z",
                                       "status": "completed", "conclusion": "success"}]}
        if "workflows/ci.yml/runs?branch=" in path:
            branch = re.search(r"branch=([^&]+)", path)[1].replace("%2F", "/")
            return {"workflow_runs": [r for r in self.runs if r["head_branch"] == branch]}
        if "workflows/mac-builder.yml/runs" in path:
            return {"total_count": len(self.builds), "workflow_runs": self.builds}
        if "/jobs?" in path:
            return {"jobs": list(self.jobs)}
        if "/issues?state=open&per_page" in path:
            return [i for i in self.issues.values() if i["state"] == "open"]
        if "/pulls?state=open&per_page" in path:
            return [self.pulls[n] | {"number": n} for n, i in self.issues.items() if "pull_request" in i and i["state"] == "open"]
        if path.endswith("/git/matching-refs/heads/mac-builder/"):
            return [{"ref": f"refs/heads/{branch}", "object": {"sha": under or "none"}} for branch, under in dict(self.pushed).items()]
        if "/commits/" in path:
            under = path.split("/commits/")[1]
            return {"commit": {"message": "x" if under == "none" else f"feat: x\n\ny\n\nRefs #1\nStands on {under}"}}
        if match := re.fullmatch(rf"repos/{REPO}/issues/(\d+)", path):
            return self.issues[int(match[1])]
        if match := re.fullmatch(rf"repos/{REPO}/pulls/(\d+)", path):
            return self.pulls[int(match[1])]
        if path.startswith(f"repos/{REPO}/issues?"):
            return self.widen
        raise AssertionError(path)


def written(ops):
    """{item id: [(field, value or None)]} in write order."""
    out = {}
    for op in ops:
        item = re.search(r'itemId:"([^"]+)"', op)[1]
        field = re.search(r'fieldId:"F_([^"]+)"', op)[1]
        value = re.search(r'value:\{\w+:("?)([^"}]*)\1\}', op)
        out.setdefault(item, []).append((field, value[2] if value else None))
    return out


class PartOfTests(unittest.TestCase):
    def test_older_mentions_are_read_page_by_page(self):
        here, seen = {"repository": {"nameWithOwner": REPO}}, []
        noise = [{"source": {"number": 100 + i, "body": "See #10"} | here} for i in range(100)]

        def answer(query):
            seen.append(query)
            if "before:" in query:
                return {"repository": {"issue": {"timelineItems": {
                    "pageInfo": {"hasPreviousPage": False}, "nodes": [{"source": {"number": 21, "body": "Part of #10"} | here}]}}}}
            return {"repository": {"i10": {"timelineItems": {
                "pageInfo": {"hasPreviousPage": True, "startCursor": "c1"}, "nodes": noise}}}}
        source = flow_fetch.Source(REPO)
        with patch.object(source, "graphql", side_effect=answer):
            self.assertEqual(pu.closed_by(source, [10]), {10: [21]})
        self.assertIn('before:"c1"', seen[1])
        self.assertTrue(all(q.count("{") == q.count("}") for q in seen))

    def test_part_of_prs_count_as_the_ideas_prs(self):
        here, seen = {"repository": {"nameWithOwner": REPO}}, []

        def answer(query):
            seen.append(query)
            return {"repository": {"i10": {
                "closedByPullRequestsReferences": {"nodes": [{"number": 20} | here]},
                "timelineItems": {"nodes": [{"source": {"number": 21, "body": "Done.\n\n- Part of #10"} | here},
                                            {"source": {"number": 22, "body": "See #10, part of #10 maybe"} | here},
                                            {"source": {"number": 23, "body": "- Part of #100"} | here},
                                            {"source": {"number": 24, "body": "Refs #10",
                                                        "headRefName": "mac-builder/10-900"} | here},
                                            {"source": {"number": 25, "body": "Refs #10", "isCrossRepository": True,
                                                        "headRefName": "mac-builder/10-901"} | here},
                                            {"source": {}}, {}]}}}}
        source = flow_fetch.Source(REPO)
        with patch.object(source, "graphql", side_effect=answer):
            self.assertEqual(pu.closed_by(source, [10]), {10: [20, 21, 24]})
        self.assertIn("number body headRefName isCrossRepository", seen[0])
        self.assertEqual(seen[0].count("{"), seen[0].count("}"))


class LinkedTests(unittest.TestCase):
    def test_part_of_brings_the_idea_and_survives_wrong_numbers(self):
        class Missing(Source):
            status = 404

            def get(self, path):
                if path.endswith("/issues/99"):
                    raise flow_fetch.GitHubOperationError(f"repos/{REPO}/issues/99: HTTP {self.status}")
                return super().get(path)
        body = {"body": "- Part of #12\n- Part of #99\n- Part of #21"}  # An idea, nothing, another PR.
        source = Missing({12: issue(12), 20: issue(20, pr=True), 21: issue(21, pr=True)}, {20: pull(20) | body}, [])
        with patch.object(pu, "closed_by", side_effect=lambda s, ns: {n: [] for n in ns}), \
                patch.object(pu.flow_fetch, "closing_links", side_effect=lambda s, ns: {n: [] for n in ns}):
            known = pu.linked(source, [20], {})
            self.assertEqual(sorted(known), [12, 20])
            self.assertEqual(flow.Flow({"items": known, "events": {}, "runs": {}, "jobs": {}}, NOW).prs_of[12], {20})
            source.status = 502  # A real read error still stops the run.
            with self.assertRaises(flow_fetch.GitHubOperationError):
                pu.linked(source, [20], {})


class UpdateTests(unittest.TestCase):
    def run_update(self, source, changed, closes, closers, board=None, complete=True, timeline=None):
        board = board or {}
        writes, added, lines = [], [], []

        def rows(query, ids):
            return {"nodes": [{"number": int(i[1:]), "projectItems": {"nodes": [board[int(i[1:])]]}}
                              if int(i[1:]) in board else {"number": int(i[1:]), "projectItems": {"nodes": []}}
                              for i in ids]}

        with patch.object(pu.flow_fetch, "Source", return_value=source), \
                patch.object(pu.pw, "changes", return_value=(dict(changed), complete)), \
                patch.object(pu, "closed_by", side_effect=lambda s, ns: {n: closers.get(n, []) for n in ns}), \
                patch.object(pu.flow_fetch, "closing_links", side_effect=lambda s, ns: {n: closes.get(n, []) for n in ns}), \
                patch.object(pu.flow_fetch, "timelines", side_effect=lambda s, items: {i["n"]: (timeline or {}).get(i["n"], [])
                                                                                       for i in items}), \
                patch.object(ps, "ensure_project", return_value={"id": "P", "number": 1}), \
                patch.object(ps, "ensure_fields", return_value=FIELDS), \
                patch.object(ps, "graphql", side_effect=lambda q, ids: rows(q, ids)), \
                patch.object(ps, "add_items", side_effect=lambda pid, nodes: added.extend(nodes) or
                             {n: f"NEW{n}" for n in nodes}), \
                patch.object(ps, "write", side_effect=lambda pid, ops: writes.extend(ops)), \
                patch.object(ps, "report", side_effect=lines.extend):
            pu.update(REPO, NOW, 800)
        return written(writes), added, dict(lines)

    def test_a_mac_builder_pr_ships_its_idea_without_a_link(self):
        source = Source({10: issue(10, state="closed", reason="completed", closed="2026-12-23T14:20:00Z"),
                         20: issue(20, pr=True, state="closed", closed="2026-12-23T14:10:00Z")},
                        {20: pull(20, merged="2026-12-23T14:10:00Z") | {"head": {"ref": "mac-builder/10-900"}}}, [])
        out, _, _ = self.run_update(source, {20: "2026-12-23T14:10:00Z"}, {}, {10: [20]})
        self.assertIn(("Stage", "O_Shipped"), out["NEW10"])
        source.pulls[20] |= {"head": {"ref": "mac-builder/10-900", "repo": {"id": 2}}, "base": {"repo": {"id": 1}}}  # A fork's.
        out, _, _ = self.run_update(source, {20: "2026-12-23T14:10:00Z"}, {}, {10: [20]})
        self.assertNotIn("NEW10", out)

    def test_an_idea_moves_with_its_mac_build_and_on_with_its_pr(self):
        def stage(status, conclusion=None, prs=(), pushed=(), **idea):
            build = ci_run(900, "main", conclusion, status) | {
                "path": flow.BUILDER, "event": "workflow_dispatch", "display_title": "Mac builder pilot, idea 10"}
            source = Source({10: issue(10, labels=["plan:posted", "factory:parked"], **idea), **{n: issue(n, pr=True) for n in prs}},
                            {20: pull(20) | {"head": {"ref": "mac-builder/10-900"}}},
                            [ci_run(1, "mac-builder/10-900", None, "in_progress")], builds=[build], pushed=pushed)
            out, _, _ = self.run_update(source, {10: "2026-12-23T14:30:00Z"}, {}, {10: prs})
            return dict(out["NEW10"])["Stage"]
        for status in ("queued", "in_progress"):
            self.assertEqual(stage(status), "O_Building")
        for conclusion in ("success", "failure", "cancelled"):
            self.assertEqual(stage("completed", conclusion), "O_Planned")
        self.assertEqual(stage("completed", "success", pushed={"mac-builder/10-900": None}), "O_Built, waiting")
        self.assertEqual(stage("completed", "success", [20], {"mac-builder/10-900": None}), "O_In CI")
        # Closed before the build began: a replay.
        self.assertEqual(stage("in_progress", state="closed", reason="completed", closed="2026-12-23T12:00:00Z"), "O_Done, no PR")

    def test_what_an_idea_waits_for_moves_when_the_other_one_closes(self):
        def lines(**ten):
            issues = {10: issue(10, **ten), 11: issue(11, labels=["plan:posted"]), 12: issue(12, labels=["plan:posted"])}
            link = {"e": "blocked_by_added", "t": "2026-12-22T09:00:00Z", "blocker": 10}
            # Only 10 changed. 12 was built on top of 10's pull request.
            source = Source(issues, {}, [], pushed={"mac-builder/12-900": "mac-builder/10-800"})
            source.issues[20], source.pulls[20] = issue(20, pr=True, **ten), pull(20, merged=ten.get("closed")) | {"head": {"ref": "mac-builder/10-800"}}
            out, _, _ = self.run_update(source, {10: "2026-12-23T14:30:00Z"}, {}, {10: [20]}, timeline={11: [link]})
            return {n: dict(out[f"NEW{n}"])["Right now"] for n in (11, 12)}
        self.assertEqual(lines(), {11: "Waits for #10", 12: "Built, waits for #10 to merge"})
        self.assertEqual(lines(state="closed", reason="completed", closed="2026-12-23T14:20:00Z"),
                         {11: "Planned, the factory checks when it can start", 12: "Built, opens for review next"})

    def test_an_open_pr_without_an_idea_says_whether_it_has_a_mac_whatever_else_changed(self):
        def line(**mac):
            job = {"id": 1, "name": "ci-ios-test", "labels": ["xcode-27"], "created_at": "2026-12-23T14:10:00Z", "conclusion": None} | mac
            source = Source({10: issue(10), 20: issue(20, pr=True), 21: issue(21, pr=True)},
                            {20: pull(20) | {"head": {"ref": "thin-tests"}}, 21: pull(21)},
                            [ci_run(1, "thin-tests", None, "in_progress"), ci_run(2, "copilot/pr-21", None, "in_progress")], jobs=[job])
            out, _, _ = self.run_update(source, {10: "2026-12-23T14:30:00Z"}, {21: [10]}, {10: [21]})
            self.assertFalse([p for p in source.paths if "/pulls/" in p])  # The list has them all.
            self.assertNotIn("Right now", dict(out["NEW21"]))  # Its idea has the card.
            self.assertEqual(dict(out["NEW10"])["Right now"], dict(out["NEW20"])["Right now"])
            return dict(out["NEW20"])["Right now"]
        self.assertEqual(line(), "Tests wait for a free Mac")
        self.assertEqual(line(runner_name="Mac", started_at="2026-12-23T14:20:00Z"), "Being tested on a Mac")
        self.assertEqual(line(labels=["ubuntu-24.04"], runner_name="Linux"), "Being tested")

    def test_a_red_run_without_a_job_never_reads_as_failed_tests(self):
        # #909: the run GitHub starts for the builder's own push ends red without a job.
        bot = {"triggering_actor": {"login": "github-actions[bot]", "type": "Bot"}}
        job = {"id": 1, "name": "ci-core", "labels": ["ubuntu-24.04"], "created_at": "2026-12-23T14:10:00Z", "conclusion": "failure"}
        for jobs, stage, now in (([], "O_In CI", "Waits for its tests to start"), ([job], "O_Fixing", "Tests failed, the factory checks what's next")):
            source = Source({10: issue(10), 20: issue(20, pr=True)}, {20: pull(20) | {"head": {"ref": "mac-builder/10-900"}}},
                            [ci_run(1, "mac-builder/10-900") | bot], jobs=jobs)
            out, _, _ = self.run_update(source, {10: "2026-12-23T14:30:00Z"}, {20: [10]}, {10: [20]})
            self.assertEqual((dict(out["NEW20"])["Stage"], dict(out["NEW10"])["Right now"]), (stage, now))

    def test_ci_change_updates_the_pr_its_batch_ideas_and_their_other_prs(self):
        # Batch PR 20 (open, red) closes ideas 10 and 11; idea 11 also has merged PR 21 (partial delivery).
        issues = {10: issue(10, labels=["plan:posted"], assignees=["Copilot"]), 11: issue(11, assignees=["Copilot"]),
                  20: issue(20, pr=True), 21: issue(21, pr=True, state="closed", closed="2026-12-22T20:00:00Z")}
        pulls = {20: pull(20), 21: pull(21, merged="2026-12-22T20:00:00Z")}
        source = Source(issues, pulls, [ci_run(1, "copilot/pr-20")])
        board = {10: {"id": "I10", "isArchived": False, "project": {"id": "P"},
                      "fieldValues": {"nodes": [{"name": "In CI", "field": {"name": "Stage"}},
                                                {"name": "Idea", "field": {"name": "Kind"}}]}},
                 21: {"id": "I21", "isArchived": True, "project": {"id": "P"}, "fieldValues": {"nodes": []}}}
        out, added, lines = self.run_update(source, {20: "2026-12-23T14:30:00Z"}, {20: [10, 11], 21: [11]},
                                            {10: [20], 11: [20, 21]}, board)
        self.assertEqual(sorted(added), [11, 20])
        self.assertEqual(sorted(out), ["I10", "NEW11", "NEW20"])  # archived row 21 untouched
        for row in out.values():
            self.assertEqual(row[-1][0], "Stage")  # Stage last: a stopped write retries
            self.assertFalse({f for f, _ in row} & set(ps.METRICS))  # CI costs stay with the daily run
        self.assertEqual(out["I10"][-1], ("Stage", "O_Fixing"))
        self.assertNotIn("Kind", dict(out["I10"]))  # only differences
        self.assertEqual(dict(out["NEW11"])["Stage"], "O_Fixing")  # open idea: never Shipped by a merged PR
        self.assertIsNone(dict(out["NEW11"]).get("Merged"))
        # CI runs only for open PRs; no history, jobs or project scan.
        self.assertEqual([p for p in source.paths if "ci.yml/runs" in p], [
            "repos/example/project/actions/workflows/ci.yml/runs?branch=copilot%2Fpr-20&event=pull_request&per_page=100"])
        self.assertEqual((lines["Changed"], lines["Rows"], lines["Left for the daily run"]), (1, 3, 0))

    def test_shipped_needs_a_closed_idea_and_a_reopen_clears_it(self):
        issues = {12: issue(12, state="closed", reason="completed", closed="2026-12-23T14:10:00Z"),
                  13: issue(13, assignees=["Copilot"]),
                  22: issue(22, pr=True, state="closed", closed="2026-12-23T14:09:00Z"),
                  23: issue(23, pr=True, state="closed", closed="2026-12-22T10:00:00Z")}
        pulls = {22: pull(22, merged="2026-12-23T14:09:00Z"), 23: pull(23, merged="2026-12-22T10:00:00Z")}
        board = {13: {"id": "I13", "isArchived": False, "project": {"id": "P"}, "fieldValues": {"nodes": [
            {"name": "Shipped", "field": {"name": "Stage"}}, {"date": "2026-12-22", "field": {"name": "Merged"}},
            {"iterationId": "it2", "field": {"name": "Shipped week"}}]}}}
        out, _, _ = self.run_update(Source(issues, pulls, []), {12: "2026-12-23T14:10:00Z", 13: "2026-12-23T14:20:00Z"},
                                    {22: [12], 23: [13]}, {12: [22], 13: [23]}, board)
        shipped = dict(out["NEW12"])
        self.assertEqual((shipped["Stage"], shipped["Merged"], shipped["Shipped week"]), ("O_Shipped", "2026-12-23", "it2"))
        reopened = dict(out["I13"])
        self.assertEqual((reopened["Stage"], reopened["Merged"], reopened["Shipped week"]), ("O_Building", None, None))

    def test_no_change_reads_nothing_more(self):
        source = Source({}, {}, [])
        with patch.object(ps, "ensure_project") as project:
            out, added, lines = self.run_update(source, {}, {}, {})
        project.assert_not_called()
        self.assertEqual((out, added, lines["Rows"], source.calls), ({}, [], 0, 1))

    def test_rows_past_the_limit_wait_for_the_daily_run(self):
        issues = {n: issue(n) for n in range(100, 100 + pu.LIMIT + 5)}
        changed = {n: f"2026-12-23T14:{n - 100:02d}:00Z" for n in issues}
        out, _, lines = self.run_update(Source(issues, {}, []), changed, {}, {})
        self.assertEqual((len(out), lines["Left for the daily run"]), (pu.LIMIT, 5))
        self.assertIn(f"NEW{100 + pu.LIMIT + 4}", out)  # newest change first
        self.assertNotIn("NEW100", out)

    def test_incomplete_change_lists_widen_to_every_touched_issue(self):
        issues = {30: issue(30), 31: issue(31)}
        source = Source(issues, {}, [], widen=[{"number": 31, "updated_at": "2026-12-23T14:40:00Z"}])
        out, _, lines = self.run_update(source, {30: "2026-12-23T14:50:00Z"}, {}, {}, complete=False)
        self.assertEqual((sorted(out), lines["Changed"]), (["NEW30", "NEW31"], 2))
        self.assertTrue(any("since=2026-12-23T13%3A58%3A00Z" in p for p in source.paths))


class DailyTests(unittest.TestCase):
    def test_cron_and_fallback_never_both_scan_a_day_and_manual_always_runs(self):
        today = {"display_title": "Project full sync", "status": "completed", "conclusion": "success",
                 "created_at": "2026-12-23T13:02:00Z"}
        cases = [("daily", [today], False), ("daily", [today | {"conclusion": "failure"}], True), ("daily", [], True),
                 ("full", [today], True)]
        for mode, runs, scans in cases:
            with self.subTest(mode=mode, runs=runs), \
                    patch.dict("os.environ", {"GH_REPO": REPO, "FLOW_MODE": mode}), \
                    patch.object(ps, "datetime") as clock, \
                    patch.object(ps.project_wake, "sync_runs", return_value=runs), \
                    patch.object(ps, "sync") as full, patch.object(ps, "report") as report:
                clock.now.return_value = NOW
                ps.main()
                self.assertEqual(full.called, scans)
                self.assertEqual(report.called, not scans)


class ClosedByTests(unittest.TestCase):
    def test_same_repository_closers_only(self):
        class G:
            repo = REPO

            def graphql(self, query):
                assert "includeClosedPrs:true" in query
                return {"repository": {"i5": {"closedByPullRequestsReferences": {"nodes": [
                    {"number": 7, "repository": {"nameWithOwner": REPO}},
                    {"number": 8, "repository": {"nameWithOwner": "other/repo"}}]}}, "i6": None}}
        self.assertEqual(pu.closed_by(G(), [5, 6]), {5: [7], 6: []})


if __name__ == "__main__":
    unittest.main()
