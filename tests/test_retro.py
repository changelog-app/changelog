from datetime import date, datetime, timedelta, timezone
import json
import io
import unittest
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

from scripts.factory import guardrail_report, retro
from tests.test_assignment_isolation import WORKFLOWS, load_workflow


NOW = datetime(2027, 1, 4, 3, 37, tzinfo=timezone.utc)
SUNDAY = date(2027, 1, 3)
ROW = dict.fromkeys(retro.KEYS, 4)
DAYS = {str(SUNDAY - i * retro.DAY): ROW for i in range(7)}


def issue(number, state="open", created="2027-01-03T00:00:00Z"):
    return {"number": number, "state": state, "created_at": created, "title": "Synthetic",
            "body": "", "labels": [{"name": retro.LABEL}], "user": {"id": retro.BOT_ID}}


class RetroTests(unittest.TestCase):
    def test_probe_checks_live_ledger_even_when_tick_not_due(self):
        marker = f"<!-- factory-metrics:v1 {retro.week(SUNDAY)}"
        comment = {"user": {"id": retro.BOT_ID}, "body": marker + "\ninvalid\n-->"}
        with patch.dict("os.environ", GH_REPO="sample/repo", FACTORY_TICK="true",
                        FACTORY_CONTROLS_ISSUE="7", ASSIGNMENT_EXPIRY="2027-01-11"), \
                patch.object(retro, "datetime", wraps=datetime) as clock, \
                patch.object(retro, "api", side_effect=[issue(7), [comment]]) as reads, \
                patch.object(retro, "write_json", side_effect=AssertionError):
            clock.now.return_value = NOW
            with self.assertRaises(ValueError):
                retro.main(dry_run=True)
            self.assertEqual(reads.call_args.args, ("repos/sample/repo/issues/7/comments?per_page=100",))
            self.assertEqual(reads.call_args.kwargs, {"paginate": True})

    def test_workflow_shares_concurrency_and_uses_trusted_checkout(self):
        workflow = load_workflow(WORKFLOWS / "factory-retro.yml")
        events = workflow.get("on", workflow.get("true"))
        self.assertEqual(events["workflow_run"], {
            "workflows": ["CI"], "types": ["completed"], "branches": ["main"],
        })
        self.assertEqual(events["schedule"], [{"cron": "37 3 * * *"}])
        self.assertEqual(events["workflow_call"]["inputs"]["tick"]["type"], "boolean")
        job = workflow["jobs"]["metrics"]
        self.assertEqual(job["concurrency"], {
            "group": "factory-metrics-and-retro", "cancel-in-progress": False,
        })
        for check in ("github.ref == 'refs/heads/main'",
                      "github.event.workflow_run.event == 'push'",
                      "github.event.workflow_run.head_branch == 'main'",
                      "github.event.workflow_run.head_repository.full_name == github.repository"):
            self.assertIn(check, job["if"])
        self.assertEqual(job["steps"][0]["with"], {"ref": "main", "persist-credentials": False})
        self.assertEqual(len(job["steps"]), 4)
        for probe_step in job["steps"][2:]:
            self.assertEqual(probe_step["if"], "${{ !cancelled() && !inputs.tick && github.event.schedule == '37 3 * * *' }}")
            self.assertEqual(probe_step["env"]["GH_TOKEN"], "${{ github.token }}")

    def test_quota_includes_closed_and_unlabeled_recent_proposals(self):
        closed = issue(1, "closed")
        closed.update(labels=[], body=retro.PROPOSAL + "earlier -->")
        for opened, recent, expected in (([], [closed] * 3, 0), ([issue(1)] * 3, [], 0),
                                          ([], [closed] * 2, 1), ([], [], 3)):
            with self.subTest(expected=expected), patch.object(retro, "api", side_effect=[
                opened, recent, [{"name": retro.LABEL}]
            ]), patch.object(retro, "write_json", return_value='{"number":9}') as write:
                retro.publish_proposals("sample/repo", DAYS, SUNDAY, NOW)
                self.assertEqual(write.call_count, expected)
                for call in write.call_args_list:
                    self.assertEqual(call.args[:2], ("repos/sample/repo/issues", "POST"))
                    self.assertEqual(call.args[2]["labels"], [retro.LABEL])
                    body = call.args[2]["body"]
                    form = body.split("](https://", 1)[1].split(")", 1)[0]
                    query = parse_qs(urlsplit("https://" + form).query)
                    self.assertEqual(query["template"], ["idea.yml"])
                    self.assertIn("Target:", query["acceptance"][0])
                    self.assertNotIn("needs:decision", call.args)

    def test_quota_lookup_failure_never_files(self):
        with patch.object(retro, "api", side_effect=[[], RuntimeError()]), patch.object(retro, "write_json") as write:
            with self.assertRaises(RuntimeError):
                retro.publish_proposals("sample/repo", DAYS, SUNDAY, NOW)
            write.assert_not_called()

    def test_failed_proposal_reserves_its_slot_and_next_proposal_runs(self):
        closed = issue(1, "closed")
        with patch.object(retro, "api", side_effect=[[], [closed], [{"name": retro.LABEL}]]), \
                patch.object(retro, "write_json", side_effect=[RuntimeError(), '{"number":5}']) as write:
            with self.assertRaises(retro.IncompleteSweep) as result:
                retro.publish_proposals("sample/repo", DAYS, SUNDAY, NOW)
            self.assertEqual(result.exception.items, {"proposals"})
            self.assertEqual(write.call_count, 2)

    def test_no_proposals_from_unknown_or_one_off_observations(self):
        days = {key: dict.fromkeys(retro.KEYS) for key in DAYS}
        days[str(SUNDAY)] = ROW
        self.assertEqual(list(retro.recommendations(days)), [])

    def test_missed_cron_ci_catchup_and_late_cron_publish_once(self):
        comments, issues = [], []
        number = 42
        repo = "sample/repo"
        marker, _, _ = retro.ledger([], SUNDAY)
        body = marker + "\n" + json.dumps({key: value for key, value in DAYS.items()
                                           if key != str(SUNDAY)}) + "\n-->"
        comments.append({"id": 1, "body": body, "user": {"id": retro.BOT_ID}})
        comments.append({"id": 2, "body": marker + "\ninvalid", "user": {"id": 7}})

        def api(path, **kwargs):
            if path.endswith("/issues/42"):
                return issue(number)
            if "/comments?" in path:
                return comments.copy()
            if "/labels?" in path:
                return [{"name": retro.LABEL}]
            self.assertIn("/issues?state=", path)
            return issues.copy()

        def write(path, method, data):
            if path.endswith("/issues"):
                item = issue(len(issues) + 10, created=(NOW + retro.DAY).isoformat())
                item.update(title=data["title"], body=data["body"])
                issues.append(item)
                return json.dumps(item)
            if method == "PATCH":
                comments[0]["body"] = data["body"]
            else:
                comments.append({"id": 3, "user": {"id": retro.BOT_ID}, "body": data["body"]})

        with patch.dict("os.environ", GH_REPO=repo, FACTORY_CONTROLS_ISSUE=str(number),
                        ASSIGNMENT_EXPIRY="2027-01-11", WEEKLY_RETRO="true",
                        GITHUB_EVENT_NAME="workflow_run",
                        CI_COMPLETED_AT=(NOW - timedelta(seconds=1)).isoformat()), \
                patch.object(retro, "datetime", wraps=datetime) as clock, \
                patch.object(retro, "collect", return_value=ROW) as collect, \
                patch.object(retro.queue_metrics, "collect", return_value={"rechecks_per_merge": None}) as queue, \
                patch.object(retro, "guardrail_reviews", return_value=None), patch.object(retro, "api", side_effect=api), \
                patch.object(retro, "weekly_stalls", return_value={23}), \
                patch.object(retro, "write_json", side_effect=write) as writes:
            clock.now.return_value = NOW + retro.DAY
            retro.main()
            writes.assert_not_called()
            collect.assert_not_called()
            with patch.dict("os.environ", CI_COMPLETED_AT=(NOW + retro.DAY).isoformat()):
                retro.main()
            writes.reset_mock()
            clock.now.return_value += timedelta(minutes=1)
            with patch.dict("os.environ", CI_COMPLETED_AT=clock.now.return_value.isoformat()):
                retro.main()
                writes.assert_not_called()
            with patch.dict("os.environ", GITHUB_EVENT_NAME="issue_comment", FACTORY_TICK="true"):
                retro.main()
                writes.assert_not_called()
            collect.assert_called_once_with(repo, SUNDAY, require_pages=True)
            with patch.dict("os.environ", GITHUB_EVENT_NAME="schedule"):
                retro.main()
            queue.assert_called_once_with(repo, datetime(2026, 12, 28, tzinfo=timezone.utc),
                                          datetime(2027, 1, 4, tzinfo=timezone.utc))
        digests = [c["body"] for c in comments if c["body"].startswith("<!-- factory-digest:")]
        self.assertEqual(len(digests), 1)
        self.assertEqual(len(issues), 3)
        digest = digests[0]
        self.assertIn("2026-W53", digest)
        self.assertIn("2027-01-11", digest)
        self.assertIn('<!-- factory-queue:v1 {"rechecks_per_merge": null} -->', digest)
        self.assertIn("/pulls?q=is%3Aopen+label%3Aneeds%3Adecision", digest)
        self.assertIn("Stopped after two red CI rounds: #23.", digest)
        self.assertIn("Human factory dispatches, 2027-01-01 through 2027-01-03 (UTC): 12.", digest)
        self.assertIn("- [ ] Check agent docs for `caveman` full style.", digest)
        self.assertIn("Built / In progress / Next list against merged work and open issues", digest)
        self.assertIn("batch any updates in one PR. Use `humanizer`.", digest)
        self.assertNotIn("@", digest)

    def test_tick_uses_wall_clock_not_caller_payload_and_only_checks_weekly_due(self):
        controls = issue(42)
        published = {"user": {"id": retro.BOT_ID}, "body": "<!-- factory-digest:v1 2026-W53 -->\nDone"}
        with patch.dict("os.environ", FACTORY_TICK="true", WEEKLY_RETRO="true", GITHUB_EVENT_NAME="workflow_run",
                        CI_COMPLETED_AT="", GH_REPO="sample/repo", FACTORY_CONTROLS_ISSUE="42"), \
                patch.object(retro, "datetime", wraps=datetime) as clock, \
                patch.object(retro, "api", side_effect=[controls, [published]]) as api, \
                patch.object(retro, "record_metrics") as metrics:
            clock.now.return_value = NOW - timedelta(seconds=1)
            retro.main()
            api.assert_not_called()
            clock.now.return_value = NOW
            retro.main()
            self.assertEqual(api.call_count, 2)
            metrics.assert_not_called()

    def test_failed_day_preserves_good_days_and_retries_before_publishing(self):
        comments = []
        failed_day = SUNDAY - 2 * retro.DAY
        missed = []

        def collect(repo, day, *, require_pages):
            self.assertTrue(require_pages)
            if day == failed_day and not missed:
                missed.append(day)
                raise RuntimeError("unavailable")
            return ROW

        def save(repo, number, existing, body):
            if existing:
                existing["body"] = body
            else:
                comments.append({"body": body, "user": {"id": retro.BOT_ID}})

        with patch.dict("os.environ", FACTORY_TICK="true", WEEKLY_RETRO="true", GH_REPO="sample/repo",
                        FACTORY_CONTROLS_ISSUE="42", ASSIGNMENT_EXPIRY="2027-01-11"), \
                patch.object(retro, "datetime", wraps=datetime) as clock, \
                patch.object(retro, "api", side_effect=[issue(42), comments, issue(42), comments]), \
                patch.object(retro, "collect", side_effect=collect) as reads, \
                patch.object(retro, "save_comment", side_effect=save), \
                patch.object(retro.queue_metrics, "collect", return_value={}) as queue, \
                patch.object(retro, "guardrail_reviews", return_value=None), \
                patch.object(retro, "weekly_stalls", return_value=set()), \
                patch.object(retro, "publish_proposals", return_value=[]) as proposals:
            clock.now.return_value = NOW
            with self.assertRaises(retro.IncompleteSweep) as result:
                retro.main()
            self.assertEqual(result.exception.items, {str(failed_day)})
            self.assertEqual(reads.call_count, 7)
            self.assertEqual(len(retro.ledger(comments, SUNDAY)[2]), 6)
            self.assertEqual(len(comments), 1)
            proposals.assert_not_called()
            queue.assert_called_once()
            retro.main()
            self.assertEqual(reads.call_count, 8)
            self.assertIn("<!-- factory-digest:v1", comments[1]["body"])

    def test_skip_output_excludes_untrusted_data(self):
        with patch.object(retro, "main", side_effect=retro.IncompleteSweep({"1", "2027-01-01", "raw\ninput"})), \
                patch.dict("os.environ", GITHUB_OUTPUT="output"), \
                patch("builtins.open", return_value=io.StringIO()) as output:
            file = output.return_value
            with patch.object(file, "close"), self.assertRaises(SystemExit):
                retro.cli()
            self.assertEqual(file.getvalue(), "skipped=1 2027-01-01\nreasons=1:retro_error\n")

    def test_numeric_skip_reasons_cover_items_past_legacy_summary_limit(self):
        issues = {str(n) for n in range(1, 106)}
        with patch.object(retro, "main", side_effect=retro.IncompleteSweep(issues)), \
                patch.dict("os.environ", GITHUB_OUTPUT="output"), \
                patch("builtins.open", return_value=io.StringIO()) as output:
            file = output.return_value
            with patch.object(file, "close"), self.assertRaises(SystemExit):
                retro.cli()
            skipped, reasons = [line.partition("=")[2].split() for line in file.getvalue().splitlines()]
            self.assertEqual(len(skipped), 100)
            self.assertEqual(set(reasons), {f"{n}:retro_error" for n in issues})

    def test_weekly_stall_uses_only_verified_notices_in_window(self):
        start = NOW.replace(hour=0, minute=0) - 7 * retro.DAY
        end = start + 7 * retro.DAY
        repo = "sample/repo"
        head = "a" * 40
        repository = {"full_name": repo}
        pull = {"number": 23, "state": "open", "user": {"id": 198982749},
                "head": {"sha": head, "repo": repository}, "base": {"ref": "main", "repo": repository}}
        run = {"event": "pull_request", "path": ".github/workflows/ci.yml", "conclusion": "failure",
               "head_repository": repository, "head_sha": head}
        comments, labels = [], []

        def request(method, path, payload=None):
            if method == "GET":
                return [pull] if path.startswith("commits/") else comments.copy()
            if path.endswith("/labels"):
                labels.extend(payload["labels"])
            else:
                comments.append(payload | {"user": {"id": retro.BOT_ID}, "created_at": start.isoformat(),
                                           "updated_at": start.isoformat(),
                                           "issue_url": f"https://api.github.com/repos/{repo}/issues/23"})

        for attempt in (1, 2, 2):
            guardrail_report.record_red(request, {"workflow_run": run | {"run_attempt": attempt}}, repo, ())
        self.assertEqual(labels, ["needs:decision"])
        self.assertEqual(len(comments), 3)
        item = comments[-1]
        with patch.object(retro, "api", return_value=[
                item | {"user": {"id": 1}},
                item | {"updated_at": end.isoformat()},
                item | {"created_at": end.isoformat(), "updated_at": end.isoformat()},
                item | {"issue_url": item["issue_url"].replace("/23", "/24")},
                *comments, item]):
            self.assertEqual(retro.weekly_stalls(repo, start, end), {23})

    def test_invalid_expiry_never_echoed(self):
        with self.assertRaises(ValueError) as err:
            retro.expiry_date("synthetic-non-date")
        self.assertNotIn("synthetic", str(err.exception))
        self.assertIn("Replace the token privately", retro.digest("sample/repo", [], SUNDAY, NOW.date()))

    def test_halt_prevents_collection_and_writes(self):
        controls = issue(42)
        controls["labels"] = [{"name": "factory:halt"}]
        with patch.dict("os.environ", GH_REPO="sample/repo", FACTORY_CONTROLS_ISSUE="42"), \
                patch.object(retro, "api", return_value=controls), patch.object(retro, "collect") as collect, \
                patch.object(retro, "run") as write:
            retro.main()
            collect.assert_not_called()
            write.assert_not_called()

    def test_ledger_rejects_text_in_numeric_record(self):
        marker, _, _ = retro.ledger([], SUNDAY)
        record = {str(SUNDAY): ROW | {"red_rounds": "synthetic text"}}
        comment = {"user": {"id": retro.BOT_ID}, "body": marker + "\n" + json.dumps(record) + "\n-->"}
        with self.assertRaises(ValueError):
            retro.ledger([comment], SUNDAY)

    def test_backfills_legacy_rows_without_treating_missing_dispatches_as_zero(self):
        marker, _, _ = retro.ledger([], SUNDAY)
        legacy = {key: value for key, value in ROW.items() if key != "human_dispatches"}
        body = marker + "\n" + json.dumps({str(SUNDAY): legacy}) + "\n-->"
        comment = {"id": 1, "user": {"id": retro.BOT_ID}, "body": body}
        self.assertIsNone(retro.ledger([comment], SUNDAY)[2][str(SUNDAY)]["human_dispatches"])
        with patch.object(retro, "collect", return_value=dict.fromkeys(retro.KEYS, 2)), \
                patch.object(retro, "write_json"):
            records = retro.record_metrics("sample/repo", 42, [comment], [SUNDAY], missing_only=True)
        self.assertEqual(records[str(SUNDAY)], legacy | {"human_dispatches": 2})

    def test_daily_job_refresh_preserves_complete_day_dispatch_evidence(self):
        marker, _, _ = retro.ledger([], SUNDAY)
        body = marker + "\n" + json.dumps({str(SUNDAY): ROW}) + "\n-->"
        comment = {"id": 1, "user": {"id": retro.BOT_ID}, "body": body}
        for sample in (dict.fromkeys(retro.KEYS), ROW | {"red_rounds": 2, "human_dispatches": 0}):
            with self.subTest(sample=sample), patch.object(retro, "collect", return_value=sample), \
                    patch.object(retro, "write_json"):
                records = retro.record_metrics("sample/repo", 42, [comment], [SUNDAY])
                self.assertEqual(records[str(SUNDAY)]["human_dispatches"], ROW["human_dispatches"])
                self.assertEqual(records[str(SUNDAY)]["red_rounds"], sample["red_rounds"] or ROW["red_rounds"])

    def test_digest_requires_all_three_complete_days_for_zero(self):
        records = {day: {"human_dispatches": 0} for day in DAYS}
        self.assertTrue(retro.dispatch_summary(records, SUNDAY).endswith("(UTC): 0."))
        for missing in ({}, {"human_dispatches": None}):
            records[str(SUNDAY - retro.DAY)] = missing
            self.assertIn("unknown (incomplete evidence)", retro.dispatch_summary(records, SUNDAY))

    def test_guardrail_link_requires_current_bot_report(self):
        report = issue(7) | {"body": "<!-- factory-guardrail:weekly:v1:2026-12-28 -->\nSynthetic"}
        others = [report | {"user": {"id": 7}}, report | {"pull_request": {}},
                  report | {"body": report["body"].replace("12-28", "12-21")}]
        with patch.object(retro, "api", side_effect=[others, others + [report]]):
            self.assertIsNone(retro.guardrail_reviews("sample/repo", SUNDAY))
            self.assertEqual(retro.guardrail_reviews("sample/repo", SUNDAY), "Review the weekly guardrail report: #7.")


if __name__ == "__main__":
    unittest.main()
