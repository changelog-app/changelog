from datetime import datetime, timezone
import io
import json
import unittest
import urllib.error
import urllib.parse
from unittest.mock import patch

from scripts import supabase_sync_check as check

NOW = datetime(2026, 12, 21, 8, 0, tzinfo=timezone.utc)
ENV = {"SUPABASE_ACCESS_TOKEN": "sbp_synthetictoken0000", "SUPABASE_PROJECT_ID": "abcdefghijklmnopqrst"}
UUID = "6f1c2b3a-0000-4000-8000-00000000abcd"
DB = [{"metric": "events", "label": "written", "n": 14}, {"metric": "push_jobs", "label": "done", "n": 12},
      {"metric": "push_jobs", "label": "dropped", "n": 1}]
LOGS = {"result": [{"route": "widget-summary", "result": "ok", "requests": "30"},
                   {"route": "widget-summary", "result": "5xx", "requests": "2"},
                   {"route": "push", "result": "ok", "requests": 13}, {"route": "realtime", "result": "4xx", "requests": 1}]}


class SupabaseSyncCheckTests(unittest.TestCase):
    def run_check(self, db=DB, logs=LOGS, **env):
        sent = []
        def call(request):
            sent.append(request)
            return db if request.full_url.endswith("/database/query") else logs
        out = io.StringIO()
        with patch.object(check, "call", call):
            code = check.main(ENV | env, NOW, out)
        return code, out.getvalue(), sent

    def test_prints_fixed_practice_and_gateway_counts_for_the_window(self):
        code, text, sent = self.run_check(SINCE="2026-12-21T07:15Z", UNTIL="2026-12-21T07:40Z")
        self.assertEqual(code, 0)
        self.assertIn("Window (UTC): 2026-12-21T07:15:00Z to 2026-12-21T07:40:00Z", text)
        for row in ("| events written | 14 |", "| push_jobs pending | 0 |", "| push_jobs done | 12 |",
                    "| push_jobs dropped | 1 |", "| push_jobs other | 0 |", "| widget-summary | 30 | 0 | 2 |",
                    "| push | 13 | 0 | 0 |", "| realtime | 0 | 1 | 0 |"):
            self.assertIn(row, text)
        db, logs = sent
        body = json.loads(db.data)
        self.assertIs(body["read_only"], True)
        self.assertIn("l.practice", body["query"])
        self.assertIn("'2026-12-21T07:15:00Z'::timestamptz", body["query"])
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(logs.full_url).query)
        self.assertEqual((query["iso_timestamp_start"], query["iso_timestamp_end"]),
                         (["2026-12-21T07:15:00Z"], ["2026-12-21T07:40:00Z"]))
        self.assertEqual({r.get_header("Authorization") for r in sent}, {"Bearer sbp_synthetictoken0000"})
        self.assertEqual({r.get_header("User-agent") for r in sent}, {check.AGENT})  # Not Python-urllib (403).
        self.assertNotIn(ENV["SUPABASE_PROJECT_ID"], text)
        self.assertNotIn(ENV["SUPABASE_ACCESS_TOKEN"], text)

    def test_any_unexpected_row_shape_hides_that_block_and_fails(self):
        # Owner trial output is public: a changed query or API must never put rows, IDs or payloads in the summary.
        for rows in ([{**DB[0], "log_id": UUID}], [{"metric": "events", "label": UUID, "n": 1}],
                     [{"metric": "events", "label": "written", "n": UUID}], [{"metric": "events", "label": "written", "n": True}],
                     [DB[0], DB[0]], {"rows": DB}, [[UUID]], "line"):
            with self.subTest(rows=rows):
                code, text, _ = self.run_check(db=rows)
                self.assertEqual(code, 1)
                self.assertIn("| unavailable (unexpected rows) | - |", text)
                self.assertIn("| widget-summary | 30 | 0 | 2 |", text)
                self.assertNotIn(UUID, text)
        for logs in ({"result": [{"route": "/functions/v1/push?x=" + UUID, "result": "ok", "requests": 1}]},
                     {"result": LOGS["result"], "error": "bad sql " + UUID}, [UUID], 403):
            with self.subTest(logs=logs):
                code, text, _ = self.run_check(logs=logs)
                self.assertEqual(code, 1)
                why = ("HTTP 403" if logs == 403 else "query error" if isinstance(logs, dict) and "error" in logs
                       else "unexpected rows")
                self.assertIn(f"| unavailable ({why}) | - | - | - |", text)
                self.assertIn("| events written | 14 |", text)
                self.assertNotIn(UUID, text)

    def test_failed_calls_say_why_in_fixed_words(self):
        # Run 50757884967 failed with nothing in the log: the reason must reach it, never a body.
        for reply, why in ((401, "HTTP 401"), (0, "no response")):
            code, text, _ = self.run_check(db=reply, logs=reply)
            self.assertEqual(code, 1)
            self.assertIn(f"| unavailable ({why}) | - |", text)
            self.assertIn(f"| unavailable ({why}) | - | - | - |", text)

    def test_http_errors_report_only_the_status(self):
        leak = io.BytesIO(f"token {ENV['SUPABASE_ACCESS_TOKEN']} row {UUID}".encode())
        error = urllib.error.HTTPError("https://api.supabase.com/x", 401, "Unauthorized", {}, leak)
        with patch("urllib.request.urlopen", side_effect=error):
            self.assertEqual(check.call(urllib.request.Request("https://api.supabase.com/x")), 401)
        block = urllib.error.HTTPError("https://api.supabase.com/x", 403, "Forbidden", {},
                                       io.BytesIO(b"<title>Access denied</title> error code: 1010 " + UUID.encode()))
        with patch("urllib.request.urlopen", side_effect=block):
            self.assertEqual(check.call(urllib.request.Request("https://api.supabase.com/x")), check.EDGE_BLOCK)
        code, text, _ = self.run_check(db=check.EDGE_BLOCK, logs=403)
        self.assertIn("| unavailable (HTTP 403, edge blocked client) | - |", text)
        self.assertIn("| unavailable (HTTP 403) | - | - | - |", text)
        self.assertNotIn(UUID, text)
        with patch("urllib.request.urlopen", side_effect=OSError(UUID)):
            self.assertEqual(check.call(urllib.request.Request("https://api.supabase.com/x")), 0)

    def test_window_defaults_to_two_hours_and_rejects_bad_input(self):
        self.assertEqual(check.window({}, NOW), (datetime(2026, 12, 21, 6, 0, tzinfo=timezone.utc), NOW))
        self.assertEqual(check.window({"HOURS": "0.5", "UNTIL": "2026-12-21T07:40"}, NOW)[0],
                         datetime(2026, 12, 21, 7, 10, tzinfo=timezone.utc))
        for env in ({"HOURS": "25"}, {"HOURS": "-1"}, {"HOURS": "2h"}, {"HOURS": "0"}, {"SINCE": "2026-12-21 07:15"},
                    {"SINCE": "2026-12-21T07:15+02:00"}, {"SINCE": "2026-12-19T07:15Z"},
                    {"SINCE": "2026-12-21T07:40Z", "UNTIL": "2026-12-21T07:15Z"}, {"UNTIL": "2026-12-22T00:00Z"},
                    {"SINCE": "2026-12-21T07:15Z'; drop table logs; --"}):
            with self.subTest(env=env), self.assertRaises(ValueError):
                check.window(env, NOW)
        code, text, sent = self.run_check(HOURS="99")
        self.assertEqual((code, sent), (1, []))
        self.assertEqual(text, "Supabase sync check: HOURS: a number up to 24.\n")
        code, text, sent = self.run_check(SUPABASE_PROJECT_ID="https://evil.example")
        self.assertEqual((code, sent), (1, []))


if __name__ == "__main__":
    unittest.main()
