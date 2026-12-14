from datetime import datetime, timedelta, timezone
import json
import os
import unittest
from unittest.mock import patch

from scripts.factory import autonomy as a, canary as c

NOW = datetime(2026, 12, 16, 12, 0, tzinfo=timezone.utc)
DAY = "2026-12-16"
REPO = "example/factory"
APP = {"id": c.APP_ID, "login": c.APP_LOGIN, "type": "Bot"}


def idea(day=DAY, **change):
    return {"number": 9, "user": APP, "labels": [{"name": c.LABEL}], "title": c.title(day), "body": c.body(day),
            "created_at": f"{day}T00:07:00Z"} | change


def note(body, when="2026-12-16T10:00:00Z", user=a.BOT_ID):
    return {"user": {"id": user}, "body": body, "created_at": when, "updated_at": when, "html_url": "synthetic"}


class CanaryTests(unittest.TestCase):
    def test_only_exact_app_idea_with_label_and_matching_day_qualifies(self):
        self.assertEqual(c.canary_day(idea()), DAY)
        for spoof in ({"user": {"id": 1, "login": c.APP_LOGIN, "type": "Bot"}}, {"user": {"id": 1, "login": "x", "type": "User"}},
                      {"labels": []}, {"title": c.title("2026-12-15")}, {"body": c.body(DAY) + "\nextra"},
                      {"body": c.body(DAY).replace(c.PATH, "App/Main.swift")}, {"created_at": "2026-12-15T23:59:00Z"},
                      {"pull_request": {}}):
            with self.subTest(spoof=spoof):
                self.assertIsNone(c.canary_day(idea(**spoof)))

    def test_planner_gets_text_only_for_verified_app_idea(self):
        import io

        out = io.StringIO()
        self.assertEqual(c.planner_output(idea(), out), 0)
        self.assertEqual(out.getvalue(), f"text<<EOF_CANARY\n{c.title(DAY)}\n\n{c.body(DAY)}\nEOF_CANARY\n")
        out = io.StringIO()
        self.assertEqual(c.planner_output(idea(user={"id": 7, "login": "owner", "type": "User"}), out), 0)
        self.assertEqual(c.planner_output(idea(labels=[]), out), 1)
        self.assertEqual(out.getvalue(), "")

    def test_template_passes_idea_form_without_decision(self):
        from scripts.factory.planner import admitted_issue, form_requires_decision

        self.assertFalse(form_requires_decision(c.body(DAY)))
        self.assertTrue(admitted_issue(c.APP_LOGIN, idea(), frozenset({"owner"})))
        self.assertFalse(admitted_issue(c.APP_LOGIN, idea(labels=[]), frozenset({"owner"})))
        self.assertFalse(admitted_issue("owner", idea(), frozenset({"owner"})))

    def test_replay_opens_one_idea_per_day_and_halt_opens_none(self):
        listed, posted, labels = [], [], []

        def api(path, **_):
            return [] if "factory%3Ahalt" in path else labels if "/labels?" in path else listed

        def create(args, **kw):
            payload = json.loads(kw["input"])
            posted.append((args[4].rsplit("/", 1)[1], payload))
            if args[4].endswith("/labels"):
                labels.append(payload)
                return type("R", (), {"returncode": 0, "stdout": "{}"})
            listed.append(idea(labels=[]))  # A dropped label must not allow a second idea.
            return type("R", (), {"returncode": 0, "stdout": json.dumps(idea())})

        with patch.object(a, "api", api), patch.object(a.subprocess, "run", create), \
                patch.dict(os.environ, CANARY_TOKEN="synthetic"):
            self.assertEqual(a.open_canary(REPO, NOW), 9)
            self.assertIsNone(a.open_canary(REPO, NOW))
        self.assertEqual([kind for kind, _ in posted], ["labels", "issues"])
        self.assertEqual(posted[1][1], {"title": c.title(DAY), "body": c.body(DAY), "labels": [c.LABEL]})
        with patch.object(a, "api", return_value=[{"number": 1}]), patch.object(a.subprocess, "run") as run:
            self.assertIsNone(a.open_canary(REPO, NOW + timedelta(days=1)))
            run.assert_not_called()


class DrillTests(unittest.TestCase):
    def setUp(self):
        self.comments = []
        self.enterContext(patch.object(a, "bot_comments", lambda *_: list(self.comments)))
        self.enterContext(patch.object(a, "post", lambda repo, n, text: self.comments.append(note(text, self.when))))

    def wake(self, event, minutes):
        self.when = (NOW + timedelta(minutes=minutes)).strftime("%Y-%m-%dT%H:%M:%SZ")
        return a.wake(REPO, event, "1", NOW + timedelta(minutes=minutes))

    def test_one_skip_per_week_then_recovery_and_replay_is_inert(self):
        self.assertTrue(self.wake("issue_comment", 0))
        self.assertTrue(self.wake("schedule", 1))
        self.assertTrue(self.wake("workflow_dispatch", 2))
        self.assertFalse(self.wake("issue_comment", 3))
        self.assertTrue(self.wake("schedule", 20))
        for event in ("issue_comment", "workflow_run"):
            self.assertTrue(self.wake(event, 30))
        stages = [a.DRILL.search(x["body"])[2] for x in self.comments]
        self.assertEqual(stages, ["armed", "skipped", "recovered"])
        entry = a.drill_log(REPO)[a.week(NOW)]
        self.assertEqual(entry["recovered"][1:3], ("1020", "schedule"))

    def test_manual_restart_and_slow_recovery_fail_the_gate(self):
        self.wake("schedule", 0)
        self.wake("issue_comment", 1)
        self.wake("workflow_dispatch", 2)
        log = a.drill_log(REPO)
        self.assertEqual(a.verdict(NOW, {}, log, 0)[2], f"drill:{a.week(NOW)}")
        self.comments.pop()
        self.assertEqual(a.verdict(NOW + timedelta(minutes=31, seconds=1), {}, a.drill_log(REPO), 0)[0], "FAIL")
        self.assertEqual(a.verdict(NOW + timedelta(minutes=31), {}, a.drill_log(REPO), 0)[0], "PENDING")


class GateTests(unittest.TestCase):
    def runs(self, leads, start=NOW):
        out = {}
        for i, lead in enumerate(leads, 1):
            created = start - timedelta(days=i)
            out[created.date().isoformat()] = (10 + i, created, created + lead if lead else None, 20 + i if lead else None)
        return out

    def log(self, gap=900, event="schedule"):
        return {"2026-W51": {"skipped": (NOW, "1", "issue_comment", "u"), "recovered": (NOW, str(gap), event, "u")}}

    def test_pass_requires_three_consecutive_fast_canaries_drill_and_zero_interventions(self):
        fast = [timedelta(minutes=40)] * 3
        self.assertEqual(a.verdict(NOW, self.runs(fast), self.log(), 0)[0], "PASS")
        self.assertEqual(a.verdict(NOW, self.runs([timedelta(hours=2)] * 3), self.log(1800), 0)[0], "PASS")
        for runs, log, count in ((self.runs(fast[:2]), self.log(), 0), (self.runs(fast), {}, 0),
                                 (self.runs(fast), self.log(), None), (self.runs(fast), self.log(), 1)):
            with self.subTest(count=count, days=len(runs), drill=bool(log)):
                self.assertEqual(a.verdict(NOW, runs, log, count)[0], "PENDING")
        gap = self.runs(fast)
        gap.pop(min(gap))
        gap[(NOW - timedelta(days=5)).date().isoformat()] = (99, NOW - timedelta(days=5), NOW - timedelta(days=5), 98)
        self.assertEqual(a.verdict(NOW, gap, self.log(), 0)[0], "PENDING")

    def test_latest_slow_or_unmerged_canary_fails_once_resolved(self):
        slow = self.runs([timedelta(hours=2, seconds=1)] + [timedelta(minutes=5)] * 2)
        self.assertEqual(a.verdict(NOW, slow, self.log(), 0)[:3:2], ("FAIL", "canary:11"))
        today = {DAY: (30, NOW - timedelta(minutes=90), None, None)}
        self.assertNotEqual(a.verdict(NOW, today, self.log(), 0)[0], "FAIL")
        self.assertEqual(a.verdict(NOW + timedelta(minutes=31), today, self.log(), 0)[2], "canary:30")
        self.assertEqual(a.verdict(NOW, self.runs([timedelta(minutes=5)] * 3), self.log(1801), 0)[0], "FAIL")


class InterventionTests(unittest.TestCase):
    def test_counts_owner_actions_but_not_decisions_answers_or_bots(self):
        recent, old = "2026-12-16T09:00:00Z", "2026-12-13T11:59:00Z"
        owner, bot = {"login": "Lead"}, {"login": "github-actions[bot]"}
        timelines = {
            5: [{"event": "labeled", "actor": owner, "created_at": recent},
                {"event": "assigned", "actor": owner, "created_at": recent},
                {"event": "commented", "actor": owner, "user": owner, "body": "please retry", "created_at": recent},
                {"event": "commented", "actor": owner, "user": owner, "body": "/decide A", "created_at": recent},
                {"event": "labeled", "actor": owner, "created_at": old},
                {"event": "labeled", "actor": bot, "created_at": recent},
                {"event": "closed", "actor": owner, "created_at": recent}],
            79: [{"event": "commented", "actor": owner, "user": owner, "body": "A", "created_at": recent}],
        }

        def api(path, **_):
            if "/timeline" in path:
                return timelines[int(path.split("/issues/")[1].split("/")[0])]
            return [{"number": 5}, {"number": 79}] if "/issues?" in path else [{"user": owner, "created_at": recent}]

        with patch.dict(os.environ, FACTORY_OWNER_LOGIN="lead"), patch.object(a, "api", api), \
                patch.object(a, "recent_human_dispatches", return_value=1):
            self.assertEqual(a.interventions(REPO, NOW), 5)
            with patch.object(a, "recent_human_dispatches", return_value=None):
                self.assertIsNone(a.interventions(REPO, NOW))
            with patch.object(a, "api", side_effect=RuntimeError):
                self.assertIsNone(a.interventions(REPO, NOW))


class DailyTests(unittest.TestCase):
    def test_any_wake_opens_canary_but_reports_once_a_day_unless_scheduled(self):
        posted = [note(f"x\n\n<!-- factory-autonomy:v1:{DAY} -->")]
        for event, comments, reports in (("issue_comment", [], 1), ("issue_comment", posted, 0), ("schedule", posted, 1)):
            with self.subTest(event=event, posted=bool(comments)), \
                    patch.dict(os.environ, GH_REPO=REPO, EVENT=event), \
                    patch.object(a, "datetime", wraps=a.datetime) as clock, \
                    patch.object(a, "open_canary") as opened, patch.object(a, "bot_comments", return_value=comments), \
                    patch.object(a, "interventions", return_value=0), patch.object(a, "report", return_value="PENDING") as report:
                clock.now.return_value = NOW
                a.main(["daily"])
                opened.assert_called_once()
                self.assertEqual(report.call_count, reports)
