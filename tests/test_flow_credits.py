import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from unittest.mock import patch

from scripts.factory import flow_credits as fc, flow_fetch
from tests.test_flow import SpyPage

REPO = "example/project"
NOW = datetime(2026, 12, 20, 12, tzinfo=timezone.utc)
LIMITS = {"used": 120_000, "total": 400_000, "left": 280_000, "reset": "2027-01-01T00:00:00.000Z"}


def ago(**kw):
    return NOW - timedelta(**kw)


def usage(at, key, length=0, read=0, written=0, answers=0, agent=None):
    """One usage record. Prices per token: read .001, stored .01, new input .008, answer .05 credits."""
    fresh = length - read - written
    parts = {"cache_read": (read, 1), "cache_write": (written, 10), "input": (fresh, 8), "output": (answers, 50)}
    event = {"type": "session.usage_record", "id": f"e-{key}", "timestamp": at.strftime("%Y-%m-%dT%H:%M:%S.000Z"), "data": {
        "usage": {"accounting": {"usageId": key}, "inputTokens": length, "cacheReadTokens": read, "cacheWriteTokens": written,
                  "copilotUsage": {"totalNanoAiu": sum(n * price for n, price in parts.values()) * 1_000_000,
                                   "tokenDetails": [{"tokenType": k, "tokenCount": n, "costPerBatch": price * 1_000_000,
                                                     "batchSize": 1} for k, (n, price) in parts.items()]}}}}
    return json.dumps(event | ({"agentId": agent} if agent else {}), separators=(",", ":"))


def session(home, name, lines=(), repository=REPO, title=None):
    folder = home / "session-state" / name
    folder.mkdir(parents=True)
    (folder / "events.jsonl").write_text("".join(line + "\n" for line in lines))
    where = f"repository: {repository}\n" if repository else ""
    (folder / "workspace.yaml").write_text(f"id: {name}\n{where}name: {title or name}\nuser_named: true\n")


def assignments(home, *pairs):
    with sqlite3.connect(home / "data.db") as db:
        db.execute("create table persistent_project_assignments (coordinator_session_id, child_session_id)")
        db.executemany("insert into persistent_project_assignments values (?, ?)", pairs)
    db.close()


def got(requests=(), who=None, agents=(), account=LIMITS, scale=.5, **changed):
    rows = [{"at": at, "session": s, "credits": c, "length": 1000, "again": c / 2, "reread": c / 4, "new": c / 8,
             "answers": c / 8} for at, s, c in requests]
    return {"requests": rows, "who": who or {}, "agents": list(agents), "account": account, "scale": scale, "known": True,
            "unread": 0, "partial": False} | changed


class Case(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.addCleanup(os.umask, os.umask(0o077))
        self.home = Path(folder.name) / "home"
        self.source = flow_fetch.Source(REPO, cache=Path(folder.name) / "cache")


class LogTests(Case):
    def test_a_reload_after_a_pause_is_told_apart_from_new_text(self):
        session(self.home, "a", [
            usage(ago(hours=5), "1", 1000, written=1000),
            usage(ago(hours=4), "2", 1200, read=1000, written=200, answers=10),
            usage(ago(hours=2), "3", 1300, written=1300),
            usage(ago(hours=2), "4", 500, written=500, agent="helper"),
            usage(ago(hours=1), "5", 300, written=300)])
        rows, unread = fc.requests(self.home, ago(days=1))
        split = [tuple(round(r[k], 3) for k in ("again", "reread", "new", "answers")) for r in rows]
        # 3: 1,200 of 1,300 tokens were there before. 4: a sub-agent's own start. 5: summarized, so all new.
        self.assertEqual(split, [(0, 0, 10, 0), (0, 1, 2, .5), (12, 0, 1, 0), (0, 0, 5, 0), (0, 0, 3, 0)])
        self.assertEqual([round(r["credits"], 3) for r in rows], [10, 3.5, 13, 5, 3])
        self.assertEqual(([r["length"] for r in rows], unread), ([1000, 1200, 1300, 500, 300], 0))

    def test_only_usage_records_are_read_and_each_counts_once(self):
        record = usage(ago(hours=3), "1", 1000, written=1000)
        session(self.home, "a", ['{"type":"user.message", not even JSON', record, usage(ago(days=9), "old", 10, written=10),
                                 '{"type":"session.usage_record","id":"x","data":{"usage":{"changed":"format"}}}'])
        session(self.home, "fork", [record])
        with (self.home / "session-state/a/events.jsonl").open("a") as log:
            log.write(usage(ago(hours=1), "2", 10)[:80])  # Still being written.
        rows, unread = fc.requests(self.home, ago(days=1))
        self.assertEqual((len(rows), unread), (1, 1))

    def test_a_changed_format_is_counted_not_fatal(self):
        good = usage(ago(hours=3), "1", 1000, written=1000)
        session(self.home, "a", [good.replace('{"type":', '{ "type": '), good.replace('"batchSize":1', '"batchSize":0'),
                                 good.replace(".000Z", ""), good.replace('"timestamp"', '"when"'), "[]"])
        rows, unread = fc.requests(self.home, ago(days=1))
        self.assertEqual((len(rows), unread), (1, 3))

    def test_a_fork_continues_from_the_history_it_repeats(self):
        first = usage(ago(hours=3), "1", 1000, written=1000)
        session(self.home, "a", [first])
        session(self.home, "b", [first, usage(ago(hours=1), "2", 1200, written=1200)])
        rows, _ = fc.requests(self.home, ago(days=1))
        self.assertEqual([(r["session"], round(r["again"]), round(r["new"])) for r in rows], [("a", 0, 10), ("b", 10, 2)])

    def test_sessions_are_grouped_and_other_projects_stay_unnamed(self):
        session(self.home, "lead", repository=None, title="My plans")
        session(self.home, "code", title="|-\n  Fix: the thing")
        session(self.home, "task", repository=None, title="'It''s a check'")
        session(self.home, "other", repository="example/secret", title="Secret project")
        session(self.home, "elsewhere", repository=None, title="Other lead")
        self.assertEqual(fc.sessions(self.home, REPO), ({"code": (fc.CODING, "Fix: the thing")}, False))
        assignments(self.home, ("lead", "code"), ("lead", "task"), ("lead", "other"), ("elsewhere", "other"))
        self.assertEqual(fc.sessions(self.home, REPO), ({
            "lead": (fc.LEAD, fc.LEAD), "code": (fc.CODING, "Fix: the thing"), "task": (fc.CODING, "It's a check")}, True))


class SourceTests(Case):
    def comment(self, n, body, at="2026-12-19T10:00:00Z", kind="Bot"):
        return {"id": n, "created_at": at, "user": {"type": kind}, "body": body}

    def test_footer_adds_the_agent_and_its_safety_check(self):
        footer = "Verdict\n\n> Generated by [Factory Review](https://example.test) · copilot · \\~39 AIC · ⌖ \\~27 AIC · ⊞ 21.5K"
        self.assertEqual(fc.comment_credits(self.comment(1, footer)), 66)
        self.assertEqual(fc.comment_credits(self.comment(1, footer.replace("39 AIC", "1.2K AIC"))), 1227)
        self.assertIsNone(fc.comment_credits(self.comment(1, footer, kind="User")))
        self.assertIsNone(fc.comment_credits(self.comment(1, "It took \\~39 AIC")))

    def test_comments_are_read_once_and_then_only_the_changed_ones(self):
        line = "> Generated by [X](u) · \\~{} AIC"
        kept = {"through": "2026-12-20T09:00:00Z", "rows": {"1": ["2026-12-19T10:00:00Z", 5], "2": ["2026-12-01T10:00:00Z", 7]}}
        with patch.object(self.source, "pages", return_value=[self.comment(1, line.format(9)), self.comment(3, line.format(4)),
                                                              self.comment(4, "No footer")]) as pages:
            out = fc.agents(self.source, kept, ago(days=16))
            self.assertIn("since=2026-12-20T09%3A00%3A00Z", pages.call_args.args[0])
            fc.agents(self.source, {}, ago(days=16))
            self.assertIn("since=2026-12-04T12%3A00%3A00Z", pages.call_args.args[0])
        self.assertEqual({k: v[1] for k, v in out["rows"].items()}, {"1": 9, "3": 4})

    def test_account_figures_or_none(self):
        quota = {"credits_used": 120_000, "entitlement": 400_000, "quota_remaining": 280_000, "unlimited": False}
        body = {"quota_reset_date_utc": LIMITS["reset"], "quota_snapshots": {"premium_interactions": quota}}
        def answer(value, code=0):
            return patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], code, json.dumps(value), ""))
        with answer(body):
            self.assertEqual(fc.account(NOW), LIMITS)
            self.assertIsNone(fc.account(datetime(2027, 1, 1, 0, 5, tzinfo=timezone.utc)))  # Still shows December.
        with answer(body | {"quota_snapshots": {"premium_interactions": quota | {"quota_remaining": -5}}}):
            self.assertEqual(fc.account(NOW)["left"], 0)
        for value, code in ((body, 1), ({"message": "Not Found"}, 0), ({"quota_snapshots": None}, 0), ([], 0),
                            (body | {"quota_snapshots": {"premium_interactions": None}}, 0),
                            *((body | {"quota_snapshots": {"premium_interactions": quota | {k: bad}}}, 0)
                              for k in ("credits_used", "entitlement", "quota_remaining") for bad in (None, "5")),
                            (body | {"quota_reset_date_utc": None}, 0), (body | {"quota_reset_date_utc": "2027-01-01"}, 0)):
            with answer(value, code), self.subTest(value=value):
                self.assertIsNone(fc.account(NOW))
        with patch.object(subprocess, "run", side_effect=subprocess.TimeoutExpired("gh", 5)) as run:
            self.assertIsNone(fc.account(NOW))
        self.assertEqual((run.call_count, run.call_args.kwargs["timeout"]), (1, 5))

    def test_early_in_a_month_the_last_known_share_of_the_logs_stays(self):
        session(self.home, "a", [usage(NOW - timedelta(days=d), str(d), 100_000, written=100_000) for d in (1, 2, 25)])
        def scale(now, **limits):
            with patch.object(fc, "account", return_value=LIMITS | limits if limits else None), \
                    patch.object(self.source, "pages", return_value=[]):
                return fc.read(self.source, now, home=self.home)["scale"]
        self.assertEqual(scale(NOW, used=1200), .6)  # 2,000 credits logged since the first; 25 days ago was last month.
        january = datetime(2027, 1, 3, tzinfo=timezone.utc)
        session(self.home, "b", [usage(january - timedelta(days=1), "jan", 100_000, written=100_000)])
        self.assertEqual(scale(january, used=0, reset="2027-02-01T00:00:00Z"), .6)
        self.assertEqual(scale(datetime(2027, 1, 1, 0, 5, tzinfo=timezone.utc)), .6)  # The account still showed December.
        session(self.home, "broken", ['{"type":"session.usage_record"}'] * 9)
        self.assertEqual(scale(datetime(2027, 1, 9, tzinfo=timezone.utc), used=900, reset="2027-02-01T00:00:00Z"), .6)
        with patch.object(fc, "account", side_effect=AssertionError), patch.object(self.source, "pages", side_effect=AssertionError):
            self.assertEqual(fc.read(self.source, january, fetch=False, home=self.home)["scale"], .6)
            # A page drawn from the cache knows nothing newer than the cache.
            self.assertEqual(len(fc.read(self.source, ago(days=1, hours=1), fetch=False, home=self.home)["requests"]), 1)


    def test_more_than_one_unreadable_entry_in_a_hundred_counts_as_partial(self):
        session(self.home, "a", [usage(ago(minutes=n + 1), str(n), 1000) for n in range(99)])
        for broken, partial in ((1, False), (2, True)):
            session(self.home, f"broken{broken}", ['{"type":"session.usage_record"}'])
            out = fc.read(self.source, NOW, fetch=False, home=self.home)
            self.assertEqual((len(out["requests"]), out["unread"], out["partial"]), (99, broken, partial))


class SectionTests(unittest.TestCase):
    WHO = {"lead": (fc.LEAD, fc.LEAD), "a": (fc.CODING, "<b>Widgets"), "b": (fc.CODING, "Sync")}

    def page(self, data):
        return SpyPage({"now": NOW, "shipped": [{"merged": ago(days=1)}], "credits": data})

    def test_forecast_brings_the_log_pace_to_the_accounts_scale(self):
        steady = [(ago(days=d, hours=1), "a", 20_000) for d in range(14)]
        a = fc.summary(got(steady), [], NOW, timezone.utc)
        # Half of 20,000 a day for the 11.5 days left.
        self.assertEqual(round(a["account"]["expected"]), 235_000)
        self.assertEqual(fc.headline(a), "Enough until the reset: at the pace of the last 3 days about 235,000 of 400,000 "
                                         "credits are used by Jan 1. Use is steady: the last 7 days took about as much as the "
                                         "week before.")
        short = fc.summary(got(steady, account=LIMITS | {"left": 40_000, "used": 360_000}), [], NOW, timezone.utc)
        self.assertTrue(fc.headline(short).startswith("Not enough: at the pace of the last 3 days the credits run out around "
                                                      "Dec 24, before the reset on Jan 1."), fc.headline(short))
        empty = fc.summary(got(steady, account=LIMITS | {"left": 0, "used": 408_000}), [], NOW, timezone.utc)
        self.assertTrue(fc.headline(empty).startswith("All 400,000 credits are used. The reset is on Jan 1."))
        idle = fc.summary(got([], account=LIMITS | {"left": 0, "used": 408_000}), [], NOW, timezone.utc)
        self.assertEqual(fc.headline(idle), "All 400,000 credits are used. The reset is on Jan 1.")
        self.assertIsNone(fc.forecast(got(steady), datetime(2027, 1, 2, tzinfo=timezone.utc)))
        unknown = fc.summary(got(steady, scale=None), [], NOW, timezone.utc)
        self.assertTrue(fc.headline(unknown).startswith("120,000 of 400,000 credits are used. The reset is on Jan 1."))

    def test_sentence_and_big_number_give_the_same_answer(self):
        for last, words, arrow in ((150, "Use is going up: the last 7 days took 50% more than the week before.", "bad\">↑"),
                                   (40, "Use is going down: the last 7 days took 60% less than the week before.", "good\">↓"),
                                   (105, "Use is steady: the last 7 days took about as much as the week before.", "\">→")):
            # The last day alone would say the opposite.
            uses = [(ago(hours=1), "a", 0), (ago(days=2), "a", last * 7), (ago(days=9), "a", 700)]
            html = fc.html(self.page(got(uses, account=None)))
            self.assertIn(f'<p class="answer">{words}</p>', html)
            self.assertRegex(html, f"{last} a day <span class=\"delta\">in the last 7 days</span> <span class=\"delta {arrow} "
                                   "from 100 the week before")
            self.assertIn("Credits per day in the logs, last 14 days", html)

    def test_days_and_users_add_up_to_the_same_week(self):
        many = {f"s{i}": (fc.CODING, "Same name") for i in range(9)}
        data = got([(ago(hours=1), "lead", 40), (ago(days=1), "a", 30), (ago(days=2), "x", 10), (ago(days=9), "a", 7)]
                   + [(ago(days=3), s, 1) for s in many], self.WHO | many, [(ago(days=1), 11)])
        a = fc.summary(data, [{"merged": ago(days=1)}, {"merged": ago(days=9)}], NOW, timezone.utc)
        self.assertEqual(a["week"], {fc.LEAD: 40, fc.CODING: 39, fc.AGENTS: 11, fc.REST: 10})
        self.assertEqual([(u["name"], u["credits"]) for u in a["users"]],
                         [(fc.LEAD, 40), ("<b>Widgets", 30), (fc.AGENTS, 11), (fc.REST, 10)] + [("Same name", 1)] * 5
                         + [("4 smaller coding sessions", 4)])
        self.assertEqual((a["bars"][fc.CODING][-4:], a["bars"][fc.CODING][-10]), ([9, 0, 30, 0], 7))
        self.assertEqual(a["ideas"], [(90, 1), (7, 1)])  # Other projects cost no Changelog idea.

    def test_page_shows_the_split_without_naming_other_projects(self):
        data = got([(ago(hours=1), "lead", 60), (ago(hours=2), "a", 30), (ago(hours=3), "private-session", 10)], self.WHO,
                   unread=3, known=False)
        page = self.page(data)
        html = fc.html(page)
        self.assertNotIn("private-session", html)
        self.assertIn("&lt;b&gt;Widgets", html)
        self.assertEqual(re.findall(r"<li><span>([^<]*)</span><b>(\d+%)", html)[:4],
                         [(fc.LEAD, "60%"), (fc.CODING, "30%"), (fc.AGENTS, "0%"), (fc.REST, "10%")])
        self.assertIn("Loading the conversation again after a pause</span><b>50%", html)
        for note in ("shows about 50% of their total", "3 log entries could not be read", "could not be told apart",
                     "Copilot&#x27;s own builds on GitHub report no credits"):
            self.assertIn(note, html)
        self.assertEqual([t["y"][-1] for t in page.drawn[0]], [60, 30, 0, 10])

    def test_unreadable_entries_allow_no_forecast_and_no_trend(self):
        uses = [(ago(days=2), "a", 100), (ago(days=9), "a", 700)]
        data = got(uses, unread=600, partial=True)
        shipped = [{"merged": ago(days=1)}, {"merged": ago(days=9)}]
        html = fc.html(SpyPage({"now": NOW, "shipped": shipped, "credits": data}))
        self.assertIn('<p class="answer">120,000 of 400,000 credits are used. The reset is on Jan 1.</p>', html)
        self.assertIn("600 log entries could not be read, so these numbers are too low.", html)
        self.assertFalse(re.search("Expected by|from \\d", html), html)
        empty = fc.html(self.page(got(unread=1, partial=True)))
        self.assertIn("1 log entry could not be read", empty)

    def test_missing_sources_are_said(self):
        self.assertEqual(fc.html(self.page(None)), "")
        html = fc.html(self.page(got(account=None, scale=None)))
        self.assertIn("The account figures are not available, so there is no forecast.", html)
        self.assertIn("No use in the last 7 days found in the logs", html)


if __name__ == "__main__":
    unittest.main()
