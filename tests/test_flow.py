import contextlib
import fcntl
import http.client
import io
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import threading
import time
import unittest
import zipfile
from collections import Counter
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace
from unittest.mock import patch
from urllib.parse import parse_qs
from zoneinfo import ZoneInfo

from scripts.factory import flow
from scripts.factory import flow_dashboard
from scripts.factory import flow_fetch
from scripts.factory import flow_front
from scripts.factory import flow_idea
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


def said(when, body, **kw):
    """The factory's own comment, read as from GitHub."""
    return event_facts({"event": "commented", "created_at": when, "user": {"login": "github-actions[bot]", "type": "Bot"}, "body": body}) | kw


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
        self.assertEqual(flow.Flow(snap([item(1, labels=["plan:posted"]), pr], working), NOW).stage(1), "Building")
        done = {2: [ev("copilot_work_started", t(2), human=False), ev("copilot_work_finished", t(3), human=False)]}
        red = run(10, pr["head"], created=t(4), conclusion="failure")
        self.assertEqual(flow.Flow(snap([item(1), pr], done, [red]), NOW).stage(1), "Fixing")
        rerun = red | {"status": "in_progress", "conclusion": None, "attempt": 2}
        self.assertEqual(flow.Flow(snap([item(1), pr], done, [rerun]), NOW).stage(1), "In CI")
        green = red | {"conclusion": "success"}
        self.assertEqual(flow.Flow(snap([item(1), pr], done, [green]), NOW).stage(1), "In CI")
        queued = {2: done[2] + [ev("added_to_merge_queue", t(6), human=False)]}
        self.assertEqual(flow.Flow(snap([item(1), pr], queued, [green]), NOW).stage(1), "Merge queue")
        merged = pr | {"merged": t(7), "state": "closed", "closed": t(7)}
        # Reopened after the merge: open again, never Shipped. Closed with the merge: Shipped. Closed, no PR: Done.
        self.assertEqual(flow.Flow(snap([item(1), merged], queued, [green]), NOW).stage(1), "Idea")
        done_idea = item(1, state="closed", reason="completed", closed=t(7))
        self.assertEqual(flow.Flow(snap([done_idea, merged], queued, [green]), NOW).stage(1), "Shipped")
        rec = flow.Flow(snap([done_idea], {}, []), NOW).record(1)
        self.assertEqual((rec["stage"], rec["merged"], rec["lead_h"]), ("Done, no PR", None, None))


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
        runs[0].update(attempt=2, started=t(4))
        jobs[10].append(job(6, "ci-ios-screens", "cancelled", 2, t(4), None, t(4, 20), mac, runner=False))
        # #580: a re-run lists the passed job it copied again; one physical interval counts once.
        jobs[10] += [job(n, "ci-ios-timer", "success", a, t(3), t(3, 10), t(3, 40), mac) for n, a in ((7, 1), (8, 2))]
        attempts = {10: [[1, "bot", False, t(3), "failure"]]}
        idea = item(1, labels=["plan:posted"], state="closed", reason="completed", closed=t(9))
        rec = flow.Flow(snap([idea, pr], {}, runs, jobs, attempts=attempts), NOW).record(1)
        self.assertEqual((rec["rounds"], rec["red"], rec["mac"]), (2, 1, 105))
        jobs[11].append(job(9, "ci-ios-test", "success", 1, t(3), t(3, 10), t(3, 40), mac))  # Same times, other run.
        rec = flow.Flow(snap([idea, pr], {}, runs, jobs, attempts=attempts), NOW).record(1)
        self.assertEqual(rec["mac"], 135)
        jobs[11].pop()
        self.assertEqual((rec["testflight"], rec["build"], rec["stage"]), (flow.ts(t(10)), 13, "Shipped"))
        self.assertEqual(rec["lead_h"], 8.0)
        jobs[12] = [job(4, "testflight", "skipped", 1, t(9, 1), None, None, mac)]
        rec = flow.Flow(snap([idea, pr], {}, runs, jobs, attempts=attempts), NOW).record(1)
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
        idea = item(1, labels=["plan:posted"], state="closed", reason="completed", closed=t(8))
        segs = flow.Flow(snap([idea, pr], events, runs, jobs), NOW).segments(1)
        names = [s[2] for s in segs]
        # Assigned at 5:00, session from 5:05: the spin-up is Other. No upload yet: the idea ends at its merge.
        self.assertEqual(names, ["Planning", "Seat wait", "Owner wait", "Seat wait", "Other", "Copilot coding",
                                 "Gate wait", "Mac wait", "CI running", "Merge queue"])
        self.assertEqual((segs[0][0], segs[-1][1]), (flow.ts(t(1)), flow.ts(t(8))))
        self.assertTrue(all(a[1] == b[0] for a, b in zip(segs, segs[1:])))


    def test_part_of_pr_ships_a_completed_idea(self):
        pr = item(2, pr=True, fixes=[], part=[1], merged=t(7), state="closed", closed=t(7))
        done = item(1, state="closed", reason="completed", closed=t(9))
        rec = flow.Flow(snap([done, pr]), NOW).record(1)
        self.assertEqual((rec["stage"], rec["merged"], rec["prs"]), ("Shipped", flow.ts(t(7)), [2]))
        self.assertEqual(flow.Flow(snap([item(1), pr]), NOW).stage(1), "Idea")  # open: the rest is still to do
        unmerged = pr | {"merged": None}
        self.assertEqual(flow.Flow(snap([done, unmerged]), NOW).stage(1), "Done, no PR")

    def test_time_behind_an_open_blocker_is_blocked_not_planning(self):
        events = {1: [ev("blocked_by_added", t(1), blocker=8), ev("blocked_by_added", t(1), blocker=9),
                      ev("blocked_by_removed", t(4), blocker=9),
                      ev("labeled", t(6), human=False, label="plan:posted")]}
        blocker = item(8, state="closed", reason="completed", closed=t(5))
        segs = flow.Flow(snap([item(1, labels=["plan:posted"]), blocker, item(9)], events), NOW).segments(1)
        self.assertEqual(segs, [(flow.ts(t(1)), flow.ts(t(5)), "Blocked"), (flow.ts(t(5)), flow.ts(t(6)), "Planning"),
                                (flow.ts(t(6)), NOW, "Seat wait")])
        # Planned but still blocked or parked: no free seat would start it, so that isn't a seat wait.
        events[1][-1]["t"] = t(2)
        events[1] += [ev("labeled", t(7), label="factory:parked"), ev("unlabeled", t(8), label="factory:parked")]
        segs = flow.Flow(snap([item(1, labels=["plan:posted"]), blocker, item(9)], events), NOW).segments(1)
        self.assertEqual([(s[0].hour, s[2]) for s in segs], [(1, "Blocked"), (5, "Seat wait"), (7, "On hold"),
                                                             (8, "Seat wait")])
        # Closed at 3:00, reopened at 5:00: only blocked while the other issue was open.
        reopened = {1: events[1][:1], 8: [ev("closed", t(3)), ev("reopened", t(5))]}
        f = flow.Flow(snap([item(1), item(8)], reopened), NOW)
        self.assertEqual(f.blocked(1), [(flow.ts(t(1)), flow.ts(t(3))), (flow.ts(t(5)), NOW)])
        # A build that starts while the link is still open ends the wait.
        pr = item(2, pr=True, fixes=[1], created=t(3))
        names = [s[2] for s in flow.Flow(snap([item(1), pr, item(8)], {1: events[1][:1]}), NOW).segments(1)]
        self.assertEqual(names, ["Blocked", "Other"])


class MarkerTests(unittest.TestCase):
    def test_factory_and_ci_prs_mark_themselves_from_the_start_on(self):
        def pr(n, title, merged=t(6)):
            return item(n, pr=True, title=title, merged=merged)
        listed = [{"at": t(8), "pr": None, "label": "Runner outage"}, {"at": t(6), "pr": 2, "label": "By hand"}]
        titles = {1: "fix(factory): one thing", 2: "feat(ci): listed already", 3: "ci: bare", 4: "ci(ios): scoped",
                  5: "perf(ci)!: breaking", 6: "docs(factory): text", 7: "fix(app): crash", 8: "Fix the ci: words",
                  9: "chore(factory): marker", 10: "test(ci): more", 11: "circle: not ci"}
        items = {n: pr(n, title, t(5, n)) for n, title in titles.items()}
        items |= {20: pr(20, "fix(factory): too early", t(4)), 21: pr(21, "fix(factory): not merged", None),
                  22: item(22, title="fix(factory): an issue"),
                  23: pr(23, "feat(factory): " + "long words " * 12, t(9))}
        got = flow.markers(items, listed, flow.ts(t(5)))
        self.assertEqual([(mk["pr"], mk["label"]) for mk in got[:-1]],
                         [(1, "one thing"), (3, "bare"), (4, "scoped"), (5, "breaking"), (2, "By hand"),
                          (None, "Runner outage")])
        self.assertEqual((got[-1]["pr"], len(got[-1]["label"]) <= 60, got[-1]["label"][-1]), (23, True, "…"))

    def test_a_busy_day_lists_ten_changes_and_counts_the_rest(self):
        from scripts.factory import flow_page
        page = flow_page.Page.__new__(flow_page.Page)
        drawn = {}

        class Figure:
            def add_shape(self, **_):
                pass
            update_layout = add_shape

            def add_scatter(self, **trace):
                drawn.update(trace)
        page.markers = [{"at": t(1, n), "pr": n, "label": f"<b>{n}"} for n in range(12)]
        page.mark(Figure())
        lines = drawn["text"][0].split("<br>")
        self.assertEqual((len(lines), lines[-1]), (11, "and 2 more"))
        self.assertTrue(lines[0].endswith("&lt;b&gt;0"))


class StepTests(unittest.TestCase):
    def step(self, n, *items, events=None, runs=()):
        return flow.Flow(snap(items, events, runs), NOW).step(n)

    def test_each_stage_says_what_happens_and_since_when(self):
        pr = item(2, pr=True, fixes=[1], created=t(2))
        def ci(**kw):
            return run(10, pr["head"], created=t(4), updated=t(5), **kw)
        ask = {1: [ev("labeled", t(8), human=False, label=flow.ASK)]}
        idea, planned = item(1), item(1, labels=["plan:posted"])
        part, told = item(2, pr=True, part=[1], merged=t(3), state="closed", closed=t(3)), "x\n\n<!-- factory-part:v1:1:2:{} -->"
        for want, args in (
                (("Tests failed, the factory checks what's next", t(5)), dict(items=[idea, pr], runs=[ci(conclusion="failure")])),
                (("Being tested", t(6)), dict(items=[idea, pr], runs=[ci(status="in_progress", conclusion=None, started=t(6))])),
                (("Tests passed, the factory checks if it can merge", t(5)), dict(items=[idea, pr], runs=[ci()])),
                (("In review", t(6)), dict(items=[idea, pr], runs=[ci()], events={2: [
                    said(t(3), "<!-- factory-review-requested:v1:a -->"), said(t(4), "<!-- factory-review-failed:v1:a -->"),
                    said(t(6), "<!-- factory-review-requested:v1:a -->")]})),
                (("Tests passed, the factory checks if it can merge", t(5)), dict(items=[idea, pr], runs=[ci()], events={2: [
                    said(t(3), "<!-- factory-review-requested:v1:a -->"), said(t(4), "Verdict: clean", agent=["factory-review", 1])]})),
                (("Stopped, needs a look by hand", t(6)), dict(items=[idea, pr], runs=[ci()], events={2: [
                    said(t(6), "Held: x\n\n<!-- factory-held:v1:" + "a" * 40 + ":partial_delivery -->")]})),
                (("Stopped, needs a fix by hand", t(5)), dict(items=[idea, pr], runs=[ci(conclusion="failure")], events={2: [
                    said(t(6), "Held: x\n\n<!-- factory-held:v1:" + "a" * 40 + ":fixes_off -->")]})),
                (("Stopped, needs a look by hand", t(6)), dict(items=[idea, pr], events={2: [  # Its CI was cancelled: no round.
                    said(t(6), "Held: x\n\n<!-- factory-held:v1:" + "a" * 40 + ":fix_failed -->")]})),
                (("Copilot is fixing it", t(6)), dict(items=[idea, pr], runs=[ci()], events={2: [
                    ev("copilot_work_started", t(6), human=False)]})),
                (("A part is missing, needs a start by hand", t(3)), dict(items=[planned, part])),
                (("A part is missing, needs a start by hand", t(3)), dict(items=[planned, part], events={1: [said(t(4), told.format("partial"))]})),
                (("A part is missing, needs a start by hand", t(3)), dict(items=[planned], events={1: [said(t(3), told.format("unknown"))]})),
                (("Merged, close it by hand if nothing is missing", t(3)), dict(items=[planned, part], events={1: [said(t(4), told.format("complete"))]})),
                (("Planned, the factory checks when it can start", t(5)), dict(items=[planned, part], events={  # Went into the plan.
                    1: [ev("labeled", t(5), human=False, label="plan:posted")]})),
                (("Being planned", t(1)), dict(items=[idea, part])),
                (("A part is missing, needs a start by hand", t(3)), dict(items=[planned, part], events={1: [  # Same plan: nothing starts by itself.
                    ev("labeled", t(2), human=False, label="plan:posted"), ev("closed", t(4)), ev("reopened", t(5))]})),
                (("Planned, the factory checks when it can start", None), dict(items=[planned, part | {"fixes": [1]}], events={1: [ev("reopened", t(5))]})),
                (("Waits for its tests to start", t(2)), dict(items=[idea, pr])),
                (("Waits for its tests to start", t(9)), dict(items=[idea, pr], events={2: [
                    ev("copilot_work_started", t(3), human=False), ev("copilot_work_finished", t(9), human=False)]})),
                (("Copilot stopped, the factory checks what's next", t(9)), dict(items=[idea, pr | {"draft": True}], events={2: [
                    ev("copilot_work_started", t(3), human=False), ev("copilot_work_finished_failure", t(9), human=False)]})),
                (("Waits for your answer", t(8)), dict(items=[idea, pr | {"labels": [flow.ASK, "factory:parked"]}], events={
                    2: ask[1]})),
                (("Being built", t(2)), dict(items=[idea, pr | {"draft": True}])),
                (("Being merged", t(7)), dict(items=[idea, pr], runs=[ci()], events={
                    2: [ev("added_to_merge_queue", t(7), human=False)]})),
                (("Waits for your answer", t(8)), dict(items=[item(1, labels=[flow.ASK, "factory:parked"])], events=ask)),
                (("Being planned", t(1)), dict(items=[idea])),
                (("Being planned", t(9)), dict(items=[idea], events={1: [ev("closed", t(3)), ev("reopened", t(9))]})),
                (("Being designed", t(7)), dict(items=[item(1, labels=["design:iterating"])], events={
                    1: [ev("labeled", t(7), human=False, label="design:needed"),
                        ev("unlabeled", t(10), human=False, label="design:needed"),
                        ev("labeled", t(10), human=False, label="design:iterating")]})),
                (("Being built by Copilot", t(3)), dict(items=[item(1, assignees=["Copilot"])], events={
                    1: [ev("assigned", t(3), to="Copilot")]}))):
            items = args.pop("items")
            with self.subTest(want=want):
                self.assertEqual(self.step(1, *items, **args), (want[0], flow.ts(want[1])))

    def test_a_start_nobody_recorded_is_unknown(self):
        by_hand = "Stopped, needs a restart by hand"
        for labels, want in ((["factory:stalled"], by_hand), (["design:needed"], "Being designed"),
                             (["factory:plan-failed"], by_hand), ([flow.ASK], "Waits for your answer")):
            self.assertEqual(self.step(1, item(1, labels=labels)), (want, None))
            earlier = [ev("labeled", t(2), label=labels[0]), ev("unlabeled", t(3), label=labels[0])]  # Not this time's.
            self.assertEqual(self.step(1, item(1, labels=labels), events={1: earlier}), (want, None))

    def says(self, *args, **kw):
        return self.step(*args, **kw)[0]

    def test_an_idea_names_what_it_waits_for(self):
        blocked, idea = {1: [ev("blocked_by_added", t(1), blocker=8)]}, item(1, labels=["design:approved"])
        self.assertEqual(self.step(1, idea, item(8), events=blocked)[0], "Being planned")  # Owner 2026-12-28.
        self.assertEqual(self.says(1, idea, item(8, design_for=1), events=blocked), "Waits for its design, #8")
        checks, planned = "Planned, the factory checks when it can start", item(1, labels=["plan:posted"])
        self.assertEqual(self.says(1, planned), checks)
        links = {1: [ev("labeled", t(2), label="plan:posted"), ev("blocked_by_added", t(3), blocker=8),
                     ev("blocked_by_added", t(4), blocker=9), ev("blocked_by_added", t(5), blocker=7), ev("blocked_by_removed", t(6), blocker=7)]}
        waits = lambda **eight: self.step(1, planned, item(7), item(8, **eight), item(9), events=links)
        self.assertEqual(waits(), ("Waits for #8 and #9", flow.ts(t(4))))
        self.assertEqual(waits(state="closed", closed=t(7))[0], "Waits for #9")
        # Another repository's issue: nobody here sees whether it is done.
        self.assertEqual(self.says(1, planned, events={1: [ev("blocked_by_added", t(3), blocker=None)]}),
                         "Waits for other work, being checked")

    def test_a_hold_says_who_lifts_it(self):
        for label in flow.IDEA_HOLDS:
            want = {"factory:halt": "Stopped until you lift it", "factory:parked": "On hold, being checked"}.get(
                label, "Stopped, needs a restart by hand")
            self.assertEqual(self.says(1, item(1, labels=[label])), want)
            self.assertEqual(self.says(1, item(1), item(2, pr=True, fixes=[1], draft=True, labels=[label])), want)
        parked = lambda *notes, human=False: self.says(1, item(1, labels=["factory:parked"]), events={
            1: [ev("labeled", t(3), human=human, label="factory:parked"), *notes]})
        note = "Parked: Storage comes first.\nResume when: {}.\n<!-- factory-parked:v1:5 -->"
        self.assertEqual(parked(said(t(3), note.format("issue #12 is completed"))), "On hold until #12 is done")
        self.assertEqual(parked(said(t(3), note.format("the owner answers plan comment 12"))), "Waits for your answer")
        self.assertEqual(parked(said(t(2), note.format("issue #12 is completed"))), "On hold, being checked")  # An earlier hold's.
        self.assertEqual(parked(human=True), "On hold until someone lifts it")
        self.assertEqual(parked(said(t(4), "x <!-- factory-review-hold:v1:abc:verdicts -->")), "Stopped, needs a restart by hand")

    def test_the_newest_open_pr_stands_for_the_idea(self):
        old = item(2, pr=True, fixes=[1], labels=["factory:parked"])
        new = item(3, pr=True, fixes=[1], draft=True, created=t(4))
        events = {2: [ev("copilot_work_started", t(10), human=False)], 3: [ev("copilot_work_started", t(5), human=False)]}
        self.assertEqual(self.step(1, item(1), old, new, events=events), ("Being built by Copilot", flow.ts(t(5))))

    def test_a_pr_without_an_idea_says_who_moves_it_on(self):
        pr, sha = item(2, pr=True, head="thin-tests", created=t(2), sha="a" * 40), "a" * 40
        def ci(**kw):
            return [run(10, "thin-tests", created=t(4), updated=t(5), **kw)]
        held, judged = "Held: x\n\n<!-- factory-held:v1:{}:{} -->", "Factory review (v1) {}\n\nVerdict: {}\n\nMust-fix:\n\n- x\n"
        passed = ("Tests passed, the factory checks if it can merge", t(5))
        for want, changed, events, runs in (
                (("Waits for its tests to start", t(2)), {}, [], []),
                (("Being tested", t(4)), {}, [], ci(status="in_progress", conclusion=None)),
                (("Tests failed, needs a look by hand", t(5)), {}, [], ci(conclusion="failure")),  # No fix round for these.
                (passed, {}, [], ci()),
                (("In review", t(6)), {}, [said(t(6), "<!-- factory-review-requested:v1:a -->")], ci()),
                (("Conflicts with main, needs a fix by hand", t(6)), {}, [said(t(6), held.format(sha, "conflict"))], ci()),
                (passed, {}, [said(t(6), held.format("b" * 40, "conflict"))], ci()),  # About an older version.
                (("Stopped, needs a look by hand", t(6)), {}, [said(t(6), held.format(sha, "partial_delivery"))], ci()),
                (("Reviewed, needs a fix by hand", t(6)), {}, [said(t(6), judged.format(sha, "must-fix"))], ci()),
                (passed, {}, [said(t(6), judged.format("b" * 40, "must-fix"))], ci()),
                (passed, {}, [said(t(6), judged.format(sha, "must-fix")), said(t(7), judged.format(sha, "clean"))], ci()),
                (("Being built", t(2)), {"draft": True}, [], ci()),
                (("Being merged", t(7)), {}, [ev("added_to_merge_queue", t(7), human=False)], ci()),
                (("Copilot is working on it", t(6)), {"head": "dependabot/x"}, [ev("copilot_work_started", t(6), human=False)], []),
                (("Waits for your answer", t(8)), {"head": "dependabot/x", "labels": [flow.ASK]}, [ev("labeled", t(8), label=flow.ASK)], []),
                (("On hold until someone lifts it", t(8)), {"labels": ["factory:parked"]}, [ev("labeled", t(8), label="factory:parked")], ci()),
                (("Stopped, needs a look by hand", t(8)), {"labels": ["blocked"]}, [ev("labeled", t(8), label="blocked")], ci()),
                (("Stopped, needs a fix by hand", None), {"labels": ["factory:stalled"]}, [], ci())):
            with self.subTest(want=want, events=events):
                now = flow.Flow(snap([pr | changed], {2: events}, runs), NOW).record(2)["now"]
                self.assertEqual(now, (want[0], flow.ts(want[1])))
        self.assertIsNone(flow.Flow(snap([item(1), item(2, pr=True, fixes=[1])]), NOW).record(2)["now"])  # Its idea says it.

    def test_tests_say_whether_a_mac_has_them(self):
        pr = item(2, pr=True, fixes=[1], created=t(2))
        going = run(10, pr["head"], created=t(4), started=t(6), attempt=2, status="in_progress", conclusion=None)
        lost = job(1, "ci-ios-test", "cancelled", 1, labels=["xcode-27"], runner=False)
        waits = job(2, "ci-ios-test", None, 2, t(6, 10), t(6, 10), None, ["xcode-27"], runner=False)
        has = waits | {"id": 3, "name": "ci-ios-screens", "started": t(6, 30), "runner": True}
        asked = {2: [said(t(3), "<!-- factory-review-requested:v1:a -->")]}
        for jobs, events, want in (([lost], {}, ("Being tested", t(6))), ([lost, waits], {}, ("Tests wait for a free Mac", t(6, 10))),
                                   ([lost, waits, has], asked, ("Being tested on a Mac", t(6, 30))),
                                   ([has | {"conclusion": "success"}], asked, ("In review", t(3)))):
            f = flow.Flow(snap([item(1), pr], events, [going], {10: jobs}), NOW)
            self.assertEqual(f.step(1), (want[0], flow.ts(want[1])))

    def test_the_same_files_come_before_the_next_mac(self):
        says = lambda same, **kw: flow.Flow(snap([item(1, labels=["plan:posted"]), item(8)], **kw) | {
            "first": ["the TestFlight upload", []], "same": same}, NOW).step(1)[0]
        self.assertEqual(says({1: [[878], True]}), "Waits for #878, it changes the same files")
        self.assertEqual(says({1: [[878, 892], False]}), "Waits for #878 and #892, they may change the same files")
        self.assertEqual(says({7: [[878], True]}), "Waits: the next Mac goes to the TestFlight upload")
        self.assertEqual(says({1: [[878], True]}, events={1: [ev("blocked_by_added", t(1), blocker=8)]}), "Waits for #8")

    def test_a_second_part_shows_as_work_once_it_is_assigned(self):
        first = item(2, pr=True, part=[1], merged=t(3), state="closed", closed=t(3))
        idea = item(1, assignees=["Copilot"])
        for assigned, want in ((t(2), ("A part is missing, needs a start by hand", flow.ts(t(3)))),
                               (t(4), ("Being built by Copilot", flow.ts(t(4))))):
            self.assertEqual(self.step(1, idea, first, events={1: [ev("assigned", assigned, to="Copilot")]}), want)


def built_on_a_mac(**idea):
    """Idea 1, planned at 2:30 and parked all along, built from 5:00 on (no Mac at first), tested, merged at 9:00 through a
    PR that names no idea. A replay of the finished idea runs at 11:00."""
    mac, steps = ("xcode-27",), [["Set up job", t(5, 25), t(5, 30)],
                                 ["Unit tests and one short UI test before the agent starts", t(5, 30), t(5, 40)],
                                 ["Agent, slice 1", t(5, 40), t(6, 25)], ["Report", t(6, 25), t(6, 30)]]
    build = run(900, "main", "workflow_dispatch", flow.BUILDER, t(5), title="Mac builder pilot, idea 1", human=True,
                attempt=2, started=t(5, 15), updated=t(6, 32))
    pr = item(2, pr=True, head="mac-builder/1-900", created=t(6, 40), merged=t(9), state="closed", closed=t(9), human=True)
    test = run(10, pr["head"], created=t(6, 40), updated=t(8, 30))
    jobs = {900: [job(1, "build", "cancelled", 1, t(5), t(5), t(5, 15), mac, runner=False),
                  job(2, "build", "success", 2, t(5, 15), t(5, 25), t(6, 30), mac) | {"steps": steps},
                  job(3, "push", "success", 2, t(6, 30), t(6, 30), t(6, 32))],
            901: [job(4, "build", "success", 1, t(11), t(11), t(11, 51), mac) | {"steps": [["Agent", t(11, 5), t(11, 45)]]}],
            10: [job(5, "ci-core", created=t(6, 40), started=t(6, 41), completed=t(7)),
                 job(6, "ci-ios-test", created=t(7), started=t(7, 30), completed=t(8, 30), labels=mac)]}
    events = {1: [ev("labeled", t(1), label="factory:parked"),
                  ev("commented", t(2, 30), human=False, agent=["factory-planner", 800]),
                  ev("labeled", t(2, 30), human=False, label="plan:posted")],
              2: [ev("commented", t(8, 50), human=False, agent=["factory-review", 801]),
                  ev("commented", t(8, 58), human=False, agent=["factory-diagnose", 801])]}
    runs = [build, build | {"id": 901, "attempt": 1, "created": t(11), "started": t(11)}, test,
            run(800, "main", "issues", ".github/workflows/factory-planner.lock.yml", t(2)),
            run(801, "main", "workflow_dispatch", ".github/workflows/factory-review.lock.yml", t(8, 20))]
    idea = item(1, title="Show <b>sides</b>", labels=["factory:parked", "plan:posted"]) | (
        idea or dict(state="closed", reason="completed", closed=t(9, 5)))
    return snap([idea, pr], events, runs, jobs)


LOG = [["ui", t(5, 50), t(6)], ["round", t(6), t(6, 20)]]


class BuilderTests(unittest.TestCase):
    def test_an_idea_built_on_a_mac_ships_and_was_not_on_hold(self):
        f = flow.Flow(built_on_a_mac(), NOW)
        rec = f.record(1)
        self.assertEqual((rec["stage"], rec["prs"], rec["lead_h"], f.kind(2)), ("Shipped", [2], 8.0, "App PR"))
        self.assertEqual(rec["mac"], 65 + 60)  # Its build and its test round, not the replay.
        use = Counter()
        for row in flow.mac_jobs(f.snap):
            use[row["category"]] += row["minutes"]
        self.assertEqual(use, {"Mac builder": 65 + 51, "PR shards": 60})  # What the Macs did, replay included.
        spent = Counter()
        for a, b, seg in f.segments(1):
            spent[seg] += (b - a).total_seconds() / 60
        self.assertEqual(spent, {"On hold": 60, "Planning": 30, "Seat wait": 150, "Mac wait": 55, "Copilot coding": 67,
                                 "CI running": 79, "Review": 20, "Other": 19})
        self.assertFalse([r for r in flow.interventions(f.snap) if r["n"] == 2])  # Its PR is no work around the factory.

    def test_a_merged_replay_changes_nothing_for_its_idea_even_when_it_names_it(self):
        s = built_on_a_mac()
        before = flow.Flow(s, NOW).record(1)
        for link in ({"part": [1, 5]}, {"fixes": [1, 5]}):
            s["items"] |= {5: item(5), 3: item(3, pr=True, head="mac-builder/1-901", created=t(11, 55), merged=t(11, 58),
                                               state="closed", closed=t(11, 58)) | link}
            s["runs"][11] = run(11, "mac-builder/1-901", created=t(11, 56))
            s["jobs"][11] = [job(9, "ci-ios-test", created=t(11, 56), started=t(11, 56), completed=t(11, 57), labels=["xcode-27"])]
            f = flow.Flow(s, NOW)
            self.assertEqual(f.record(1), before)
            self.assertEqual(f.prs_of[5], {3})  # What else it delivers still counts.

    def test_a_forks_branch_name_links_nothing(self):
        def pull(head):
            return {"number": 2, "head": {"ref": "mac-builder/1-900"} | head, "base": {"repo": {"id": 7}}, "body": ""}
        for head, prs in (({"repo": {"id": 7}}, [2]), ({"repo": {"id": 8}}, []), ({"repo": None}, [])):  # None: deleted fork.
            s = built_on_a_mac()
            s["items"][2] |= {k: v for k, v in flow_fetch.pull_facts(pull(head)).items() if k in ("head", "fork")}
            self.assertEqual(flow.Flow(s, NOW).record(1)["prs"], prs)

    def test_a_running_build_and_its_open_pr_are_work_although_parked(self):
        s = built_on_a_mac(state="open")
        del s["runs"][901], s["items"][2]
        f = flow.Flow(s, NOW)
        self.assertEqual((f.stage(1), f.step(1)[0]), ("Planned", "On hold until someone lifts it"))
        over, push = {"conclusion": "success", "completed": t(6)}, {"name": "push", "labels": ["ubuntu-24.04"], "conclusion": "success"}
        # The run says `in_progress` during its Linux check too: only the Mac's own job tells.
        for jobs, says, when in (([], "Waits for a free Mac", t(5, 15)), ([{"runner": False}], "Waits for a free Mac", t(5, 15)),
                                 ([{"runner": True}], "Being built on a Mac", t(5, 25)),
                                 # The run goes on after its Mac job: with a change to push, or just until it ends.
                                 ([over, {**push, "conclusion": None}], "Built, on its way to review", t(6)),
                                 ([over, {**push, "conclusion": "skipped"}], "Mac build ended, being checked", t(6)),
                                 ([over | {"conclusion": "skipped"}, push], "Built, on its way to review", t(6)),
                                 *(([over | {"conclusion": end}], "Mac build ended, being checked", t(6)) for end in ("skipped", "failure", "cancelled")),
                                 (None, "Mac build started, being checked", t(5, 15))):
            s["runs"][900] |= {"status": "in_progress", "conclusion": None}
            s["jobs"][900] = [s["jobs"][900][0], *(job(2, "build", None, 2, started=t(5, 25), completed=None, labels=["xcode-27"]) | j
                                                  for j in jobs)] if jobs is not None else None
            if jobs is None:
                del s["jobs"][900]
            self.assertEqual((f.stage(1), f.step(1)), ("Building", (says, flow.ts(when))))
        # Pushed without a pull request: it stands on another one (ADR 0026), until the factory says that it is dropped.
        s["runs"][900] |= {"status": "completed", "conclusion": "success", "updated": t(6)}
        for pushed, when in (({"mac-builder/11-900": None}, None), ({"mac-builder/1-900": "mac-builder/7-800"}, flow.ts(t(6)))):
            s["pushed"] = pushed
            self.assertEqual(flow.Flow(s, NOW).stage(1), "Built, waiting" if when else "Planned")
        self.assertEqual(flow.Flow(s, NOW).step(1)[0], "On hold until someone lifts it")  # It opens once nobody parks the idea.
        s["items"][1]["labels"].remove("factory:parked")
        for under, says in (({}, "waits for #7 to merge"), ({"merged": t(7), "state": "closed"}, "opens for review next"),
                            ({"state": "closed"}, "being checked"), ({"head": "other"}, "being checked")):
            s["items"][3] = item(3, pr=True, head="mac-builder/7-800") | under
            self.assertEqual(flow.Flow(s, NOW).step(1), ("Built, " + says, when))
        s["events"][1].append(said(t(7), "x\n\n<!-- factory-dropped:v1:900 -->"))
        f = flow.Flow(s, NOW)
        self.assertEqual((f.stage(1), f.step(1)[0]), ("Planned", "Planned, the factory checks when it can start"))
        s["runs"].clear()  # A repair of `main` no Mac may start on.
        s["events"][1].append(said(t(8), "No Mac starts on this.\n\n<!-- factory-repair-waits:v1:gone -->"))
        self.assertEqual(flow.Flow(s, NOW).step(1), ("Stopped, needs a look by hand", flow.ts(t(8))))
        s["events"][1].append(said(t(8, 1), "No Mac starts on this.\n\n<!-- factory-repair-waits:v1:moved -->"))
        self.assertEqual(flow.Flow(s, NOW).step(1)[0], "Planned, the factory checks when it can start")
        s["events"][1].append(said(t(8, 2), "This idea waits.\n\n<!-- factory-repair-waits:v1:under3_abcdef0 -->"))  # A build on top of #3, in conflict.
        conflict, planned = "Waits for #3 to merge, which conflicts with main", "Planned, the factory checks when it can start"
        for below, says in (({"sha": "abcdef01"}, conflict), ({}, conflict), ({"sha": "abc00000"}, planned), ({"state": "closed", "sha": "abcdef01"}, planned)):
            s["items"][3] = item(3, pr=True, head="mac-builder/7-800") | {"state": "open"} | below
            self.assertEqual(flow.Flow(s, NOW).step(1)[0], says)
        s["events"][1].append(ev("blocked_by_added", t(1), blocker=7))
        for link, says in (("fixes", conflict), ("part", "Waits for #7")):  # Only a part of #7: its merge won't end the wait.
            s["items"] |= {7: item(7), 3: item(3, pr=True, head="mac-builder/7-800", **{link: [7]}) | {"state": "open"}}
            self.assertEqual(flow.Flow(s, NOW).step(1)[0], says)
        s = built_on_a_mac(state="open") | {"pushed": {"mac-builder/1-900": None}}
        s["items"][2]["merged"] = None  # Closed: its branch is still there.
        self.assertEqual(flow.Flow(s, NOW).stage(1), "Planned")
        s = built_on_a_mac(state="open")
        s["items"][2] |= {"state": "open", "merged": None, "closed": None}
        self.assertEqual(flow.Flow(s, NOW).step(1), ("Tests passed, the factory checks if it can merge", flow.ts(t(8, 30))))

    def test_a_build_that_left_nothing_says_whether_the_factory_tries_again(self):
        mac = lambda **kw: job(1, "build", "cancelled", created=t(5), started=t(5), completed=t(5, 15), labels=["xcode-27"], runner=False) | kw
        agent = [["Agent", t(5, 5), t(5, 10)]]
        for changed, jobs, want in (
                ({}, [mac()], "Waits for a free Mac"),  # Nobody took it: it starts again by itself.
                ({"title": "Mac builder pilot, idea 1"}, [mac()], "Planned, the factory checks when it can start"),  # Later, as if never built.
                ({}, [mac(conclusion="skipped")], "Planned, the factory checks when it can start"),  # Refused on Linux.
                ({}, [mac(conclusion="failure", runner=True)], "Mac build failed early, being checked"),
                ({}, [mac(conclusion="failure", runner=True, steps=agent)], "Stopped, needs a restart by hand"),
                ({}, None, "Mac build failed, being checked"),
                ({"conclusion": "cancelled"}, None, "Stopped, needs a restart by hand"),
                ({"conclusion": "success"}, None, "Stopped, needs a restart by hand")):
            build = run(900, "main", "workflow_dispatch", flow.BUILDER, t(5), conclusion="failure",
                        title="Mac builder pilot, idea 1, newest version") | changed
            s = snap([item(1, labels=["plan:posted"])], {1: []}, [build], {} if jobs is None else {900: jobs})
            with self.subTest(want=want):
                self.assertEqual(flow.Flow(s, NOW).step(1)[0], want)
            turn = "Waits: the next Mac goes to #868's tests"  # Only instead of a line that says it may start by itself.
            may = want in ("Waits for a free Mac", "Planned, the factory checks when it can start")
            for free, line in (([], turn if may else want), ([1], want)):
                self.assertEqual(flow.Flow(s | {"first": ["#868's tests", free]}, NOW).step(1)[0], line)
            if want == "Waits for a free Mac":
                s["events"][1] = [said(t(6), "GitHub had no free Mac.\n\n<!-- factory-no-mac:v1:900 -->")]
                self.assertEqual(flow.Flow(s, NOW).step(1)[0], "Got no Mac, needs a restart by hand")
            # Started by hand after a merged part, it says the same. Started before, it is the build that made that part.
            missing = "A part is missing, needs a start by hand"
            for merged, says in ((t(3), missing if want.startswith("Planned") else want), (t(7), missing)):
                s = snap([item(1, labels=["plan:posted"]), item(2, pr=True, part=[1], created=t(2), merged=merged, state="closed", closed=merged)], {}, [build],
                         {} if jobs is None else {900: jobs})
                self.assertEqual(flow.Flow(s, NOW).step(1)[0], says)

    def test_a_parked_pull_request_of_a_build_stops_its_idea(self):
        # 2026-12-30, #884: "the factory checks if it can merge" while a review hold had stopped its pull request #909 for good.
        s = built_on_a_mac(state="open")
        s["items"][2] |= {"state": "open", "merged": None, "closed": None, "labels": ["factory:parked"]}
        s["events"][2].append(ev("labeled", t(10, 1), label="factory:parked"))
        self.assertEqual(flow.Flow(s, NOW).step(1), ("On hold until someone lifts it", flow.ts(t(10, 1))))
        s["events"][2][-1]["human"] = False
        self.assertEqual(flow.Flow(s, NOW).step(1), ("On hold, being checked", flow.ts(t(10, 1))))
        s["events"][2].append(said(t(10), f"Held: this pull request needs a clean factory review.\n\n<!-- factory-review-hold:v1:{'a' * 40} -->"))
        self.assertEqual(flow.Flow(s, NOW).step(1), ("Stopped, needs a restart by hand", flow.ts(t(10, 1))))
        s["items"][2] |= {"state": "closed", "closed": t(11)}  # Replaced: only the idea is still parked, which stops no build.
        s["items"][3] = item(3, pr=True, head="mac-builder/1-902", created=t(11))
        self.assertEqual(flow.Flow(s, NOW).step(1), ("Waits for its tests to start", flow.ts(t(11))))

    def test_a_start_refused_after_a_build_without_a_mac_ends_the_wait_for_one(self):
        # 2026-12-30, #885: no Mac at 15:30, started again at 15:53 and refused because of #909. Nothing is built: planned, as before.
        mac = lambda rid, conclusion: job(rid, "build", conclusion, created=t(5), started=t(5), completed=t(5), labels=["xcode-27"], runner=False)
        start = lambda rid, **kw: run(rid, "main", "workflow_dispatch", flow.BUILDER, conclusion="failure", title="Mac builder pilot, idea 1, newest version", **kw)
        same, blocked = {"same": {1: [[9], True]}}, [ev("blocked_by_added", t(1), blocker=7)]
        hand, waits = "Got no Mac, needs a restart by hand", "Waits for #9, it changes the same files"
        up = said(t(5, 30), "GitHub had no free Mac.\n\n<!-- factory-no-mac:v1:900 -->")
        for again, more, events, want, since in (
                (t(5, 23), same, [], waits, t(2)), (t(5, 23), same, blocked, "Waits for #7", t(2)),
                (t(5, 23), {}, [], "Planned, the factory checks when it can start", t(2)),
                (t(5, 23), {"first": ["#9's tests", []]}, [], "Waits: the next Mac goes to #9's tests", t(2)),
                (t(5, 23), same, [up], waits, t(5, 16)), (t(5, 23), {}, [up], hand, t(5, 16)),  # Given up: by hand.
                (t(5, 10), same, [], "Waits for a free Mac", t(5, 16))):  # Refused because the first still waited: that one starts again.
            s = snap([item(1, labels=["plan:posted"]), item(7)], {1: [ev("labeled", t(2), label="plan:posted"), *events]},
                     [start(900, created=t(5), updated=t(5, 16)), start(901, created=again)],
                     {900: [mac(1, "cancelled")], 901: [job(2, "start", "failure"), mac(3, "skipped")]}) | more
            with self.subTest(again=again, want=want):
                self.assertEqual(flow.Flow(s, NOW).step(1), (want, flow.ts(since)))

    def test_a_fix_keeps_its_round_until_it_has_run(self):
        def says(*starts, note="Fix round 1 of 2 for failed required checks: starting the Mac builder."):
            s = built_on_a_mac(state="open")
            s["items"][2] |= {"state": "open", "merged": None, "closed": None}
            s["events"][2].append(said(t(10), note))
            del s["runs"][901]
            for i, conclusion in enumerate(starts):
                s["runs"][901 + i] = s["runs"][900] | {"id": 901 + i, "attempt": 1, "created": t(10, i), "conclusion": conclusion,
                                                       "status": "completed" if conclusion else "queued"}
                s["jobs"][901 + i] = []
            return flow.Flow(s, NOW).step(1)[0]
        self.assertEqual(says(), "Fix round 1 of 2, being checked")
        self.assertEqual(says(None), "Fix round 1 of 2, waits for a free Mac")
        self.assertEqual(says("failure", None), "Fix round 1 of 2, waits for a free Mac")  # No Mac took the first start.
        self.assertEqual(says("success", None), "Fix started by hand, waits for a free Mac")

    def test_a_parked_idea_is_no_stall_while_its_build_or_pr_is_open(self):
        s = built_on_a_mac(state="open")
        stalls = lambda: flow_dashboard.model(s, NOW)["stalls"]
        s["items"][2] |= {"state": "open", "merged": None, "closed": None}
        self.assertEqual(stalls(), 0)
        del s["items"][2], s["runs"][901]  # The build ended without a change.
        self.assertEqual(stalls(), 1)
        s["runs"][900] |= {"status": "in_progress", "conclusion": None}
        self.assertEqual(stalls(), 0)

    def test_starting_a_build_by_hand_is_no_rescue(self):
        s = built_on_a_mac()
        s["runs"][900]["attempt"] = 1
        rescues = lambda: len(flow.Incidents(s, flow.Flow(s, NOW), flow.interventions(s), NOW).list)
        self.assertEqual(rescues(), 0)
        s["runs"][902] = s["runs"][900] | {"id": 902, "created": t(3), "started": t(3), "updated": t(4), "conclusion": "failure",
                                           "human": False, "title": "Mac builder pilot, idea 7"}
        self.assertEqual(rescues(), 0)  # Another idea's build failed before.
        s["runs"][902]["title"] = s["runs"][900]["title"]
        self.assertEqual(rescues(), 1)
        # Run again at 7:00: its first try may still have been going at 5:00, for up to three hours.
        s["runs"][902] |= {"attempt": 2, "started": t(7), "updated": t(8), "conclusion": "success"}
        for began, want in ((t(3), 0), (t(1, 30), 1)):
            s["attempts"] = {902: [[1, "bot", False, began, "failure"]]}
            self.assertEqual(rescues(), want)

    def test_planning_again_during_the_build_is_no_time_before_the_plan(self):
        s = built_on_a_mac()
        s["events"][1].append(ev("commented", t(6, 41), human=False, agent=["factory-planner", 802]))
        s["runs"][802] = run(802, "main", "issues", ".github/workflows/factory-planner.lock.yml", t(6, 30))
        self.assertEqual(flow.Flow(s, NOW).segments(1), flow.Flow(built_on_a_mac(), NOW).segments(1))

    def test_planning_needs_a_planner_at_work(self):
        filed = [ev("labeled", t(1), label="factory:parked"), ev("labeled", t(5), human=False, label="design:needed")]
        for ended, want in ((t(5, 1), "Planning"), (t(1, 2), "On hold")):  # Until the design was asked for, or skipped.
            planner = run(800, "main", "issues", ".github/workflows/factory-planner.lock.yml", t(1), updated=ended)
            f = flow.Flow(snap([item(1)], {1: filed}, [planner]), flow.ts(t(6)))
            self.assertEqual(f.segments(1)[0][2], want)

    def test_after_a_failed_plan_the_idea_waits_for_one(self):
        failed = [ev("labeled", t(2), human=False, label="factory:plan-failed")]
        f = flow.Flow(snap([item(1)], {1: failed}), flow.ts(t(6)))
        self.assertEqual([seg for *_, seg in f.segments(1, parts=True)], ["Planning", "Plan wait"])
        self.assertEqual(len(flow.Flow(snap([item(1)]), flow.ts(t(6))).segments(1, parts=True)), 1)

    def test_nobody_draws_while_an_idea_is_parked(self):
        events = [ev("labeled", t(2), human=False, label="design:needed"), ev("labeled", t(2), label="factory:parked"),
                  ev("unlabeled", t(5), label="factory:parked"), ev("labeled", t(6), human=False, label="design:approved")]
        f = flow.Flow(snap([item(1)], {1: events}), flow.ts(t(7)))
        self.assertEqual([(a.hour, seg) for a, _, seg in f.segments(1)],
                         [(1, "Planning"), (2, "On hold"), (5, "Design"), (6, "Planning")])  # The design label stayed on.

    def test_a_hold_ends_with_the_build_and_an_idea_with_its_close(self):
        events = [ev("labeled", t(2), label="factory:parked"), ev("assigned", t(3), to="Copilot")]
        f = flow.Flow(snap([item(1, state="closed", reason="completed", closed=t(4))], {1: events}), NOW)
        self.assertEqual([(a.hour, b.hour, seg) for a, b, seg in f.segments(1)],
                         [(1, 2, "Planning"), (2, 3, "On hold"), (3, 4, "Other")])

    def test_the_first_build_starts_the_work_and_the_newest_says_what_goes_on(self):
        s = built_on_a_mac(state="open")
        del s["items"][2]
        s["runs"][901] |= {"status": "in_progress", "conclusion": None}
        s["jobs"][901][0] |= {"conclusion": None, "completed": None}
        f = flow.Flow(s, NOW)
        self.assertEqual((f.record(1)["build_started"], f.step(1)), (flow.ts(t(5)), ("Being built on a Mac", flow.ts(t(11)))))


class IdeaTests(unittest.TestCase):
    def test_a_build_is_split_by_its_steps_and_saved_files(self):
        f = flow.Flow(built_on_a_mac(), NOW)
        mine = flow_idea.story(f, 1, {900: LOG})
        self.assertEqual({key: round(h * 60) for key, h in mine["sums"].items()}, {
            (0, "Planning"): 30, (1, "On hold"): 60, (1, "Seat wait"): 150, (2, "Mac wait"): 25, (2, "Setup"): 5,
            (2, "Trial"): 10, (2, "Copilot coding"): 15, (2, "Try"): 10, (2, "Round"): 20, (2, "Handover"): 7, (2, "Other"): 9,
            (3, "Quick checks"): 19, (3, "Mac wait"): 30, (3, "iPhone tests"): 60, (3, "Review"): 20, (3, "Other"): 10})
        every = [["build", t(5, 40), t(5, 45)], ["unit", t(5, 45), t(5, 50)], ["lint", t(5, 50), t(5, 51)],
                 ["look", t(5, 51), t(5, 55)], ["first", t(5, 55), t(6)], ["round", t(6, 20), t(6, 40)]]  # Cut off at 6:25.
        parts = flow_idea.lengths(flow_idea.story(f, 1, {900: every})["builds"][0])
        self.assertEqual({step: round(h * 60) for step, h in parts.items()}, {
            "Setup": 5, "Trial": 10, "Compile": 5, "Unit": 6, "Try": 4, "Copilot coding": 25, "Round": 5, "Handover": 7})
        self.assertFalse(mine["unread"])
        slices = [["Agent, slice 1", t(5, 40), t(6)], ["Agent, slice 2", t(6), t(6, 25)]]
        s = built_on_a_mac()
        s["jobs"][900][1]["steps"] = s["jobs"][900][1]["steps"][:2] + slices + s["jobs"][900][1]["steps"][3:]
        self.assertEqual(flow_idea.story(flow.Flow(s, NOW), 1, {900: LOG})["sums"], mine["sums"])
        # Run again: only the second try's files are left.
        s = built_on_a_mac()
        s["jobs"][900][0] |= {"runner": True, "started": t(5, 2), "steps": [["Agent, slice 1", t(5, 4), t(5, 15)]]}
        self.assertTrue(flow_idea.story(flow.Flow(s, NOW), 1, {900: LOG})["unread"])
        gone = flow_idea.story(f, 1, {})
        self.assertTrue(gone["unread"])
        self.assertEqual(round(gone["sums"][2, "Copilot coding"] * 60), 45)

    def test_a_lost_or_running_build_is_no_setup_and_no_waiting(self):
        s = built_on_a_mac()
        s["jobs"][900][1]["steps"] = s["jobs"][900][1]["steps"][:2] + [["Agent, slice 1", t(5, 40), None]]  # The Mac died.
        lost = flow_idea.story(flow.Flow(s, NOW), 1, {900: LOG})
        self.assertEqual((round(lost["sums"][2, "Setup"] * 60), len(lost["builds"])), (5, 1))
        s["jobs"][900][1]["steps"] = s["jobs"][900][1]["steps"][:1]  # It died before the agent.
        early = flow_idea.story(flow.Flow(s, NOW), 1, {})
        self.assertEqual((round(early["sums"][2, "Setup"] * 60), early["builds"], early["unread"]), (65, [], False))
        s = built_on_a_mac(state="open")
        del s["items"][2], s["runs"][901]
        s["runs"][900] |= {"status": "in_progress", "conclusion": None}
        s["jobs"][900] = [s["jobs"][900][0], s["jobs"][900][1] | {"completed": None, "steps": [["Agent", t(5, 40), None]]}]
        mine = flow_idea.story(flow.Flow(s, flow.ts(t(8))), 1, {})
        self.assertEqual((mine["building"], mine["unread"], (2, "Other") in mine["sums"]), (True, False, False))
        self.assertEqual(round(mine["sums"][2, "Copilot coding"], 2), 2.33)
        base = {"sums": {(3, "Review"): 1.0}, "count": 4, "from": NOW, "to": NOW, "rounds": None, "builds": None,
                "mac_count": 0, "unread": False}
        self.assertIn("A Mac build is running.", flow_idea.html(mine, base))

    def test_two_builds_at_a_time_count_each_moment_once(self):
        s = built_on_a_mac()
        s["runs"][901] |= {"created": t(5, 20)}
        s["jobs"][901] = [s["jobs"][900][1] | {"id": 8, "attempt": 1, "started": t(5, 45), "completed": t(6, 50)}]
        mine = flow_idea.story(flow.Flow(s, NOW), 1, {900: LOG})
        self.assertAlmostEqual(sum(mine["sums"].values()), 8)
        self.assertTrue(all(b == c for (_, b, *_), (c, *_) in zip(mine["road"], mine["road"][1:])))

    def test_a_repair_after_a_mac_build_belongs_to_testing(self):
        s = built_on_a_mac()
        s["events"][2] += [ev("copilot_work_started", t(8, 35), human=False), ev("copilot_work_finished", t(8, 40), human=False)]
        mine = flow_idea.story(flow.Flow(s, NOW), 1, {900: LOG})
        self.assertEqual(round(mine["sums"][3, "iPhone tests"] * 60), 60)
        self.assertEqual(round(mine["sums"][3, "Copilot coding"] * 60), 5)

    def test_durations_read_like_people_say_them(self):
        self.assertEqual([flow_idea.lasted(h) for h in (.004, .5, 2.5, 3, 22.4)], ["0 min", "30 min", "2h 30min", "3h", "22h"])

    def test_a_long_story_puts_every_step_in_its_chapter(self):
        mac, bot = ("xcode-27",), dict(human=False)
        events = {1: [ev("labeled", t(2), label="design:needed"), ev("unlabeled", t(3), label="design:needed"),
                      ev("labeled", t(3), label="design:approved", **bot),
                      ev("commented", t(4), agent=["factory-planner", 800], **bot), ev("labeled", t(4), label="plan:posted", **bot),
                      ev("labeled", t(4), label=flow.ASK, **bot), ev("unlabeled", t(5), label=flow.ASK, **bot),
                      ev("blocked_by_added", t(4), blocker=9), ev("assigned", t(6, 40), to="Copilot")],
                  9: [ev("closed", t(6))],
                  2: [ev("copilot_work_started", t(6, 40), **bot), ev("copilot_work_finished", t(7), **bot),
                      ev("copilot_work_started", t(9, 30), **bot), ev("copilot_work_finished", t(9, 45), **bot),
                      ev("added_to_merge_queue", t(10, 30), **bot), ev("merged", t(10, 50), **bot)]}
        pr = item(2, pr=True, fixes=[1], created=t(6, 40), merged=t(10, 50), state="closed", closed=t(10, 50))
        runs = [run(800, "main", "issues", ".github/workflows/factory-planner.lock.yml", t(3, 45)),
                run(10, pr["head"], created=t(7), updated=t(9), conclusion="failure"),
                run(11, pr["head"], created=t(9, 45), updated=t(10, 20))]
        jobs = {10: [job(1, "ci-core", created=t(7), started=t(7), completed=t(7, 20)),
                     job(2, "paths", created=t(7, 20), started=t(7, 20), completed=t(7, 30)),
                     job(3, "ci-ios-test", "failure", created=t(7, 30), started=t(8), completed=t(9), labels=mac)],
                11: [job(4, "ci-core", created=t(9, 45), started=t(9, 45), completed=t(10, 20))]}
        items = [item(1, state="closed", reason="completed", closed=t(10, 50)), pr, item(9, state="closed", closed=t(6))]
        mine = flow_idea.story(flow.Flow(snap(items, events, runs, jobs), NOW), 1, {})
        self.assertEqual({key: round(h * 60) for key, h in mine["sums"].items()}, {
            (0, "Plan wait"): 105, (0, "Design"): 60, (0, "Planning"): 15, (0, "Owner wait"): 60, (1, "Blocked"): 60,
            (1, "Seat wait"): 40, (2, "Copilot coding"): 20, (3, "Quick checks"): 55, (3, "Gate wait"): 10, (3, "Mac wait"): 30,
            (3, "iPhone tests"): 60, (3, "Fix rounds"): 30, (3, "Copilot coding"): 15, (3, "Other"): 10, (4, "Merge queue"): 20})
        kinds = Counter()
        for (_, step), h in mine["sums"].items():
            kinds[flow_idea.STEPS[step][2]] += round(h * 60)
        self.assertEqual(kinds, {"work": 60 + 15 + 20 + 15, "test": 55 + 60, "wait": 105 + 60 + 60 + 40 + 10 + 30 + 30 + 10 + 20})
        page = flow_idea.html(mine, None, mine)
        for chapter in ("4h", "1h 40min", "20 min", "3h 30min"):  # Plan, wait, build and merge, test and fix.
            self.assertIn(f"</i><b>{chapter}</b></div>", page)

    def test_copilots_first_session_ends_the_build(self):
        pr = item(2, pr=True, fixes=[1], created=t(3), merged=t(8), state="closed", closed=t(8))
        work = [ev(f"copilot_work_{what}", when, human=False) for what, when in (
            ("started", t(3)), ("finished", t(4)), ("started", t(6)), ("finished", t(7)))]
        s = snap([item(1, state="closed", reason="completed", closed=t(8)), pr], {2: work})
        self.assertEqual({key: round(h) for key, h in flow_idea.story(flow.Flow(s, NOW), 1, {})["sums"].items()},
                         {(0, "Planning"): 2, (2, "Copilot coding"): 1, (3, "Other"): 3, (3, "Copilot coding"): 1})

    def test_rounds_say_how_they_ended(self):
        s = built_on_a_mac()
        s["runs"][10] |= {"attempt": 2, "started": t(7, 20)}
        s["attempts"] = {10: [[1, "bot", False, t(6, 40), "failure"]]}
        s["jobs"][10] = [job(7, "ci-ios-test", "cancelled", 1, t(7), t(7), t(7, 15), ("xcode-27",), runner=False),
                         s["jobs"][10][1] | {"attempt": 2}]
        self.assertEqual([end for _, end in flow_idea.rounds(flow.Flow(s, NOW), [2])], ["no Mac", "passed"])
        ended = lambda i: flow_idea.rounds(flow.Flow(s, NOW), [2])[i][1]
        for conclusion, says in (("cancelled", "stopped"), ("failure", "failed")):
            s["runs"][10]["conclusion"] = conclusion
            self.assertEqual(ended(1), says)
        # One Mac never came, the other one's tests failed by themselves or were stopped with it.
        s["jobs"][10].append(job(8, "ci-ios-screens", "failure", 1, t(7), t(7), t(7, 10), ("xcode-27",)))
        for cause, says in (("Other shard failed", "no Mac"), ("Test failed", "failed")):
            s["annotations"] = {8: cause}
            self.assertEqual(ended(0), says)
        s["jobs"][10].pop()
        s["runs"][10] |= {"status": "in_progress", "conclusion": None}
        s["jobs"][10][1] |= {"completed": None, "conclusion": None}
        self.assertEqual(flow_idea.rounds(flow.Flow(s, flow.ts(t(8))), [2])[1],
                         ([(flow.ts(t(7)), flow.ts(t(7, 30)), "Mac wait"), (flow.ts(t(7, 30)), flow.ts(t(8)), "iPhone tests")],
                          "running"))

    def test_typical_is_the_middle_half_of_the_week_before(self):
        items = []
        for n, (day, lead) in enumerate(((10, 1), (18, 1), (18, 4), (19, 6), (19, 20)), start=11):  # The first is too old.
            merged = datetime(2026, 12, day, 22, tzinfo=timezone.utc)
            filed = (merged - timedelta(hours=lead)).strftime(flow_fetch.FMT)
            items += [item(n, created=filed, state="closed", reason="completed", closed=t(22, day=day)),
                      item(100 + n, pr=True, fixes=[n], created=filed, merged=t(22, day=day), state="closed",
                           closed=t(22, day=day))]
        items += [item(50, title="Factory canary", state="closed", reason="completed", closed=t(23, day=18)),
                  item(150, pr=True, fixes=[50], merged=t(23, day=18), state="closed", closed=t(23, day=18))]
        s = built_on_a_mac()  # An idea built on a Mac is no typical one, its build and the replay are averaged apart.
        both = snap(items + list(s["items"].values()), s["events"], s["runs"].values(), s["jobs"])
        both["runs"][20] = run(20, items[5]["head"], created=t(21, day=18), updated=t(21, 50, day=18))  # One round.
        both["jobs"][20] = [job(20, "ci-ios-test", created=t(21, day=18), started=t(21, 10, day=18), completed=t(21, 50, day=18),
                                labels=["xcode-27"])]
        base = flow_idea.typical(flow.Flow(both, NOW), {900: LOG, 901: []})
        self.assertEqual((base["count"], round(sum(base["sums"].values()), 3)), (4, 5))
        self.assertEqual((base["mac_count"], round(sum(base["builds"].values()) * 60), base["unread"]), (2, 59, True))
        self.assertEqual((base["rounds"][0], round(base["rounds"][1]["iPhone tests"] * 60)), (.5, 40))
        # Once the change is merged, "before" ends there.
        items.append(item(flow_idea.CHANGE, pr=True, merged=t(0, day=19), state="closed", closed=t(0, day=19)))
        base = flow_idea.typical(flow.Flow(snap(items + list(s["items"].values()), s["events"], s["runs"].values(), s["jobs"]),
                                           NOW), {900: LOG})
        self.assertEqual((base["count"], base["builds"]), (2, None))  # Both builds came after it.
        self.assertIsNone(flow_idea.typical(flow.Flow(snap([]), NOW), {}))

    def test_the_view_uses_plain_words_and_escapes_titles(self):
        f = flow.Flow(built_on_a_mac(), NOW)
        mine = flow_idea.story(f, 1, {900: LOG})
        base = {"sums": {(3, "iPhone tests"): 4.0, (1, "Blocked"): 12.0}, "count": 4, "from": NOW, "to": NOW,
                "rounds": (3.0, {"Mac wait": .5, "iPhone tests": 1.0}), "builds": {"Copilot coding": 1.0, "Round": 1.0},
                "mac_count": 6, "unread": False}
        page = flow_idea.html(mine, base)
        self.assertIn("Show &lt;b&gt;sides&lt;/b&gt;", page)
        self.assertIn("8h <span>from idea to merged</span>", page)
        self.assertEqual(re.findall(r"<b>([^<]+)</b><span>(working|testing|waiting)</span>", page),
                         [("1h 17min", "working"), ("1h 59min", "testing"), ("4h 44min", "waiting")])
        self.assertIn("Macs worked on this idea for 125 min: 65 building it, 60 testing it.", page)
        self.assertIn("middle half of the 4 ideas merged", page)
        self.assertIn("1 build, 1h 7min. Before, a build took 2h on average.", page)
        self.assertIn("1 round, 1h 30min: ✓ 1 passed. Before: about 3 rounds, 1h 30min each.", page)
        for word in ("ci-", "factory:", "CI running", "Seat wait", "Gate wait", "slice", "None"):
            self.assertNotIn(word, page)
        beside = flow_idea.html(mine, base, mine)
        for words in ("#1: 8h", "The other idea: 1 build, 1h 7min.", "The other idea: 1 round, 1h 30min."):
            self.assertIn(words, beside)
        self.assertNotIn("<b>sides", beside)
        self.assertNotIn("built by hand", page)
        s = built_on_a_mac(state="open")
        s["items"][2]["head"], s["items"][2]["part"] = "fix/by-hand", [1]
        by_hand = flow_idea.html(flow_idea.story(flow.Flow(s, NOW), 1, {900: LOG}), base)
        self.assertIn("built by hand", by_hand)
        self.assertIn("from idea to now, not merged yet", by_hand)
        self.assertIn("before: 16h</span>", by_hand)  # No green arrow for an idea that isn't done.
        self.assertNotIn("delta good", by_hand)
        young = flow_idea.story(flow.Flow(snap([item(1, created=t(12))]), NOW), 1, {})  # Filed as the data was read.
        for page in (flow_idea.html(mine, base, young), flow_idea.html(young, base, young), flow_idea.html(young, base)):
            self.assertNotRegex(page, "delta (good|bad)")
        long = mine | {"sums": {(3, "Other"): 61.0}, "road": [(NOW - timedelta(hours=61), NOW, "Other", 3)]}
        self.assertEqual(re.findall(r">(\d+h)</span>", flow_idea.html(long, base).split('class="ticks"')[1].split("</div>")[0]),
                         ["0h", "10h", "20h", "30h", "40h", "50h", "60h"])
        self.assertIn("<b>61h</b><span>–</span></li>", flow_idea.html(long, base))
        lost, says = flow_idea.story(f, 1, {}), "couldn't be read"
        for args, want in (((mine, base), False), ((mine, base | {"unread": True}), True), ((mine, base, lost), True),
                           ((lost, base), True), ((mine, base | {"unread": True}, mine), False)):
            self.assertEqual(says in flow_idea.html(*args), want)


class DeployTests(unittest.TestCase):
    def test_a_planned_deploy_is_no_rescue_but_its_rerun_is(self):
        by_hand = dict(event="workflow_dispatch", trigger="owner", human=True)
        first_try = run(10, "main", path=".github/workflows/supabase-deploy.yml", conclusion="failure", **by_hand)
        wake = run(11, "main", path=flow.CONTROLLER, created=t(4), **by_hand)
        def rescues(runs, attempts=None):
            s = snap([], runs=runs, attempts=attempts)
            return [i["cause"] for i in flow.Incidents(s, flow.Flow(s, NOW), flow.interventions(s), NOW).list]
        self.assertEqual(rescues([first_try]), [])
        self.assertEqual(rescues([first_try | {"path": ".github/workflows/feed-timer.yml"}]), [])  # Started by hand only.
        self.assertEqual(rescues([first_try, wake]), ["Manual wake"])
        fresh = first_try | {"id": 12, "created": t(5), "conclusion": "success", "title": "Any title"}
        self.assertEqual(rescues([first_try, fresh]), ["Manual wake"])  # A new start after a failed deploy.
        self.assertEqual(rescues([first_try | {"conclusion": "success"}, fresh]), [])
        # Judged by what was known at 5:00, not by a re-run at 7:00 that changed the result.
        later = first_try | {"attempt": 2, "started": t(7), "updated": t(8), "conclusion": "success", "human": False}
        rerun = {10: [[1, "bot", False, t(2), "failure"]]}
        self.assertEqual(rescues([later | {"event": "push"}, fresh], rerun), ["Manual wake"])
        passed = {10: [[1, "bot", False, t(2), "success"]]}
        self.assertEqual(rescues([later | {"event": "push", "conclusion": "failure"}, fresh], passed), [])
        again = first_try | {"attempt": 2, "started": t(3), "conclusion": "success"}
        self.assertEqual(rescues([again], {10: [[1, "owner", True, t(2), "failure"]]}), ["CI re-run"])


class SpyPage:
    """Stands in for `flow_page.Page`: ci-core has no Plotly. Keeps the traces of every chart."""

    def __init__(self, m):
        self.m, self.drawn = m, []

    def figure(self):
        page = self

        class Figure:
            def __init__(self):
                self.traces = []

            def add_bar(self, **trace):
                self.traces.append(trace)
            add_scatter = add_bar

            def update_xaxes(self, **_):
                pass
            update_traces = update_layout = update_xaxes
        return Figure()

    def chart(self, fig, *_, **__):
        self.drawn.append(fig.traces)
        return "[chart]"


class FrontTests(unittest.TestCase):
    def model(self, hours_ago, seg="Seat wait", now=NOW, **changed):
        merged = [now - timedelta(hours=h) for h in hours_ago]
        return {"now": now, "days": [now.date() - timedelta(days=i) for i in range(20, -1, -1)], "incidents": [],
                "missing": 0, "stalls": 0, "stuck": False, "ideas": [], "shipped": [{"n": n, "merged": at} for n, at in enumerate(merged)],
                "segments": {n: [(at - timedelta(hours=6), at - timedelta(hours=2), seg),
                                 (at - timedelta(hours=2), at, "CI running")] for n, at in enumerate(merged)}} | changed

    def answers(self, hours_ago, tz=timezone.utc, **changed):
        return flow_front.answers(self.model(hours_ago, **changed), tz)

    def test_headline_compares_a_day_with_the_week_before_it(self):
        week = [30 + 12 * i for i in range(14)]  # Two a day.
        for recent, start in (([1], "Slower: 1 idea shipped in the last 24 hours, 2 a day the week before."),
                              ([1, 2], "About the usual pace: 2 ideas"), ([1, 2, 3], "Faster: 3 ideas")):
            line = flow_front.headline(self.answers(recent + week))
            self.assertTrue(line.startswith(start), line)
            self.assertTrue(line.endswith("In the last 7 days most time went to waiting in line: 4 of 6 hours per idea."),
                            line)
        self.assertTrue(flow_front.headline(self.answers([1, 50])).startswith("Faster: 1 idea shipped"))
        self.assertTrue(flow_front.headline(self.answers([50])).startswith("Slower: 0 ideas shipped"))
        self.assertEqual(flow_front.headline(self.answers([])),
                         "About the usual pace: 0 ideas shipped in the last 24 hours, 0 a day the week before.")
        # An unread test run would pass as building time: no claim about where the time went.
        self.assertNotIn("most time", flow_front.headline(self.answers([1], missing=1)))

    def test_nothing_looks_better_while_reads_are_missing_or_work_is_stuck(self):
        def line(merges=(1,), **changed):
            before = {"start": NOW - timedelta(hours=30)}
            return flow_front.rescues(self.answers(merges, incidents=[before], **changed))
        self.assertIn("delta good", line())
        self.assertNotIn("could not be read", line())
        for changed, why in (({"missing": 2}, "could not be read"), ({"stalls": 1}, "but something is stuck"),
                             ({"stuck": True}, "but something is stuck"), ({"merges": ()}, "but nothing shipped")):
            self.assertIn(why, line(**changed))
            self.assertNotIn("delta good", line(**changed))
        faster = self.model([1, 30])
        faster["segments"][1] = [(NOW - timedelta(hours=60), NOW - timedelta(hours=30), "Seat wait")]
        for missing in (0, 3):
            hours = flow_front.answers(faster | {"missing": missing}, timezone.utc)["hours"]
            for part in (flow_front.total(hours), flow_front.key(hours)):
                self.assertEqual("delta good" in part, not missing)

    def test_right_now_lists_every_open_idea_what_needs_him_first(self):
        idea = lambda n, stage, now: {"n": n, "title": f"<b>{n}", "url": "u", "stage": stage, "now": now}
        ago = lambda minutes: NOW - timedelta(minutes=minutes)
        ideas = [idea(1, "Planned", ("Waits for #8", ago(600))), idea(2, "In CI", ("Being tested", ago(30))), idea(3, "In CI", ("In review", ago(300))),
                 idea(4, "Shipped", None), idea(7, "Planned", ("Stopped, needs a restart by hand", ago(4))),
                 idea(8, "Planned", ("Stopped until you lift it", ago(3))), idea(5, "Idea", ("Waits for your answer", None)), idea(6, "In CI", ("Being tested", None))]
        page = flow_front.right_now(self.answers([], ideas=ideas), NOW)
        self.assertEqual(re.findall(r">#(\d+)</a>", page), ["8", "5", "7", "3", "2", "6", "1"])
        self.assertIn("&lt;b&gt;3</span><span>In review</span><b>5 h</b>", page)
        self.assertEqual(re.findall(r"<b>(.*?)</b>", page), ["3 min", "–", "4 min", "5 h", "30 min", "–", "10 h"])
        self.assertIn("No open ideas", flow_front.right_now(self.answers([]), NOW))

    def test_waiting_in_line_opens_to_its_parts(self):
        rows = flow_front.key(self.answers([1, 30], seg="Blocked")["days"])
        self.assertEqual(rows.count("<details>"), 1)
        self.assertIn("blocked by another idea 4 h, on hold 0 h, waiting for a slot 0 h", rows)

    def test_a_window_without_shipped_ideas_shows_no_hours_and_no_trend(self):
        for merges, big in (([30], "<p class=\"big\">– <span class=\"delta\">no idea shipped</span></p>"),
                            ([1], "<p class=\"big\">6 h <span class=\"delta\">no idea shipped the day before</span></p>")):
            hours = self.answers(merges)["hours"]
            self.assertEqual(flow_front.total(hours), big)
            for page in (flow_front.key(hours), flow_front.total(hours)):
                self.assertFalse(re.search("delta (good|bad)|from ", page), page)
        self.assertIn("from 6 h the day before", flow_front.total(self.answers([1, 30])["hours"]))

    def test_days_and_hours_count_the_same_merges(self):
        a = self.answers([1, 13, 30, 24 * 8])
        self.assertEqual(a["days"]["ships"][-3:], [0, 2, 1])  # Noon: 1 h ago is today, 13 h and 30 h ago yesterday.
        self.assertEqual((a["days"]["pace"], a["hours"]["pace"]), ((3 / 7, 1 / 7), (2, 1)))
        self.assertEqual((a["hours"]["ships"][-1], a["hours"]["ships"][-3], len(a["hours"]["ships"])), (2, 1, 49))
        self.assertEqual(self.answers([12])["days"]["ships"][-2:], [0, 1])  # Midnight belongs to the day it starts.
        self.assertEqual(self.answers([0])["last"], 1)  # Merged in the second the data was read.
        self.assertEqual(sorted(s for segs in flow_front.GROUPS.values() for s in segs), sorted(flow.SEGMENTS))
        for now, line in zip(a["days"]["spent"], a["days"]["line"]):
            self.assertAlmostEqual(sum(line.values()), now["Waiting in line"])

    def test_days_follow_the_clock_of_that_day(self):
        # Los Angeles left winter time on March 14, 2027; 07:30 UTC on the 13th was still the evening of the 12th.
        now = datetime(2027, 3, 16, 12, tzinfo=timezone.utc)
        merged = (now - datetime(2027, 3, 13, 7, 30, tzinfo=timezone.utc)) / timedelta(hours=1)
        here = os.environ.get("TZ")
        self.addCleanup(lambda: (os.environ.pop("TZ") if here is None else os.environ.update(TZ=here), time.tzset()))
        os.environ["TZ"] = "America/Los_Angeles"
        time.tzset()
        for tz in (None, ZoneInfo("America/Los_Angeles")):
            days = self.answers([merged], tz, now=now)["days"]
            self.assertEqual([x for x, count in zip(days["x"], days["ships"]) if count], ["2027-03-12"])
            autumn = self.answers([], tz, now=datetime(2027, 11, 8, 0, tzinfo=timezone.utc))["hours"]["x"]
            self.assertEqual(len(set(autumn)), 49)

    def test_the_average_line_waits_for_seven_days_of_data(self):
        m = self.model([1]) | {"days": [NOW.date() - timedelta(days=i) for i in range(9, -1, -1)]}
        for tz in (timezone.utc, timezone(timedelta(hours=5, minutes=30))):
            days = flow_front.answers(m, tz)["days"]
            first = next(x for x, value in zip(days["x"], days["week"]) if value is not None)
            self.assertEqual(first, "2026-12-17" if tz is timezone.utc else "2026-12-18")
            self.assertEqual((days["week"][-2], days["week"][-1]), (0, 1 / 7))

    def test_page_shows_days_first_with_a_switch_and_no_bar_for_an_empty_window(self):
        page = SpyPage(self.model([30]))
        html = flow_front.html(page)
        shown = re.findall(r'data-view="(\w+)"( hidden)?', html)
        self.assertEqual(shown, [("days", ""), ("hours", " hidden")])
        self.assertEqual(re.findall(r'<button type="button" value="(\w+)"', html), [view for view, _ in shown])
        self.assertEqual(html.count("[chart]"), 4)
        order = [html.index(part) for part in ('class="answer"', "Manual rescues", "Ideas shipped", "Where the time goes",
                                               "Right now")]
        self.assertEqual(order, sorted(order))
        spending = page.drawn[3]
        self.assertEqual([trace["y"][-1] for trace in spending], [None] * len(flow_front.GROUPS))
        self.assertIn(4.0, spending[1]["y"])

    def test_a_real_snapshot_reaches_the_page(self):
        pr = item(2, pr=True, fixes=[1], merged=t(9), state="closed", closed=t(9))
        shipped = item(1, state="closed", reason="completed", closed=t(9))
        stuck = item(3, labels=["factory:stalled", flow.ASK], title="Stuck idea")
        s = snap([shipped, pr, stuck], {3: [ev("labeled", t(6), human=False, label=flow.ASK)]})
        html = flow_front.html(SpyPage(flow_dashboard.model(s, NOW)))
        self.assertIn("Faster: 1 idea shipped in the last 24 hours, 0 a day the week before.", html)
        self.assertIn("<span>Waits for your answer</span><b>6 h</b>", html)
        self.assertIn("but something is stuck", html)

    def test_the_timeline_leaves_out_what_no_pixel_shows(self):
        from scripts.factory import flow_page
        page = SpyPage(self.model([], ideas=[{"n": 1, "title": "Idea", "merged": NOW, "open": False, "filed": NOW, "stage": "Shipped"}]))
        page.x, page.dates = [], page.m["days"]
        page.m["segments"][1] = [(NOW - timedelta(minutes=a), NOW - timedelta(minutes=b), seg) for a, b, seg in (
            (90, 60, "CI running"), (60, 59.5, "Other"), (59.5, 58.5, "Review"))]
        flow_page.time_goes(page)
        self.assertEqual([bar["name"] for bar in page.drawn[0]], ["CI running", "Review"])

    def test_every_name_of_the_model_has_a_place_on_the_page(self):
        from scripts.factory import flow_page
        paths = [(flow.BUILDER, "workflow_dispatch"), (flow.AGENT_QA, "schedule"), (flow.CI, "pull_request"),
                 (flow.CI, "merge_group"), (flow.CI, "push")]
        self.assertLessEqual({flow.mac_category(run(1, "x", event, path), job(1, "x")) for path, event in paths},
                             set(flow_page.MAC_COLORS))  # A missing one stops the whole page.
        self.assertEqual(set(flow_page.SEGMENT_COLORS) - {"TestFlight"}, set(flow.SEGMENTS))
        self.assertEqual({seg for segs in flow_front.GROUPS.values() for seg in segs}, set(flow.SEGMENTS))
        self.assertLessEqual(set(flow.SEGMENT_OF) - {"Mac build"}, set(flow_idea.STEPS))

    def test_older_charts_stay_under_one_closed_section(self):
        from scripts.factory import flow_page
        names = ("interventions", "throughput", "lead_time", "time_goes", "sankey", "ci_health", "owner_load", "tiles")
        page = SpyPage(self.model([1]))
        page.markers = []
        with patch.multiple(flow_page, Page=lambda m, markers: page, **{n: lambda _, n=n: f"[{n}]" for n in names}):
            html = flow_page.render(page.m, [])
        front, rest = html.split("<details class='all'><summary>All charts</summary>")
        self.assertIn(flow_page.IDEA, front)
        self.assertIn('class="answer"', front)
        for name in names:
            self.assertNotIn(f"[{name}]", front)
            self.assertIn(f"[{name}]", rest)


class InterventionTests(unittest.TestCase):
    def test_counts_human_actions_by_kind_and_skips_factory_and_copilot_writes(self):
        idea = item(1)
        pr = item(2, pr=True, fixes=[1], created=t(5))
        laptop = item(3, pr=True, head="infra/x", by="owner", human=True, created=t(6))
        events = {1: [ev("commented", t(2), marker=False, copilot=False, url="u1"),
                      ev("commented", t(2, 2), human=False, marker=False, copilot=False, ask=True),
                      ev("commented", t(2, 3), marker=False, copilot=False),
                      ev("commented", t(2, 4), human=False, marker=False, copilot=False, answer="reaction",
                         answered=t(2, 1)),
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
        shipped = item(4, pr=True, fixes=[5], merged=t(7), state="closed", closed=t(7))
        events[4] = [ev("merged", t(7)), ev("closed", t(7))]
        events[5] = [ev("closed", t(7, 1))]
        rows = flow.interventions(snap([idea, pr, laptop, shipped, item(5)], events, [controller, dispatch, rerun],
                                       attempts={22: [[1, "bot", False, t(2)], [2, "bot", False, t(3)]]}))
        got = [(r["code"], r["n"], r["what"]) for r in rows]
        self.assertEqual(sorted(got, key=str), sorted([
            ("a", 1, "Comment"), ("g", 1, "Decision"), ("g", 1, "Decision (emoji)"), ("d", 1, "Labeled shelved"),
            ("u", 1, "Assigned Copilot"), ("d", 4, "Merged"),
            ("b", 2, "@copilot comment"), ("b", 2, "PR review"), ("f", 2, "Commit on a Copilot branch"),
            ("e", 3, "PR built off-factory"), ("c", None, "Dispatched ci.yml"),
            ("c", None, "Re-ran ci.yml (attempt 3)"), ("x", 1, "Assigned Copilot (automation)"),
            ("x", 1, "Assigned owner (automation)"), ("x", 2, "Assigned Copilot (automation)"), ("x", 4, "Closed by a merge"), ("x", 5, "Closed by a merge")],
            key=str))

    def test_timeline_facts_keep_flags_not_comment_text(self):
        row = {"event": "commented", "created_at": t(1), "actor": {"login": "owner", "type": "User"},
               "body": "@copilot try again\n\n<!-- factory-watchdog:nudge:v1:abc -->", "html_url": "u"}
        facts = event_facts(row)
        self.assertEqual((facts["copilot"], facts["marker"], facts["human"]), (True, True, True))
        self.assertNotIn("try again", repr(facts))
        plan = {"event": "commented", "created_at": t(1), "actor": {"login": "bot", "type": "Bot"}, "body": "Factory plan (v1)\n"
                '<!-- gh-aw-execution: {"version":1,"aw_workflow_id":"factory-planner","run_id":"800","run_attempt":"1"} -->'}
        self.assertEqual(event_facts(plan)["agent"], ["factory-planner", 800])
        self.assertNotIn("agent", event_facts(plan | {"actor": {"login": "owner", "type": "User"}}))  # A quote is no run.
        commit = {"event": "committed", "author": {"name": "owner"},
                  "committer": {"name": "GitHub", "email": "noreply@github.com", "date": t(2)}}
        self.assertEqual((event_facts(commit)["web"], event_facts(commit)["human"]), (True, False))


class PartOfIncidentTests(unittest.TestCase):
    def test_a_red_part_of_pr_does_not_make_the_idea_held(self):
        pr = item(2, pr=True, part=[1], state="closed", closed=t(6))
        red = run(10, pr["head"], created=t(4), conclusion="failure")
        s = snap([item(1), pr], {1: [ev("commented", t(8), marker=False, copilot=True)]}, [red])
        rows = flow.Incidents(s, flow.Flow(s, NOW), flow.interventions(s), NOW).rows
        self.assertEqual([r["cls"] for r in rows], ["unknown"])


class IncidentTests(unittest.TestCase):
    def incidents(self, items, events, runs=(), attempts=None):
        data = snap(items, events, runs, attempts=attempts)
        f = flow.Flow(data, NOW)
        return flow.Incidents(data, f, flow.interventions(data), NOW)

    def test_off_factory_fix_for_a_held_item_is_one_incident_and_merge_closures_are_side_effects(self):
        held = item(5, by="bot", human=False, state="closed", reason="completed", closed=t(6, 1))
        fix = item(4, pr=True, head="fix/seed", by="owner", human=True, created=t(2), fixes=[5], merged=t(6),
                   state="closed", closed=t(6))
        events = {5: [ev("labeled", t(1), human=False, label="factory:parked"), ev("closed", t(6, 1))],
                  4: [ev("labeled", t(3), label="factory:blocked"), ev("unlabeled", t(4), label="factory:blocked"),
                      ev("added_to_merge_queue", t(5)), ev("merged", t(6)), ev("closed", t(6))]}
        inc = self.incidents([held, fix], events)
        self.assertEqual([(i["key"], i["recovered"], i["cause"]) for i in inc.list], [(5, flow.ts(t(6)), "Off-factory fix")])
        classes = Counter((r["code"], r["cls"]) for r in inc.rows)
        self.assertEqual(classes[("x", "automation")], 2)
        # The person set factory:blocked and lifted it: an owner hold, input rather than recovery.
        self.assertEqual(classes[("d", "owner")], 2)
        self.assertEqual([a["what"] for a in inc.list[0]["actions"]], ["PR built off-factory", "Added to merge queue",
                                                                        "Merged"])

    def test_steering_unstick_and_commits_on_a_red_pr_are_one_incident_until_green(self):
        idea = item(8, labels=["plan:posted"])
        pr = item(9, pr=True, fixes=[8], created=t(1))
        runs = [run(30, pr["head"], created=t(1, 30), updated=t(1, 50), conclusion="failure"),
                run(31, pr["head"], created=t(6), updated=t(7), conclusion="success"),
                run(32, pr["head"], created=t(7, 10), updated=t(7, 20), conclusion="failure")]
        events = {9: [ev("commented", t(2), marker=False, copilot=True),
                      ev("labeled", t(3), human=False, label="factory:stalled"),
                      ev("unlabeled", t(4), label="factory:stalled"),
                      ev("committed", t(5), human=False, web=False), ev("committed", t(5), human=False, web=False),
                      ev("commented", t(7, 30), marker=False, copilot=True)],
                  8: [ev("commented", t(1, 5), human=False, marker=False, copilot=False, answer="reaction",
                         answered=t(1, 2)),
                      ev("labeled", t(1, 10), label="factory:halt")]}
        inc = self.incidents([idea, pr], events, runs)
        self.assertEqual([(i["key"], len(i["actions"]), i["recovered"]) for i in inc.list],
                         [(9, 4, flow.ts(t(7))), (9, 1, None)])
        owner = sorted(r["what"] for r in inc.rows if r["cls"] == "owner")
        self.assertEqual(owner, ["Decision (emoji)", "Labeled factory:halt"])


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


class LinkTests(unittest.TestCase):
    def test_closing_links_query_is_balanced_and_keeps_same_repo_issues(self):
        seen = []
        def answer(query):
            seen.append(query)
            return {"repository": {"p7": {"closingIssuesReferences": {"nodes": [
                {"number": 3, "repository": {"nameWithOwner": "example/project"}},
                {"number": 9, "repository": {"nameWithOwner": "other/repo"}}]}}, "p8": None}}
        source = flow_fetch.Source("example/project")
        with patch.object(source, "graphql", side_effect=answer):
            self.assertEqual(flow_fetch.closing_links(source, [7, 8]), {7: [3], 8: []})
        self.assertEqual(seen[0].count("{"), seen[0].count("}"))


class CiHealthTests(unittest.TestCase):
    def test_mac_jobs_and_red_causes(self):
        runs = [run(10, "copilot/a", conclusion="failure"), run(11, "main", "merge_group", conclusion="failure"),
                run(12, "copilot/b", conclusion="cancelled")]
        mac = ("xcode-27",)
        jobs = {10: [job(1, "ci-ios-test", "failure", labels=mac), job(2, "ci-ios-screens", "failure", labels=mac),
                     job(3, "ci-core", "success")] + [  # #580: a re-run's copy (created later, run 51084429014) drops.
                    job(6, "ci-ios-timer", "success", 1, labels=mac, started=t(2, 40), completed=t(3, 10)),
                    job(7, "ci-ios-timer", "success", 2, t(4), labels=mac, started=t(2, 40), completed=t(3, 10))],
                12: [job(5, "ci-ios-test", "cancelled", labels=mac, runner=False, started=None, completed=None)],
                11: [job(4, "ci-ios-test", "cancelled", labels=mac, runner=False, started=None, completed=None)]}
        rows = flow.mac_jobs(snap([], runs=runs, jobs=jobs))
        self.assertEqual([(round(r["minutes"]), r["wait"]) for r in rows if r["at"] == flow.ts(t(2, 40))], [(30, 40.0)])
        rows = [r for r in rows if r["at"] != flow.ts(t(2, 40))]
        self.assertEqual(sorted((r["category"], round(r["minutes"]), r["wait"], r["starved"]) for r in rows),
                         [("Merge queue", 0, None, True), ("PR shards", 0, None, False), ("PR shards", 30, 5.0, False),
                          ("PR shards", 30, 5.0, False)])
        notes = {1: flow.cause(["Fast fail: AreaScreenshotTests.testTimeline failed"]),
                 2: flow.cause(["Fast fail: ci-ios-test failed first; this shard stopped."])}
        self.assertEqual([c for _, c in flow.red_causes(snap([], runs=runs, jobs=jobs, annotations=notes))],
                         ["Test failed"])
        self.assertEqual(flow.cause(["Process completed with exit code 65.", "Tests failed: A.testB, A.testC."]), "Test failed")
        # #909: a run that never got a job is no red round; one whose jobs weren't read still is.
        pr, empty = item(2, pr=True), run(13, "copilot/item-2", conclusion="failure")
        for read, causes, record in (({13: []}, [], (0, 0, "In CI")), ({}, ["Unknown"], (1, 1, "Fixing"))):
            s = snap([pr], runs=[empty], jobs=read)
            rec = flow.Flow(s, NOW).record(2)
            self.assertEqual(([c for _, c in flow.red_causes(s)], (rec["rounds"], rec["red"], rec["stage"])), (causes, record))


class ReadTests(unittest.TestCase):
    def test_blocker_number_is_kept(self):
        row = {"event": "blocked_by_added", "created_at": t(2), "actor": {"login": "owner", "type": "User"},
               "url": "https://api.github.com/repos/o/r/issues/events/1",
               "blocked_by": {"number": 8, "title": "Other", "repository": {"full_name": "o/r"}}}
        self.assertIn("blocked_by_added", flow_fetch.KEEP)
        self.assertEqual(event_facts(row)["blocker"], 8)
        row["blocked_by"]["repository"]["full_name"] = "o/other"
        away = event_facts(row)
        self.assertIsNone(away["blocker"])
        self.assertEqual(flow.Flow(snap([item(1), item(8)], {1: [away]}), NOW).blocked(1), [])

    def test_an_older_cache_reads_every_pr_once_for_part_of_lines(self):
        def pull(n, body):
            return {"number": n, "head": {"ref": "x"}, "body": body, "updated_at": t(1), "merged_at": t(1)}
        first = [pull(n, "") for n in range(200, 100, -1)]
        pages, asked = [first, [pull(7, "Text\n\n- Part of #3\n")]], []

        def get(path, *_):
            if "/pulls?" not in path:
                return []
            asked.append(int(path.rsplit("page=", 1)[1]))
            return pages[asked[-1] - 1]
        with tempfile.TemporaryDirectory() as folder:
            self.addCleanup(os.umask, os.umask(0o077))
            source = flow_fetch.Source("o/r", cache=folder)
            source.save("items.json", {7: item(7, pr=True)})
            source.save("meta.json", {"items": t(5)})
            with patch.object(source, "get", side_effect=get), \
                    patch.object(flow_fetch, "closing_links", side_effect=lambda _, ns: {n: [] for n in ns}):
                self.assertEqual(flow_fetch.items(source)[7]["part"], [3])
                self.assertEqual(asked, [1, 2])
                flow_fetch.items(source)
        self.assertEqual(asked, [1, 2, 1])  # Then only PRs updated since the last read.


    def test_an_older_timeline_file_is_read_once_for_blockers(self):
        row = {"event": "blocked_by_added", "created_at": t(2), "url": "https://api.github.com/repos/o/r/issues/events/1",
               "blocked_by": {"number": 8, "repository": {"full_name": "o/r"}}}
        with tempfile.TemporaryDirectory() as folder:
            self.addCleanup(os.umask, os.umask(0o077))
            source = flow_fetch.Source("o/r", cache=folder)
            for n in (1, 2):
                source.save(f"timeline/{n}.json", {"updated": t(1), "events": [], "v": 3})  # Knew no agent runs.
            with patch.object(source, "pages", side_effect=[[row], flow_fetch.GitHubOperationError("stop")]) as pages:
                self.assertEqual(flow_fetch.timelines(source, [item(1)])[1][0]["blocker"], 8)
                with self.assertRaises(flow_fetch.GitHubOperationError):
                    flow_fetch.timelines(source, [item(1), item(2)])
                self.assertEqual(pages.call_count, 2)  # 1 came from the new file, 2 is still to be read.
                pages.side_effect = [[]]
                flow_fetch.timelines(source, [item(1), item(2)])
                self.assertEqual(pages.call_count, 3)


class StartsTests(unittest.TestCase):
    def test_the_controllers_own_reason_names_the_work_with_the_same_files(self):
        files, busy = [f"App/{name}.swift" for name in "ABC"], {}
        plans = {1: files, 2: files[:2], 3: ["App/Other.swift"], 4: ["docs/x.md"], 5: files, 6: files}
        issue = lambda n, *more, **kw: {"number": n, "labels": [{"name": name} for name in ("plan:posted", *more)]} | kw
        issues = [issue(1), issue(2), issue(3), issue(4), issue(5, "factory:parked"), issue(6, issue_dependencies_summary={"blocked_by": 1})]
        def pages(path):
            n = int(re.search(r"/issues/(\d+)/comments$", path)[1])
            return [{"id": n, "issue_url": f"https://api.github.com/repos/o/r/issues/{n}", "user": {"login": "github-actions[bot]", "id": 41898282, "type": "Bot"},
                     "created_at": t(1), "updated_at": t(1), "body": "Factory plan (v1)\n" + " ".join(f"`{p}`" for p in plans[n])}]
        source = SimpleNamespace(repo="o/r", pages=pages)
        a = flow_fetch.assignment
        with patch.multiple(a, survey=lambda _: (issues, [], {}, set()), standing=lambda *_: {}, in_flight=lambda *_: busy, finishing=lambda *_: ("x", [])):
            self.assertEqual(flow_fetch.starts(source), {"first": ("x", []), "same": {}})
            busy |= {878: set(files), 892: {"App/Z.swift"}, 893: None}
            # Two shared files are fine (2), and a plan that names no app file could change any (4).
            self.assertEqual(flow_fetch.starts(source)["same"], {1: [[878], True], 4: [[878, 892], False]})
            with patch.object(a, "finishing", side_effect=flow_fetch.GitHubOperationError("x")):
                self.assertEqual(flow_fetch.starts(source)["first"], ("", []))

    def test_an_update_reads_a_path_once(self):
        with patch.object(flow_fetch.Source, "run", side_effect=[[1], [2], [3]]):
            source = flow_fetch.Source("o/r", once=True)
            self.assertEqual([source.get("x"), source.get("y"), source.get("x")], [[1], [2], [1]])


class JobsTests(unittest.TestCase):
    def test_a_download_stays_bytes_and_its_error_keeps_the_status(self):
        answers = [subprocess.CompletedProcess([], 1, b"", b"gh: Gone (HTTP 410)"), subprocess.CompletedProcess([], 0, b"PK\xff", b"")]
        source = flow_fetch.Source("o/r")
        with patch.object(flow_fetch.subprocess, "run", side_effect=answers):
            with self.assertRaisesRegex(flow_fetch.GitHubOperationError, "HTTP 410"):
                source.get("repos/o/r/actions/artifacts/5/zip")
            self.assertEqual(source.get("repos/o/r/actions/artifacts/5/zip"), b"PK\xff")

    def test_tests_and_builds_still_going_are_read_with_the_rest(self):
        runs = [run(1, "x"), run(2, "x", status="in_progress", attempt=2), run(3, "main", "push", status="in_progress"),
                run(4, "main", "workflow_dispatch", flow.BUILDER, status="in_progress"),
                run(5, "main", "workflow_dispatch", flow.AGENT_QA)]
        with patch.multiple(flow_fetch, items=lambda _: {}, timelines=lambda *_: {}, annotations=lambda *_: {}, pushed=lambda *_: [], starts=lambda _: {},
                            attempts=lambda _, rows: {r["id"]: [] for r in rows}, runs=lambda _, a, b, name=None: {
                                r["id"]: r for r in runs if name in (None, "ci.yml") and (name is None or r["path"] == flow.CI)}), \
                patch.object(flow_fetch, "jobs", side_effect=lambda _, rows: {r["id"]: [] for r in rows}):
            read = flow_fetch.snapshot(SimpleNamespace(get=None, repo="o/r"), NOW, NOW)
        self.assertEqual((sorted(read["jobs"]), sorted(read["attempts"])), ([1, 2, 4, 5], [2]))  # Its first try counts too; so do Agent QA's old runs.

    def test_jobs_kept_from_a_run_that_is_over_now_are_left_out(self):
        with tempfile.TemporaryDirectory() as folder:
            self.addCleanup(os.umask, os.umask(0o077))
            source = flow_fetch.Source("o/r", cache=folder)
            source.save("items.json", {})
            source.save("runs-all.json", {1: run(1, "x"), 2: run(2, "x", status="in_progress"), 3: run(3, "x")})
            for rid, going in ((1, True), (2, True), (3, False)):
                source.save(f"jobs/{rid}.json", {"attempt": 1, "jobs": [], "open": going})
            self.assertEqual(sorted(flow_dashboard.load_cache(folder)["jobs"]), [2, 3])

    def test_a_running_mac_build_is_kept_and_read_again(self):
        row = {"id": 1, "name": "build", "labels": ["xcode-27"], "started_at": t(5), "runner_name": "Mac",
               "steps": [{"name": "Agent", "started_at": t(5, 5), "completed_at": None, "conclusion": None},
                         {"name": "Continue", "started_at": t(5, 4), "completed_at": t(5, 4), "conclusion": "skipped"}]}
        live = run(900, "main", "workflow_dispatch", flow.BUILDER, status="in_progress")
        with tempfile.TemporaryDirectory() as folder:
            self.addCleanup(os.umask, os.umask(0o077))
            source = flow_fetch.Source("o/r", cache=folder)
            with patch.object(source, "pages", return_value=[row]) as pages:
                flow_fetch.jobs(source, [live])
                self.assertEqual(source.load("jobs/900.json", None)["jobs"][0]["steps"], [["Agent", t(5, 5), None]])
                for _ in range(2):
                    flow_fetch.jobs(source, [live | {"status": "completed"}])
                self.assertEqual(pages.call_count, 2)
                source.save("jobs/900.json", {"attempt": 1, "jobs": [{"id": 1}], "open": False})  # From before steps were kept.
                self.assertIn("steps", flow_fetch.jobs(source, [live | {"status": "completed"}])[900][0])


class BuildLogTests(unittest.TestCase):
    def saved(self, files):
        data = io.BytesIO()
        with zipfile.ZipFile(data, "w") as archive:
            for name, (minute, content) in files.items():
                archive.writestr(zipfile.ZipInfo(name, (2026, 12, 20, 5, minute, 0)), content)
        return data.getvalue()

    def test_numbered_logs_start_with_the_agents_command(self):
        asked = "\n".join(["2026-12-20T05:01:00.100Z bash: grep -n 'lint; builder unit' notes.md",
                           "2026-12-20T05:02:00.100Z bash: cat > look.py <<'E'", "print(1)",
                           "FAST=true /opt/mac-builder/builder unit > /tmp/u.log 2>&1; builder ui Timeline | tail -3"])
        data = self.saved({"commands.txt": (30, asked), "logs/01-unit.log": (10, ""), "logs/01-unit.exit": (10, "0"),
                           "logs/02-ui.log": (19, ""), "logs/02-ui.exit": (20, "1"), "pictures/a.png": (30, "")})
        self.assertEqual(flow_fetch.build_steps(data), [["unit", t(5, 2), t(5, 10)], ["ui", t(5, 10), t(5, 20)]])

    def test_newer_logs_name_their_start(self):
        data = self.saved({"logs/20261220T050300.123456-look.log": (7, ""), "logs/20261220T050300.123456-look.exit": (8, "0"),
                           "logs/20261220T050900.123456-ui.log": (12, "")})  # The Mac was lost in the last one.
        self.assertEqual(flow_fetch.build_steps(data), [["look", t(5, 3), t(5, 8)], ["ui", t(5, 9), t(5, 12)]])

    def test_the_first_build_counts_once_the_agent_waits_for_it(self):
        for asked, want in (("0504", [["build", t(5, 4), t(5, 6)], ["look", t(5, 6), t(5, 8)]]), ("0507", [["look", t(5, 7), t(5, 8)]])):
            name = f"logs/20261220T{asked}00.123456-look"
            data = self.saved({"logs/20261220T050000.123456-first.log": (6, ""), "logs/20261220T050000.123456-first.exit": (6, "0"),
                               name + ".log": (8, ""), name + ".exit": (8, "0")})
            self.assertEqual(flow_fetch.build_steps(data), want)

    def test_a_build_is_read_once_also_without_files(self):
        found = [{"id": 5, "name": "mac-builder", "expired": False, "created_at": t(6)},
                 {"id": 4, "name": "mac-builder-1", "expired": False, "created_at": t(5)},
                 {"id": 9, "name": "minute-001", "expired": False, "created_at": t(7)}]
        with tempfile.TemporaryDirectory() as folder:
            self.addCleanup(os.umask, os.umask(0o077))
            source = flow_fetch.Source("o/r", cache=folder)
            for rid, rows, data in ((1, found, self.saved({})), (2, [found[0] | {"expired": True}], None), (3, found, b"cut off")):
                with patch.object(source, "pages", return_value=rows) as pages, \
                        patch.object(source, "get", return_value=data) as get:
                    for _ in range(2):
                        self.assertEqual(flow_fetch.build_log(source, {"id": rid, "attempt": 1}), [])
                self.assertEqual((pages.call_count, [c.args[0] for c in get.call_args_list]),
                                 (1, [] if rid == 2 else ["repos/o/r/actions/artifacts/5/zip"]))


class RunsTests(unittest.TestCase):
    def test_split_windows_and_pages_keep_every_run_newest_first(self):
        start = datetime(2026, 12, 20, tzinfo=timezone.utc)
        created = [flow_fetch.stamp(start + timedelta(minutes=i)) for i in range(1200)]
        rows = [{"id": i, "path": flow.CI, "event": "push", "run_attempt": 1, "run_number": i, "head_sha": "s",
                 "created_at": at, "updated_at": at, "status": "completed", "html_url": ""}
                for i, at in enumerate(created)][::-1]

        def get(path):
            query = parse_qs(path.split("?")[1])
            low, high = query["created"][0].split("..")
            found = [r for r in rows if low <= r["created_at"] <= high]
            page = int(query["page"][0])
            return {"total_count": len(found), "workflow_runs": found[100 * (page - 1):100 * page]}
        source = flow_fetch.Source("o/r")
        with patch.object(source, "get", side_effect=get):
            known = flow_fetch.runs(source, start, start + timedelta(minutes=1200), "ci.yml")
        self.assertEqual(list(known), [r["id"] for r in rows])


class ServeTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.addCleanup(os.umask, os.umask(0o077))
        self.cache, self.out = Path(folder.name) / "cache", Path(folder.name) / "dashboard.html"
        self.out.write_text("<html><body><header><h1>Earlier numbers</h1></header></body></html>")
        # The real one reads this computer's logs and account.
        patcher = patch.object(flow_dashboard.flow_credits, "read", return_value="credits")
        self.addCleanup(patcher.stop)
        patcher.start()

    def serve(self, work, ideas=None):
        self.refresher = flow_dashboard.Refresher(work)
        server = flow_dashboard.server(self.out, self.refresher, port=0, ideas=ideas)
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.port = server.server_port
        self.token = re.search(r'token = "([^"]+)"', self.ask("GET", "/")[1])[1]

    def ask(self, method, path, **headers):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        self.addCleanup(connection.close)
        connection.request(method, path, headers={k.replace("_", "-"): v for k, v in headers.items() if v})
        answer = connection.getresponse()
        return answer.status, answer.read().decode()

    def click(self, **changed):
        return self.ask("POST", "/refresh", **{"Origin": f"http://127.0.0.1:{self.port}",
                                               "X_Refresh_Token": self.token} | changed)[0]

    def finished(self):
        for _ in range(500):
            if not self.refresher.status()["running"]:
                return self.refresher.status()
            time.sleep(0.01)
        self.fail("refresh still running")

    def test_only_the_served_page_can_refresh(self):
        calls = []
        self.serve(lambda: calls.append(1))
        for changed in ({"X_Refresh_Token": None}, {"X_Refresh_Token": "guess"}, {"Origin": None},
                        {"Origin": "https://example.test"}, {"Host": f"example.test:{self.port}"}):
            self.assertEqual(self.click(**changed), 403, changed)
        # A site that points its own name at 127.0.0.1 must not read the token either.
        self.assertEqual(self.ask("GET", "/", Host=f"example.test:{self.port}"), (403, "{}"))
        self.assertEqual(calls, [])
        self.assertEqual(self.click(), 202)
        self.finished()
        self.assertEqual(calls, [1])

    def test_the_command_serves_ideas(self):
        with patch.object(flow_dashboard, "server") as server, contextlib.redirect_stdout(io.StringIO()):
            flow_dashboard.main(["--serve", "0", "--out", str(self.out), "--cache", str(self.cache)])
        self.assertIsInstance(server.call_args.args[3], flow_dashboard.Ideas)

    def test_the_rounded_font_comes_from_this_mac(self):
        font = self.out.with_suffix(".ttf")
        with patch.object(flow_dashboard, "FONT", font):
            self.serve(lambda: None)
            self.assertEqual(self.ask("GET", "/rounded.ttf")[0], 404)  # Not every computer has it.
            font.write_bytes(b"\x00\x01font")
            self.assertEqual(self.ask("GET", "/rounded.ttf"), (200, "\x00\x01font"))
            self.assertEqual(self.ask("GET", "/rounded.ttf", Host=f"example.test:{self.port}")[0], 403)
            connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
            self.addCleanup(connection.close)
            connection.request("GET", "/rounded.ttf")
            self.assertEqual(connection.getresponse().getheader("Content-Type"), "font/ttf")

    def test_one_idea_is_read_when_picked_by_our_own_page_only(self):
        from scripts.factory import flow_page
        s = built_on_a_mac()
        self.out.write_text(f"<html><body><header></header><main>{flow_page.IDEA}</main></body></html>")
        self.cache.mkdir()
        rest = [item(3, state="closed", reason="not_planned"), item(4, state="closed", reason="completed"), item(5),
                item(6, title="Factory canary")]
        (self.cache / "items.json").write_text(json.dumps(s["items"] | {i["n"]: i for i in rest}))
        read = []
        with patch.object(flow_dashboard, "load_cache", side_effect=lambda _: read.append("cache") or s), \
                patch.object(flow_dashboard, "through", return_value=NOW), \
                patch.object(flow_fetch, "build_log", side_effect=lambda _, r: read.append(r["id"]) or LOG):
            self.serve(lambda: None, flow_dashboard.Ideas(self.out, self.cache))
            mine = {"X_Refresh_Token": self.token}
            page = self.ask("GET", "/")[1]
            self.assertIn("One idea, from start to merged", page)
            self.assertEqual((page.count(json.dumps(self.token)), "%s" in page), (2, False))  # Refresh and the section.
            self.assertIn("fetch(path, {headers: {'X-Refresh-Token': token}})", page)
            self.assertEqual(json.loads(self.ask("GET", "/ideas", **mine)[1]),
                             {"ideas": [{"n": 5, "title": "Item 5", "open": True}, {"n": 1, "title": "Show <b>sides</b>", "open": False}]})
            for headers in ({}, {"X_Refresh_Token": "guess"}, mine | {"Host": f"example.test:{self.port}"}):
                self.assertEqual(self.ask("GET", "/idea?n=1", **headers)[0], 403)
            self.assertEqual(read, [])
            code, body = self.ask("GET", "/idea?n=1", **mine)
            self.assertEqual((code, sorted(map(str, read))), (200, ["900", "901", "cache"]))
            self.assertIn("nothing to compare with yet", json.loads(body)["html"])
            self.assertIn("Test and fix", json.loads(self.ask("GET", "/idea?n=1&with=1", **mine)[1])["html"])
            for wrong in ("n=2", "n=77", "n=x", "n=1&with=77", ""):
                self.assertEqual(self.ask("GET", "/idea?" + wrong, **mine)[0], 404, wrong)
            self.assertEqual(read.count("cache"), 1)
            broken = flow_fetch.GitHubOperationError("repos/o/r/actions/artifacts/5/zip: HTTP 502")
            with patch.object(flow_fetch, "build_log", side_effect=broken), contextlib.redirect_stdout(io.StringIO()):
                self.assertIn("couldn't be read", json.loads(self.ask("GET", "/idea?n=1&with=1", **mine)[1])["html"])
            with patch.object(flow_idea, "story", side_effect=ValueError("details")), contextlib.redirect_stderr(io.StringIO()):
                code, body = self.ask("GET", "/idea?n=1", **mine)
            self.assertEqual((code, json.loads(body)["error"]), (500, flow_dashboard.reason(ValueError())))
        self.assertNotIn("One idea", self.out.read_text())

    def test_a_running_build_is_shown_next_to_older_ones_with_their_steps(self):
        s, read = built_on_a_mac(state="open"), []
        s["runs"][901] |= {"title": "Mac builder pilot, idea 9", "created": t(3)}  # Finished, of another idea.
        s["runs"][900] |= {"status": "in_progress", "conclusion": None}
        ideas = flow_dashboard.Ideas(self.out, self.cache)
        with patch.object(flow_dashboard, "load_cache", return_value=s), \
                patch.object(flow_dashboard, "through", return_value=NOW), \
                patch.object(flow_fetch, "build_log", side_effect=lambda _, r: read.append(r["id"]) or LOG):
            ideas.html(1)
            self.assertEqual(read, [901])
            s["runs"][900] |= {"status": "completed", "conclusion": "success"}
            s["items"][5] = item(5)
            ideas.html(5, 1)  # Next to an idea built on a Mac.
        self.assertEqual(sorted(read), [900, 901, 901])

    def test_nothing_read_yet_is_an_empty_list(self):
        self.out.unlink()
        ideas = flow_dashboard.Ideas(self.out, self.cache)
        self.assertEqual(ideas.list(), [])
        with patch.object(flow_dashboard, "load_cache", return_value=snap([])), patch.object(flow_dashboard, "through", return_value=None):
            self.assertIsNone(ideas.html(1))

    def test_an_unreadable_build_is_tried_again(self):
        s, ideas = built_on_a_mac(), flow_dashboard.Ideas(self.out, self.cache)
        with patch.object(flow_dashboard, "load_cache", return_value=s), patch.object(flow_dashboard, "through", return_value=NOW), \
                contextlib.redirect_stdout(io.StringIO()):
            for answer, kept in ((flow_fetch.GitHubOperationError("x: HTTP 502"), False), ([LOG, LOG], True)):
                with patch.object(flow_fetch, "build_log", side_effect=answer):
                    ideas.html(1)
                self.assertEqual(ideas.base[0], kept)

    def test_a_typical_idea_from_before_a_refresh_is_not_kept(self):
        s, ideas = built_on_a_mac(), flow_dashboard.Ideas(self.out, self.cache)

        def refreshed(*_):
            if ideas.version == self.out.stat().st_mtime_ns:
                os.utime(self.out, (1, 1))
                ideas.load()
            return LOG
        with patch.object(flow_dashboard, "load_cache", return_value=s), \
                patch.object(flow_dashboard, "through", return_value=NOW), \
                patch.object(flow_fetch, "build_log", side_effect=refreshed):
            ideas.html(1)
            self.assertIsNone(ideas.base)
            ideas.html(1)
            self.assertIsNotNone(ideas.base)
            os.utime(self.out, (2, 2))  # The next refresh: everything is worked out again.
            with patch.object(flow_idea, "typical", return_value=None) as typical, \
                    patch.object(flow_fetch, "build_log", return_value=LOG):
                ideas.html(1)
                ideas.html(1)
            self.assertEqual(typical.call_count, 1)

    def test_only_old_data_refreshes_on_opening(self):
        # The page starts a refresh when `stale`; fresh data must not, or every reload starts the next one.
        self.serve(lambda: None)
        stale = lambda: json.loads(self.ask("GET", "/status")[1])["stale"]
        self.assertFalse(stale())
        old = time.time() - flow_dashboard.STALE - 60
        os.utime(self.out, (old, old))
        self.assertTrue(stale())
        self.out.unlink()
        self.assertTrue(stale())
        self.assertIn("No data read yet", self.ask("GET", "/")[1])
        self.click()  # The work wrote no page, like a failure: opening it again doesn't retry at once.
        self.finished()
        self.assertFalse(stale())

    def test_second_click_joins_the_running_refresh(self):
        calls, go = [], threading.Event()
        self.addCleanup(go.set)
        self.serve(lambda: (calls.append(1), go.wait(10)))
        self.assertEqual([self.click(), self.click()], [202, 202])
        self.assertTrue(json.loads(self.ask("GET", "/status")[1])["running"])
        go.set()
        self.finished()
        self.assertEqual(calls, [1])

    def test_refresh_waits_while_another_process_holds_the_cache(self):
        read, before = threading.Event(), self.out.read_text()
        self.cache.mkdir()
        with open(self.cache / "lock", "a") as other, \
                patch.object(flow_fetch, "snapshot", side_effect=lambda *_: read.set() or snap([])), \
                patch.object(flow_dashboard, "model", return_value={}), \
                patch("scripts.factory.flow_page.render", return_value="new page"):
            fcntl.flock(other, fcntl.LOCK_EX)
            self.serve(lambda: flow_dashboard.refresh(self.out, self.cache))
            self.click()
            self.assertFalse(read.wait(0.3))
            self.assertEqual(self.out.read_text(), before)
            fcntl.flock(other, fcntl.LOCK_UN)
            self.assertIsNone(self.finished()["error"])
        self.assertTrue(read.is_set())
        self.assertEqual(self.out.read_text(), "new page")

    def test_refresh_draws_markers_from_merged_prs_and_the_file(self):
        later = flow_fetch.stamp(flow_dashboard.MARKED_FROM + timedelta(hours=1))
        items = snap([item(9999, pr=True, title="fix(ci): newer rule", merged=later)])
        with patch.object(flow_fetch, "snapshot", return_value=items), \
                patch.object(flow_dashboard, "model", return_value={"now": 1}), \
                patch("scripts.factory.flow_page.render", return_value="page") as render:
            flow_dashboard.refresh(self.out, self.cache)
        numbers, markers = render.call_args.args
        self.assertEqual(numbers, {"now": 1, "credits": "credits"})
        self.assertIn({"at": later, "pr": 9999, "label": "newer rule"}, markers)
        self.assertIn("Build limit back to 4", [mk["label"] for mk in markers])

    def test_failed_refresh_keeps_the_old_page_and_says_why(self):
        self.serve(lambda: flow_dashboard.refresh(self.out, self.cache))
        before = self.out.read_text()
        error = flow_fetch.GitHubOperationError("repos/o/r/issues: HTTP 401")
        with patch.object(flow_fetch, "snapshot", side_effect=error), contextlib.redirect_stderr(io.StringIO()):
            self.click()
            status = self.finished()
        self.assertIn("did not accept the login", status["error"])
        self.assertEqual(self.out.read_text(), before)
        self.assertIn("Earlier numbers", self.ask("GET", "/")[1])
        self.assertNotIn("Refresh", before)


if __name__ == "__main__":
    unittest.main()
