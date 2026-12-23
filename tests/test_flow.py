import subprocess
import unittest
from datetime import datetime, timezone
from unittest.mock import patch

from scripts.factory import flow
from scripts.factory import flow_fetch
from scripts.factory.flow_fetch import event_facts

NOW = datetime(2026, 12, 20, 12, tzinfo=timezone.utc)


def t(hour, minute=0, day=20):
    return f"2026-12-{day:02d}T{hour:02d}:{minute:02d}:00Z"


def item(n, pr=False, **kw):
    base = {"n": n, "pr": pr, "title": f"Item {n}", "url": f"https://example.test/{n}", "by": "owner",
            "human": True, "created": t(1), "updated": t(1), "closed": None, "state": "open", "reason": None,
            "labels": [], "assignees": [], "idea": not pr, "design_for": None}
    if pr:
        base.update(head=f"copilot/item-{n}", merged=None, draft=False, merge_sha=None, fixes=[], by="Copilot",
                    human=False)
    return base | kw


def ev(event, when, human=True, **kw):
    return {"e": event, "t": when, "by": "owner" if human else "bot", "human": human, "app": None} | kw


def run(rid, branch, event="pull_request", path=flow.CI, created=t(2), **kw):
    return {"id": rid, "path": path, "event": event, "attempt": 1, "number": rid, "branch": branch, "sha": f"s{rid}",
            "created": created, "updated": created, "status": "completed", "conclusion": "success",
            "trigger": "bot", "human": False, "url": f"https://example.test/run/{rid}", "title": None} | kw


def job(jid, name, conclusion="success", attempt=1, created=t(2), started=t(2, 5), completed=t(2, 35),
        labels=("ubuntu-24.04",), runner=True):
    return {"id": jid, "name": name, "attempt": attempt, "labels": list(labels), "created": created,
            "started": started, "completed": completed, "conclusion": conclusion, "runner": runner}


def snap(items, events=None, runs=(), jobs=None, annotations=None, attempts=None):
    return {"items": {i["n"]: i for i in items}, "events": events or {}, "runs": {r["id"]: r for r in runs},
            "jobs": jobs or {}, "annotations": annotations or {}, "attempts": attempts or {}}


class StageTests(unittest.TestCase):
    def test_idea_stage_follows_labels_then_its_open_pr(self):
        cases = [
            ([], [], None, "Idea"),
            (["design:iterating"], [], None, "Design"),
            (["plan:posted"], [], None, "Planned"),
            (["plan:posted"], ["Copilot"], None, "Building"),
        ]
        for labels, assignees, _, stage in cases:
            with self.subTest(stage=stage):
                f = flow.Flow(snap([item(1, labels=labels, assignees=assignees)]), NOW)
                self.assertEqual(f.stage(1), stage)
        shelved = item(1, state="closed", reason="not_planned", closed=t(3))
        self.assertEqual(flow.Flow(snap([shelved]), NOW).stage(1), "Shelved")

    def test_pr_stage_reads_session_rounds_and_queue(self):
        pr = item(2, pr=True, fixes=[1])
        working = {2: [ev("copilot_work_started", t(2), human=False)]}
        self.assertEqual(flow.Flow(snap([item(1), pr], working), NOW).stage(1), "Building")
        done = {2: [ev("copilot_work_started", t(2), human=False), ev("copilot_work_finished", t(3), human=False)]}
        red = run(10, pr["head"], created=t(4))
        jobs = {10: [job(100, "ci-core", "failure", created=t(4), started=t(4), completed=t(5))]}
        self.assertEqual(flow.Flow(snap([item(1), pr], done, [red], jobs), NOW).stage(1), "Fixing")
        jobs = {10: [job(100, "ci-core", created=t(4), started=t(4), completed=t(5))]}
        self.assertEqual(flow.Flow(snap([item(1), pr], done, [red], jobs), NOW).stage(1), "In CI")
        queued = {2: done[2] + [ev("added_to_merge_queue", t(6), human=False)]}
        self.assertEqual(flow.Flow(snap([item(1), pr], queued, [red], jobs), NOW).stage(1), "Merge queue")
        merged = pr | {"merged": t(7), "state": "closed", "closed": t(7)}
        self.assertEqual(flow.Flow(snap([item(1), merged], queued, [red], jobs), NOW).stage(1), "Shipped")


class RecordTests(unittest.TestCase):
    def test_rounds_mac_minutes_and_testflight_upload(self):
        pr = item(2, pr=True, fixes=[1], merged=t(9), state="closed", closed=t(9), merge_sha="m1")
        mac = ("xcode-27",)
        runs = [run(10, pr["head"], created=t(3)), run(11, "gh-readonly-queue/main/pr-2-abc", "merge_group", created=t(8)),
                run(12, "main", "push", created=t(9, 1), sha="m1"), run(13, "main", "push", created=t(9, 30), sha="m2")]
        jobs = {10: [job(1, "ci-ios-test", "failure", 1, t(3), t(3, 10), t(3, 40), mac),
                     job(2, "ci-ios-test", "success", 2, t(4), t(4), t(4, 30), mac)],
                11: [job(3, "ci-ios-test", "success", 1, t(8), t(8), t(8, 15), mac)],
                12: [job(4, "testflight", "cancelled", 1, t(9, 1), t(9, 2), t(9, 3), mac)],
                13: [job(5, "testflight", "success", 1, t(9, 30), t(9, 31), t(10), mac)]}
        rec = flow.Flow(snap([item(1, labels=["plan:posted"]), pr], {}, runs, jobs), NOW).record(1)
        self.assertEqual((rec["rounds"], rec["red"], rec["mac"]), (2, 1, 75))
        self.assertEqual((rec["testflight"], rec["build"], rec["stage"]), (flow.ts(t(10)), 13, "Shipped"))
        self.assertEqual(rec["lead_h"], 8.0)
        jobs[12] = [job(4, "testflight", "skipped", 1, t(9, 1), None, None, mac)]
        rec = flow.Flow(snap([item(1), pr], {}, runs, jobs), NOW).record(1)
        self.assertIsNone(rec["build"])

    def test_segments_take_the_first_active_segment_and_cover_the_span(self):
        events = {1: [ev("labeled", t(2), human=False, label="plan:posted"),
                      ev("labeled", t(3), human=False, label="needs:decision"),
                      ev("unlabeled", t(4), human=False, label="needs:decision"),
                      ev("assigned", t(5), human=False, to="Copilot")],
                  2: [ev("copilot_work_started", t(5, 5), human=False), ev("copilot_work_finished", t(6), human=False),
                      ev("added_to_merge_queue", t(7), human=False), ev("merged", t(8), human=False)]}
        pr = item(2, pr=True, fixes=[1], created=t(5, 5), merged=t(8), state="closed", closed=t(8))
        runs = [run(10, pr["head"], created=t(6))]
        jobs = {10: [job(1, "paths", created=t(6), started=t(6), completed=t(6, 10)),
                     job(2, "ci-ios-test", created=t(6, 10), started=t(6, 30), completed=t(7, 30), labels=("xcode-27",))]}
        segs = flow.Flow(snap([item(1, labels=["plan:posted"]), pr], events, runs, jobs), NOW).segments(1)
        names = [s[2] for s in segs]
        # Assigned at 5:00, session from 5:05: the spin-up is Other. No upload yet: the idea ends at its merge.
        self.assertEqual(names, ["Planning", "Seat wait", "Owner wait", "Seat wait", "Other", "Copilot coding",
                                 "Gate wait", "Mac wait", "CI running", "Merge queue"])
        self.assertEqual((segs[0][0], segs[-1][1]), (flow.ts(t(1)), flow.ts(t(8))))
        self.assertTrue(all(a[1] == b[0] for a, b in zip(segs, segs[1:])))


class InterventionTests(unittest.TestCase):
    def test_counts_human_actions_by_kind_and_skips_factory_and_copilot_writes(self):
        idea = item(1)
        pr = item(2, pr=True, fixes=[1], created=t(5))
        laptop = item(3, pr=True, head="infra/x", by="owner", human=True, created=t(6))
        events = {1: [ev("commented", t(2), marker=False, copilot=False, url="u1"),
                      ev("commented", t(2, 5), marker=True, copilot=True),
                      ev("labeled", t(2, 10), label="shelved"),
                      ev("labeled", t(2, 15), human=False, label="plan:posted"),
                      ev("assigned", t(3), to="Copilot"),
                      ev("assigned", t(4), to="Copilot"), ev("assigned", t(4), to="owner")],
                  2: [ev("assigned", t(5), to="Copilot"),
                      ev("copilot_work_started", t(5, 1), app="copilot-swe-agent"),
                      ev("commented", t(6), marker=False, copilot=True),
                      ev("reviewed", t(6, 5), state="commented"),
                      ev("committed", t(5, 30), human=False, web=True),
                      ev("committed", t(6, 30), human=False, web=False)]}
        controller = run(20, "main", "issue_comment", flow.CONTROLLER, created=t(2, 59), updated=t(3, 2))
        dispatch = run(21, "main", "workflow_dispatch", flow.CI, trigger="owner", human=True)
        rerun = run(22, "copilot/x", attempt=3, trigger="owner", human=True, updated=t(9))
        rows = flow.interventions(snap([idea, pr, laptop], events, [controller, dispatch, rerun],
                                       attempts={22: [[1, "bot", False, t(2)], [2, "bot", False, t(3)]]}))
        got = [(r["code"], r["n"], r["what"]) for r in rows]
        self.assertEqual(sorted(got, key=str), sorted([
            ("a", 1, "Comment"), ("d", 1, "Labeled shelved"), ("d", 1, "Assigned Copilot"),
            ("b", 2, "@copilot comment"), ("b", 2, "PR review"), ("f", 2, "Push to a Copilot branch"),
            ("e", 3, "PR built off-factory"), ("c", None, "Dispatched ci.yml"),
            ("c", None, "Re-ran ci.yml (attempt 3)")], key=str))

    def test_timeline_facts_keep_flags_not_comment_text(self):
        row = {"event": "commented", "created_at": t(1), "actor": {"login": "owner", "type": "User"},
               "body": "@copilot try again\n\n<!-- factory-watchdog:nudge:v1:abc -->", "html_url": "u"}
        facts = event_facts(row)
        self.assertEqual((facts["copilot"], facts["marker"], facts["human"]), (True, True, True))
        self.assertNotIn("try again", repr(facts))
        commit = {"event": "committed", "author": {"name": "owner"},
                  "committer": {"name": "GitHub", "email": "noreply@github.com", "date": t(2)}}
        self.assertEqual((event_facts(commit)["web"], event_facts(commit)["human"]), (True, False))


class FetchTests(unittest.TestCase):
    def test_unreadable_run_is_skipped_with_githubs_reason_after_retries(self):
        def gh(argv, **_):
            if "/runs/2/" in argv[-1]:
                return subprocess.CompletedProcess(argv, 1, "", "gh: Bad Gateway (HTTP 502)")
            return subprocess.CompletedProcess(argv, 0, '{"jobs": []}', "")
        source = flow_fetch.Source("example/project", workers=1)
        runs = [{"id": 1, "attempt": 1, "status": "completed"}, {"id": 2, "attempt": 1, "status": "completed"}]
        with patch.object(flow_fetch.subprocess, "run", side_effect=gh) as call, \
                patch.object(flow_fetch.time, "sleep"), patch("builtins.print") as out:
            self.assertEqual(flow_fetch.jobs(source, runs), {1: []})
        self.assertEqual(call.call_count, 1 + 1 + len(flow_fetch.RETRY))
        self.assertIn("HTTP 502", out.call_args.args[0])


class CiHealthTests(unittest.TestCase):
    def test_mac_jobs_and_red_causes(self):
        runs = [run(10, "copilot/a"), run(11, "main", "merge_group", conclusion="failure"),
                run(12, "copilot/b", conclusion="cancelled")]
        mac = ("xcode-27",)
        jobs = {10: [job(1, "ci-ios-test", "failure", labels=mac), job(2, "ci-ios-screens", "failure", labels=mac),
                     job(3, "ci-core", "success")],
                12: [job(5, "ci-ios-test", "cancelled", labels=mac, runner=False, started=None, completed=None)],
                11: [job(4, "ci-ios-test", "cancelled", labels=mac, runner=False, started=None, completed=None)]}
        rows = flow.mac_jobs(snap([], runs=runs, jobs=jobs))
        self.assertEqual(sorted((r["category"], round(r["minutes"]), r["wait"], r["starved"]) for r in rows),
                         [("Merge queue", 0, None, True), ("PR shards", 0, None, False), ("PR shards", 30, 5.0, False),
                          ("PR shards", 30, 5.0, False)])
        notes = {1: ["Fast fail: AreaScreenshotTests.testTimeline failed"], 2: ["ci-ios-test failed first"]}
        self.assertEqual([c for _, c in flow.red_causes(snap([], runs=runs, jobs=jobs, annotations=notes))],
                         ["Test failed"])


if __name__ == "__main__":
    unittest.main()
