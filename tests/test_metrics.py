from datetime import date, datetime, timezone
import json
import unittest
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

from scripts.factory import metrics


DAY = date(2026, 12, 10)
REPO = "example/project"


def run(number, workflow, event="push", branch="work", sha="a" * 40, conclusion="success"):
    return {"id": number, "path": metrics.WORKFLOWS + workflow, "event": event,
            "head_branch": branch, "head_sha": sha, "conclusion": conclusion}


def job(number, name, label, wait=1, **overrides):
    return {"id": number, "name": name, "labels": [label], "status": "completed", "conclusion": "success",
            "created_at": "2026-12-10T00:00:00Z", "started_at": f"2026-12-10T00:{wait:02}:00Z",
            "completed_at": f"2026-12-10T00:{wait+2:02}:30Z"} | overrides


class MetricsTests(unittest.TestCase):
    def collect(self, runs, jobs):
        requested = []

        def gh(command, endpoint, option, projection):
            self.assertEqual((command, option), ("api", "--jq"))
            url = urlsplit(endpoint)
            query = parse_qs(url.query)
            self.assertEqual(query["per_page"], ["100"])
            if url.path.endswith("/jobs"):
                self.assertEqual(query["filter"], ["all"])
                number = int(url.path.split("/")[-2])
                requested.append(number)
                rows = jobs[number]
                if rows is None:
                    raise RuntimeError("unavailable")
            else:
                self.assertEqual(query["created"], ["2026-12-10T00:00:00Z..2026-12-10T23:59:59Z"])
                rows = runs
            start = (int(query["page"][0]) - 1) * 100
            return json.dumps({"total_count": len(rows), "rows": rows[start:start + 100]})

        with patch.object(metrics.watchdog, "run", side_effect=gh):
            return metrics.collect(REPO, DAY), requested

    def test_scopes_and_deduplicates_heads(self):
        runs = [
            run(1, "ci.yml", "pull_request"), run(2, "ci-ios.yml"), run(3, "other.yml"),
            run(4, "factory-planner.lock.yml", event="issues", sha="b"*40),
            run(5, "ci-ios.yml", branch="main", sha="c"*40),
            run(6, "ci.yml", branch="main", sha="c"*40, conclusion="failure"),
            run(7, "factory-auto-merge.yml", branch="main", sha="c"*40, conclusion="startup_failure"),
            run(8, "ci.yml", "pull_request", sha="d"*40),
        ]
        jobs = {1: [job(10, "ci-core", "ubuntu-24.04", conclusion="failure")],
                2: [job(20, "ci-ios", "xcode-27", wait=8, conclusion="failure")],
                3: [job(30, "ci-ios", "ubuntu-24.04", conclusion="failure")],
                4: [job(40, "activation", "ubuntu-slim")],
                5: [job(50, "ci-ios", "macos-26", wait=2)],
                8: [job(80, "ci-preflight", "ubuntu-24.04", conclusion="failure")]}
        result, requested = self.collect(runs, jobs)
        self.assertEqual(result, {"startup_failures": 1, "red_main": 1, "red_rounds": 1,
                                  "linux_actions_min": 10, "macos_actions_min": 2.5,
                                  "macos_queue_wait_min": 5, "human_dispatches": 0})
        self.assertCountEqual(requested, jobs)

    def test_counts_only_original_factory_dispatch_by_user(self):
        manual = run(1, "factory-watchdog.yml", "workflow_dispatch", conclusion="failure")
        human = {"id": 51, "type": "User"}
        actions = {"id": metrics.watchdog.BOT_ID, "type": "Bot"}
        rows = [manual | {"actor": human, "triggering_actor": actions},
                manual | {"id": 2, "actor": actions, "triggering_actor": human},
                run(3, "release.yml", "workflow_dispatch"), run(4, "factory-watchdog.yml", "schedule")]
        result, _ = self.collect(rows, {})
        self.assertEqual(result["human_dispatches"], 1)
        for actor in (None, {}, {"type": "User"}, {"id": 52, "type": "Bot"}, {"id": 53, "type": "App"}):
            with self.subTest(actor=actor):
                result, _ = self.collect(rows + [manual | {"id": 5, "actor": actor}], {})
                self.assertIsNone(result["human_dispatches"])

    def test_dashboard_window_includes_only_preceding_72_hours(self):
        end = datetime(2026, 12, 10, 12, 30, 45, 600, timezone.utc)
        with patch.object(metrics, "_page", side_effect=[(0, []), (1, []), RuntimeError()]) as page:
            self.assertEqual(metrics.recent_human_dispatches(REPO, end), 0)
            self.assertIsNone(metrics.recent_human_dispatches(REPO, end))
            self.assertIsNone(metrics.recent_human_dispatches(REPO, end))
        query = parse_qs(urlsplit(page.call_args.args[0]).query)
        self.assertEqual(query, {"created": ["2026-12-07T12:30:45Z..2026-12-10T12:30:44Z"],
                                 "event": ["workflow_dispatch"]})

    def test_missing_data_does_not_become_zero(self):
        runs = [run(1, "ci-ios.yml", "pull_request"), run(2, "ci-ios.yml")]
        jobs = {1: [job(1, "ci-ios", "xcode-27", created_at=None, completed_at=None)],
                2: [job(2, "ci-ios", "xcode-27")]}
        result, _ = self.collect(runs, jobs)
        self.assertIsNone(result["macos_queue_wait_min"])
        self.assertIsNone(result["macos_actions_min"])
        self.assertIsNone(result["red_main"])
        self.assertEqual(result["linux_actions_min"], 0)
        result, _ = self.collect(runs, jobs | {1: None})
        self.assertIsNone(result["red_rounds"])
        self.assertEqual(result["startup_failures"], 0)

    def test_later_pages_contribute(self):
        runs = [run(i, "factory-watchdog.yml", branch="main", sha="b"*40) for i in range(1, 101)]
        runs.append(run(101, "ci.yml", "pull_request"))
        jobs = [job(i, "other", "ubuntu-24.04") for i in range(1, 101)]
        jobs.append(job(101, "ci-core", "ubuntu-24.04", conclusion="failure"))
        result, requested = self.collect(runs, {101: jobs})
        self.assertEqual(result["red_rounds"], 1)
        self.assertEqual(result["linux_actions_min"], 252.5)
        self.assertEqual(requested, [101, 101])

    def test_capped_day_splits_without_boundary_overlap(self):
        first = [run(i, "ci.yml", branch="main") for i in range(1, 501)]
        last = [run(i, "factory-assign.yml", branch="main") for i in range(501, 1001)]
        last[-1]["conclusion"] = "startup_failure"
        pages = [(1000, last[-100:])] + [(500, half[i:i+100]) for half in (first, last) for i in range(0, 500, 100)]
        with patch.object(metrics, "_page", side_effect=pages) as fetch:
            result = metrics.collect(REPO, DAY)
        windows = [parse_qs(urlsplit(call.args[0]).query)["created"][0] for call in fetch.call_args_list]
        self.assertEqual(windows[1:], ["2026-12-10T00:00:00Z..2026-12-10T11:59:59Z"] * 5 +
                                      ["2026-12-10T12:00:00Z..2026-12-10T23:59:59Z"] * 5)
        self.assertEqual((result["startup_failures"], result["red_main"]), (1, None))
        # Same total after splitting, but a dispatch seen on the first page disappeared.
        missing = last[-99:] + [run(1001, "factory-watchdog.yml", "workflow_dispatch")]
        children = [(500, half[i:i+100]) for half in (first, last) for i in range(0, 500, 100)]
        with patch.object(metrics, "_page", side_effect=[(1000, missing), *children]):
            self.assertIsNone(metrics.collect(REPO, DAY)["human_dispatches"])

    def test_red_main_requires_both_paths_for_every_observed_push_sha(self):
        runs = [run(1, "ci.yml", branch="main"), run(2, "ci-ios.yml", branch="main")]
        jobs = {2: [job(2, "ci-ios", "macos-26")]}
        result, _ = self.collect(runs, jobs)
        self.assertEqual(result["red_main"], 0)
        for path in ("ci.yml", "release.yml"):
            with self.subTest(path=path):
                result, _ = self.collect(runs + [run(3, path, branch="main", sha="b"*40)], jobs)
                self.assertIsNone(result["red_main"])

    def test_incomplete_listing_never_publishes_partial_totals(self):
        for pages in ([(2, [run(1, "ci.yml")])], [(1000, []), (0, []), (0, [])]):
            with self.subTest(pages=pages), patch.object(metrics, "_page", side_effect=pages):
                result = metrics.collect(REPO, DAY)
                self.assertTrue(all(value is None for value in result.values()))
            with self.subTest(pages=pages), patch.object(metrics, "_page", side_effect=pages):
                with self.assertRaises(ValueError):
                    metrics.collect(REPO, DAY, require_pages=True)

    def test_scheduled_managed_jobs_contribute_queue_only(self):
        runs = [run(1, "copilot-setup-steps.yml"), run(2, "ci-ios.yml"),
                run(3, "", event="schedule") | {"path": "dynamic/github-code-scanning/codeql"}]
        jobs = {2: [job(2, "ci-ios", "xcode-27", wait=2)],
                3: [job(3, "analyze", "macos-26", wait=8), job(4, "build", "windows-latest")]}
        result, requested = self.collect(runs, jobs)
        self.assertCountEqual(requested, (2, 3))
        self.assertEqual(result["macos_queue_wait_min"], 5)
        self.assertEqual(result["macos_actions_min"], 0)
        for missing in (None, [job(3, "analyze", "unclassified")]):
            with self.subTest(missing=missing):
                result, _ = self.collect(runs, jobs | {3: missing})
                self.assertIsNone(result["macos_queue_wait_min"])
                self.assertEqual(result["macos_actions_min"], 0)

    def test_unfinished_required_run_is_unknown_unless_head_already_failed(self):
        runs = [run(1, "ci-ios.yml", "pull_request", conclusion=None)]
        result, _ = self.collect(runs, {1: []})
        self.assertIsNone(result["red_rounds"])
        runs.append(run(2, "ci.yml"))
        result, _ = self.collect(runs, {1: [], 2: [job(2, "ci-core", "ubuntu-24.04", conclusion="failure")]})
        self.assertEqual(result["red_rounds"], 1)

    def test_unfinished_runs_never_publish_partial_platform_minutes(self):
        cases = [
            ("ci-ios.yml", "pull_request", [], (0, None)),
            ("factory-planner.lock.yml", "issues", [job(1, "activation", "ubuntu-slim")], (None, 0)),
            ("mixed.yml", "pull_request", [job(1, "build", "ubuntu-24.04")], (None, None)),
        ]
        for path, event, jobs, expected in cases:
            with self.subTest(path=path):
                result, _ = self.collect([run(1, path, event, conclusion=None)], {1: jobs})
                self.assertEqual((result["linux_actions_min"], result["macos_actions_min"]), expected)
