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
        with patch.dict("os.environ", GH_REPO="sample/repo", FACTORY_CONTROLS_ISSUE="7", ASSIGNMENT_EXPIRY="2027-01-11"), \
                patch.object(retro, "datetime", wraps=datetime) as clock, \
                patch.object(retro, "api", side_effect=[issue(7), [comment]]) as reads, \
                patch.object(retro, "write_json", side_effect=AssertionError):
            clock.now.return_value = NOW - timedelta(seconds=1)
            with self.assertRaises(ValueError):
                retro.main(dry_run=True)
            self.assertEqual(reads.call_args.args, ("repos/sample/repo/issues/7/comments?per_page=100",))
            self.assertEqual(reads.call_args.kwargs, {"paginate": True})

    def test_only_tick_or_manual_dispatch_can_publish_with_trusted_checkout(self):
        workflow = load_workflow(WORKFLOWS / "factory-retro.yml")
        events = workflow.get("on", workflow.get("true"))
        self.assertEqual(set(events), {"workflow_call", "workflow_dispatch"})
        self.assertEqual(events["workflow_call"]["inputs"]["tick"]["type"], "boolean")
        job = workflow["jobs"]["weekly"]
        self.assertEqual(job["concurrency"], {
            "group": "factory-metrics-and-retro", "cancel-in-progress": False,
        })
        for check in ("github.ref == 'refs/heads/main'", "inputs.tick == true", "github.event_name == 'workflow_dispatch'"):
            self.assertIn(check, job["if"])
        self.assertEqual(job["steps"][0]["with"], {"ref": "main", "persist-credentials": False})
        steps = {step["id"]: step for step in job["steps"] if "id" in step}
        self.assertEqual(steps["budget"]["if"], "inputs.tick != true")
        self.assertEqual(steps["budget"]["run"], "python3 -m scripts.factory.sweep_transport --reporting-budget")
        self.assertEqual(steps["retro"]["if"], "inputs.tick == true || steps.budget.outputs.reporting == 'true'")
        self.assertNotIn("budget", str(workflow["jobs"]["probe"]))

    def test_unset_controls_use_only_unique_verified_open_status(self):
        body = retro.factory_status.render("sample/repo", {}, {}, "2027-01-04T03:37:00Z", True, 5000, 0, 2, {})
        status = issue(42) | {"title": retro.factory_status.TITLE, "body": body}
        others = [status | {"user": {"id": 7}}, status | {"pull_request": {}}, status | {"body": ""}]
        trusted = {"state": "OPEN", "title": status["title"], "body": body,
                   "author": {"__typename": "Bot", "databaseId": retro.BOT_ID},
                   "editor": None, "lastEditedAt": None, "renames": {"nodes": []}}
        with patch.dict("os.environ", FACTORY_CONTROLS_ISSUE=""), \
                patch.object(retro, "api", side_effect=[others, others + [status, status], others + [status], [status]]), \
                patch.object(retro.dashboard.Repository, "read", side_effect=[
                    {"issue": trusted | {"editor": {"__typename": "User"}}}, {"issue": trusted}]) as verify:
            for _ in range(3):
                with self.assertRaises(retro.IncompleteSweep) as result:
                    retro.controls_issue("sample/repo")
                self.assertEqual(result.exception.items, {"controls"})
            self.assertEqual(retro.controls_issue("sample/repo"), 42)
            self.assertEqual(verify.call_args.kwargs, {"number": 42})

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

    def test_missed_monday_tick_catches_up_without_daily_job_and_publishes_once(self):
        comments, issues = [], []
        number = 42
        repo = "sample/repo"
        marker, _, _ = retro.ledger([], SUNDAY)
        comments.append({"id": 2, "body": marker + "\ninvalid", "user": {"id": 7}})

        def api(path, **kwargs):
            if "&creator=" in path:
                return [issue(number) | {"title": retro.factory_status.TITLE, "body": retro.factory_status.MARKER + "\n"}]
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
                next(c for c in comments if str(c["id"]) == path.rsplit("/", 1)[-1])["body"] = data["body"]
            else:
                comments.append({"id": len(comments) + 10, "user": {"id": retro.BOT_ID}, "body": data["body"]})
                return json.dumps(comments[-1])

        with patch.dict("os.environ", GH_REPO=repo, FACTORY_CONTROLS_ISSUE="",
                        ASSIGNMENT_EXPIRY="2027-01-11"), \
                patch.object(retro, "datetime", wraps=datetime) as clock, \
                patch.object(retro.dashboard, "published_status", return_value={}), \
                patch.object(retro, "collect", return_value=ROW) as collect, \
                patch.object(retro.queue_metrics, "collect", return_value={"rechecks_per_merge": None}) as queue, \
                patch.object(guardrail_report, "merged_changes", return_value=[(22, "workflow configuration")]), \
                patch.object(retro, "api", side_effect=api), \
                patch.object(retro, "weekly_stalls", return_value={23}), \
                patch.object(retro, "write_json", side_effect=write) as writes:
            clock.now.return_value = NOW - timedelta(seconds=1)
            retro.main()
            writes.assert_not_called()
            collect.assert_not_called()
            clock.now.return_value = NOW + retro.DAY
            retro.main()
            writes.reset_mock()
            clock.now.return_value += timedelta(minutes=1)
            retro.main()
            writes.assert_not_called()
            self.assertEqual([call.args[1] for call in collect.call_args_list],
                             [SUNDAY - i * retro.DAY for i in range(7)])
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
        self.assertIn("Last week's guardrail changes:\n- #22: workflow configuration", digest)
        self.assertIn("Human factory dispatches, 2027-01-01 through 2027-01-03 (UTC): 12.", digest)
        self.assertIn("- [ ] Check agent docs for `caveman` full style.", digest)
        self.assertIn("Built / In progress / Next list against merged work and open issues", digest)
        self.assertIn("batch any updates in one PR. Use `humanizer`.", digest)
        self.assertNotIn("@", digest)

    def test_tick_uses_wall_clock_not_caller_payload_and_only_checks_weekly_due(self):
        controls = issue(42)
        published = {"user": {"id": retro.BOT_ID}, "body": "<!-- factory-digest:v1 2026-W53 -->\nDone"}
        with patch.dict("os.environ", GH_REPO="sample/repo", FACTORY_CONTROLS_ISSUE="42"), \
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

    def test_optional_timeout_and_permanent_queue_error_do_not_hide_verified_digest(self):
        comments = []
        def collect(repo, day, *, require_pages):
            self.assertTrue(require_pages)
            self.assertIn("Stopped after two red CI rounds: #23.", comments[0]["body"])
            if day == SUNDAY - retro.DAY:
                raise RuntimeError("unavailable")
            return ROW

        def save(repo, number, existing, body):
            if existing:
                existing["body"] = body
            else:
                comments.append({"id": len(comments) + 1, "body": body, "user": {"id": retro.BOT_ID}})
                return json.dumps(comments[-1])

        with patch.dict("os.environ", GH_REPO="sample/repo",
                        FACTORY_CONTROLS_ISSUE="42", ASSIGNMENT_EXPIRY="2027-01-11"), \
                patch.object(retro, "datetime", wraps=datetime) as clock, \
                patch.object(retro, "monotonic", side_effect=[0, 0, 1, 300]), \
                patch.object(retro, "api", side_effect=[issue(42), comments, issue(42), comments]), \
                patch.object(retro, "collect", side_effect=collect) as reads, \
                patch.object(retro, "save_comment", side_effect=save), \
                patch.object(retro.queue_metrics, "collect", side_effect=retro.IncompleteSweep({"123"})) as queue, \
                patch.object(retro, "guardrail_reviews", return_value="Last week's guardrail changes:\n- #22: guardrail tests"), \
                patch.object(retro, "weekly_stalls", return_value={23}), \
                patch.object(retro, "publish_proposals", return_value=[]) as proposals:
            clock.now.return_value = NOW
            retro.main()
            retro.main()
            self.assertEqual(reads.call_count, 2)
            self.assertEqual(retro.ledger(comments, SUNDAY)[2], {str(SUNDAY): ROW})
            self.assertEqual(len(comments), 2)
            proposals.assert_not_called()
            queue.assert_called_once()
            self.assertIn("- #22: guardrail tests", comments[0]["body"])
            self.assertIn("Queue metrics: unknown", comments[0]["body"])
            self.assertIn("(UTC): unknown", comments[0]["body"])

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
        repository = {"full_name": repo, "id": 5}
        pull = {"number": 23, "state": "open", "user": {"id": 198982749}, "labels": [],
                "head": {"sha": head, "ref": "fix/example", "repo": repository},
                "base": {"ref": "main", "repo": repository}}
        run = {"id": 100, "event": "pull_request", "path": ".github/workflows/ci.yml",
               "conclusion": "failure", "status": "completed", "head_repository": repository,
               "head_sha": head, "head_branch": "fix/example", "pull_requests": [pull]}
        comments, labels = [], []

        def request(method, path, payload=None):
            if method == "GET":
                if path.startswith("actions/runs?"):
                    return {"workflow_runs": [run | {"run_attempt": 2}]}
                if path == "actions/runs/100/attempts/1":
                    return run | {"run_attempt": 1}
                return pull if path == "pulls/23" else comments.copy()
            if path.endswith("/labels"):
                labels.extend(payload["labels"])
            else:
                comments.append(payload | {"user": {"id": retro.BOT_ID}, "created_at": start.isoformat(),
                                           "updated_at": start.isoformat(),
                                           "issue_url": f"https://api.github.com/repos/{repo}/issues/23"})

        for _ in range(2):
            guardrail_report.reconcile_red(request, pull, repo, ())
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
                patch.object(retro, "datetime", wraps=datetime) as clock, \
                patch.object(retro, "api", return_value=controls) as reads, patch.object(retro, "collect") as collect, \
                patch.object(retro, "write_json") as write:
            clock.now.return_value = NOW
            retro.main()
            reads.assert_called_once_with("repos/sample/repo/issues/42")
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
            records = retro.record_metrics("sample/repo", 42, [comment], [SUNDAY])
        self.assertEqual(records[str(SUNDAY)], legacy | {"human_dispatches": 2})

    def test_digest_requires_all_three_complete_days_for_zero(self):
        records = {day: {"human_dispatches": 0} for day in DAYS}
        self.assertTrue(retro.dispatch_summary(records, SUNDAY).endswith("(UTC): 0."))
        for missing in ({}, {"human_dispatches": None}):
            records[str(SUNDAY - retro.DAY)] = missing
            self.assertIn("unknown (incomplete evidence)", retro.dispatch_summary(records, SUNDAY))


if __name__ == "__main__":
    unittest.main()
