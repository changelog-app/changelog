"""Offline screenshot data: python3 tests/test_dashboard.py --snapshot > site/data.json"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest.mock import patch

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from scripts.factory import dashboard as board
from tests.factory_fixtures import REPO


NOW = board.timestamp("2026-12-10T12:00:00Z")
TODAY = board.iso(NOW)
OWNER = {"__typename": "User", "login": "fixture-owner"}
OUTSIDER = {"__typename": "User", "login": "fixture-outsider"}
WRITER = {"__typename": "Bot", "login": "fixture-writer", "databaseId": 41898282}
ROOT = Path(__file__).resolve().parents[1]


def page(nodes, after=None):
    return {"nodes": nodes, "pageInfo": {"hasNextPage": after is not None, "endCursor": after}}


def item(number, title, labels=(), **extra):
    return {
        "id": f"item{number}", "number": number, "title": title, "updatedAt": TODAY,
        "createdAt": "2026-12-01T10:00:00Z", "activity": page([]),
        "author": OWNER, "editor": None, "lastEditedAt": None, "renames": page([]),
        "assignees": {"totalCount": 0}, "labels": page([{"name": name} for name in labels]),
    } | extra


def run(name, conclusion="SUCCESS", *, event="pull_request", sequence=1):
    return {"name": name, "status": "COMPLETED" if conclusion else "QUEUED",
            "startedAt": TODAY if conclusion else None,
            "completedAt": TODAY if conclusion else None,
            "conclusion": conclusion, "checkSuite": {"workflowRun": {"event": event, "runNumber": sequence}}}


def pr(number, title, runs=(), **extra):
    rollup = {"id": f"rollup{number}", "contexts": page(runs)}
    return item(number, title, mergedAt=None, headRepository={"nameWithOwner": REPO},
                closingIssuesReferences=page([]),
                commits={"nodes": [{"commit": {"statusCheckRollup": rollup}}]},
                isDraft=False, autoMergeRequest=None) | extra


def fixture():
    green = [run(name) for name in board.CHECKS]
    return (
        [item(101, "Collect weekly highlights"), item(102, "Plan the offline reading view", ["plan:posted"]),
         item(103, "Choose a reminder schedule", ["needs:decision", "plan:posted"], assignees={"totalCount": 1})],
        [pr(104, "Add a reading progress indicator", isDraft=True),
         pr(105, "Keep filters when changing tabs", [run("ci-core"), run("ci-ios", None)]),
         pr(106, "Show a compact release summary", green, autoMergeRequest={"enabledAt": TODAY}),
         pr(108, "Fix the empty collection view", [run("ci-core", "FAILURE")])],
        [pr(107, "Add café tags to sample entries", green, mergedAt=TODAY)],
    )


def status_item(n=109, **extra):
    body = board.factory_status.render(
        REPO, {102: ("Issue", None, "plan"), 104: ("PR", "a" * 40, "draft")},
        {}, TODAY, True, 0, 2, 1, {"assign": {"outputs": {"skipped": "102"}}}, run_id="123",
        daily=[("Guardrail change", "Merged #99: guardrail tests", "pull/99")],
    )
    return item(n, board.factory_status.TITLE, state="OPEN", author=WRITER, body=body) | extra


def collect(groups=None, dispatches=2, live=None):
    issues, pulls, merged = fixture() if groups is None else groups

    def respond(query, variables):
        assert f"{variables['owner']}/{variables['name']}" == REPO
        repository = {"visibility": "PUBLIC"}
        if "items:" in query:
            nodes = issues if "items: issues" in query else merged if "states: MERGED" in query else pulls
            repository["items"] = page(nodes)
            assert "body" not in query
        elif "issue(number:" in query:
            repository["issue"] = next(i for i in (issues if live is None else live)
                                       if i["number"] == variables["number"])
        return {"repository": repository}

    with patch.object(board, "graphql", side_effect=respond), \
            patch.object(board, "recent_human_dispatches", return_value=dispatches) as metric:
        result = board.snapshot(REPO, [OWNER["login"]], NOW)
        metric.assert_called_once_with(REPO, NOW)
        return result


class DashboardTests(unittest.TestCase):
    def test_synthetic_snapshot_stages_schema_and_missing_checks(self):
        result = collect()
        self.assertEqual(set(result), {"repository", "updatedAt", "cards", "humanDispatches72h", "factoryStatus"})
        self.assertIsNone(result["factoryStatus"])
        self.assertEqual(result["repository"], REPO)
        self.assertEqual(result["humanDispatches72h"], 2)
        self.assertEqual(result["updatedAt"], TODAY)
        cards = {card["number"]: card for card in result["cards"]}
        self.assertEqual({n: c["stage"] for n, c in cards.items()},
                         dict(zip(range(101, 109), ["idea", "planning", "owner", "building", "ci",
                                                    "merging", "shipped", "ci"])))
        for card in cards.values():
            self.assertEqual(set(card), {"kind", "number", "stage", "checks", "updatedAt", "title",
                                         "milestones", "closes"})
            self.assertEqual(set(card["checks"]), set(board.CHECKS))
        self.assertEqual(cards[102]["checks"]["ci-ios"], "not-applicable")
        self.assertEqual(cards[105]["checks"]["ci-ios"], "pending")
        self.assertEqual(cards[108]["checks"], {"ci-core": "failing", "ci-ios": "unknown"})
        self.assertNotIn(OWNER["login"], json.dumps(result))

    def test_publishes_only_parsed_rows_from_trusted_status(self):
        source = status_item(editor=WRITER, lastEditedAt=TODAY)
        groups = ([item(1, "Normal issue"), source], [], [])
        result = collect(groups)
        self.assertEqual(result["factoryStatus"], board.factory_status.parse(source["body"], REPO))
        self.assertEqual([c["number"] for c in result["cards"]], [1])
        self.assertNotIn(board.factory_status.MARKER, json.dumps(result))
        for overrides in ({"author": OWNER}, {"author": WRITER | {"__typename": "User"}},
                          {"author": WRITER | {"databaseId": 1}}, {"editor": OUTSIDER},
                          {"editor": None}, {"renames": page([{"actor": OWNER}])},
                          {"title": "factory status"}, {"state": "CLOSED"},
                          {"body": "\n" + source["body"]}, {"body": source["body"] + "\nPrivate text"}):
            with self.subTest(fields=list(overrides)):
                self.assertIsNone(collect(groups, live=[source | overrides])["factoryStatus"])
        self.assertIsNone(collect(([source, status_item(110)], [], []))["factoryStatus"])
        # A nonwriter's lookalike is never queried for a body.
        self.assertIsNone(collect(([source | {"author": OWNER}], [], []), live=[])["factoryStatus"])

    @unittest.skipUnless(shutil.which("google-chrome") or shutil.which("chromium"), "Chrome not installed")
    def test_browser_renders_header_and_linked_rows(self):
        snapshot = collect(([status_item()], [], []))
        files = {f"/{p.name}": p.read_bytes() for p in (ROOT / "dashboard").iterdir() if p.is_file()}
        files["/data.json"] = json.dumps(snapshot).encode()

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                if self.path not in files:
                    self.send_error(404)
                    return
                self.send_response(200)
                mime = {".js": "text/javascript", ".css": "text/css", ".json": "application/json"}
                self.send_header("Content-Type", mime.get(Path(self.path).suffix, "text/html") + "; charset=utf-8")
                self.end_headers()
                self.wfile.write(files[self.path])

            def log_message(self, *_):
                pass

        with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server, tempfile.TemporaryDirectory(dir=ROOT) as profile:
            thread = threading.Thread(target=server.serve_forever)
            thread.start()
            try:
                chrome = shutil.which("google-chrome") or shutil.which("chromium")
                cmd = [chrome, "--headless", "--no-sandbox", "--disable-background-networking", "--disable-dev-shm-usage",
                       f"--user-data-dir={profile}", "--dump-dom", "--virtual-time-budget=2000",
                       f"http://127.0.0.1:{server.server_port}/index.html"]
                def render():
                    return subprocess.run(cmd, check=True, capture_output=True, timeout=30, text=True,
                                          env=os.environ | {"TMPDIR": profile}).stdout
                html = render()
                self.assertIn(f"Last successful sweep: {TODAY} · API budget remaining: 0 · Slots used: 2/1", html)
                self.assertIn(f'href="https://github.com/{REPO}/actions/runs/123"', html)
                self.assertIn(f'href="https://github.com/{REPO}/pull/99">Guardrail change: Merged #99: guardrail tests', html)
                for row in snapshot["factoryStatus"]["rows"]:
                    self.assertIn(f">{row['kind']} #{row['number']}</a>", html)
                    self.assertIn(f'href="{row["evidence"]}" id="status-{row["number"]}-evidence"', html)
                    for field in ("state", "reason", "since", "waiting", "action", "retries"):
                        self.assertIn(f"<td>{row[field]}</td>", html)
                self.assertIn("a" * 40, html)
                snapshot["factoryStatus"]["rows"][0]["evidence"] = "https://example.invalid/"
                files["/data.json"] = json.dumps(snapshot).encode()
                rejected = render()
                self.assertIn("Could not load the board.", rejected)
                self.assertNotIn("https://example.invalid/", rejected)
            finally:
                server.shutdown()
                thread.join()

    def test_timeline_publishes_only_recognized_events_in_time_order(self):
        labels = ["plan:posted", "needs:decision", "decision:made", "arbitrary-label", "plan:posted"]
        issue = item(1, "Example idea", activity=page([
            {"__typename": "LabeledEvent", "label": {"name": label},
             "createdAt": f"2026-12-01T{hour:02}:00:00Z", "actor": OUTSIDER}
            for hour, label in reversed(list(enumerate(labels, 11)))
        ]))
        card, = collect(([issue], [], []))["cards"]
        self.assertEqual(card["milestones"], [
            {"kind": kind, "at": f"2026-12-01T{hour:02}:00:00Z"}
            for kind, hour in [("opened", 10), ("plan", 11), ("decision-needed", 12),
                               ("decision-made", 13), ("plan", 15)]
        ])
        self.assertNotIn("arbitrary-label", json.dumps(card))
        self.assertNotIn(OUTSIDER["login"], json.dumps(card))

    def test_pr_timeline_uses_selected_check_attempt_and_local_issue_references(self):
        passing = run("ci-core") | {"completedAt": "2026-12-10T11:00:00Z"}
        pending = run("ci-ios", None, sequence=2) | {"startedAt": None}
        pull = pr(7, "Example feature", [passing, run("ci-ios"), pending], mergedAt=TODAY,
                  closingIssuesReferences=page([
                      {"number": 2, "repository": {"nameWithOwner": REPO}},
                      {"number": 3, "repository": {"nameWithOwner": "example/elsewhere"}},
                  ]))
        card, = collect(([], [], [pull]))["cards"]
        self.assertEqual(card["closes"], [2])
        self.assertEqual(card["checks"]["ci-ios"], "pending")
        self.assertEqual(card["milestones"][1:], [
            {"kind": "ci-core", "at": passing["completedAt"]},
            {"kind": "merged", "at": TODAY},
        ])

    def test_invalid_repo_refused_before_lookup(self):
        with patch.object(board, "graphql") as api:
            for repo in ("example/..", "https://example/repo", "example/repo?x", "example/repo\n"):
                with self.subTest(repo=repo), self.assertRaises(ValueError):
                    board.snapshot(repo, [OWNER["login"]], NOW)
            api.assert_not_called()

    def test_incomplete_dispatch_evidence_preserves_board(self):
        result = collect(dispatches=None)
        self.assertTrue(result["cards"])
        self.assertIsNone(result["humanDispatches72h"])

    def test_admission_precedes_text_publication(self):
        bot = {"__typename": "Bot", "login": "fixture-bot", "databaseId": 198982749}
        issues = [
            item(1, "Bot submission", author=bot), item(2, "Untrusted", author=OUTSIDER),
            item(3, "Untrusted edit", editor=OUTSIDER, lastEditedAt=TODAY),
            item(4, "Unknown editor", lastEditedAt=TODAY),
            item(5, "Outsider title change", renames=page([{"actor": OUTSIDER}])),
            item(6, "Spoofed bot", author=bot | {"__typename": "User"}),
        ]
        pulls = [pr(7, "Fork", headRepository={"nameWithOwner": "example/fork"}),
                 pr(8, "Missing source", headRepository=None), pr(9, "Outside author", author=OUTSIDER)]
        self.assertEqual([c["number"] for c in collect((issues, pulls, []))["cards"]], [1])

    def test_state_conflicts_and_current_check_attempt(self):
        checks = [run("ci-core", "FAILURE", sequence=3), run("ci-core", sequence=2),
                  run("ci-core", event="push", sequence=4), run("ci-ios", "SKIPPED")]
        pulls = [pr(1, "Armed before CI", checks, autoMergeRequest={"enabledAt": TODAY}),
                 pr(2, "Decision on draft", isDraft=True, labels=page([{"name": "needs:decision"}]))]
        issues = [item(3, "Deferred", ["plan:posted", "factory:parked"], assignees={"totalCount": 1}),
                  item(4, "Working on idea", assignees={"totalCount": 1}),
                  item(5, "Halted", ["factory:halt", "factory:parked"], assignees={"totalCount": 1})]
        cards = {c["number"]: c for c in collect((issues, pulls, []))["cards"]}
        self.assertEqual({n: c["stage"] for n, c in cards.items()},
                         {1: "ci", 2: "owner", 3: "idea", 4: "building", 5: "owner"})
        self.assertEqual(cards[1]["checks"], {"ci-ios": "skipped", "ci-core": "failing"})

    def test_shipping_window_uses_merge_time_not_edit_time(self):
        old = "2026-12-03T11:59:59Z"
        merged = [pr(1, "Old but recently edited", mergedAt=old),
                  pr(2, "On boundary", mergedAt="2026-12-03T12:00:00Z",
                     labels=page([{"name": "needs:decision"}])),
                  pr(3, "Old tail", mergedAt=old, updatedAt=old)]
        cards = collect(([], [], merged))["cards"]
        self.assertEqual([(c["number"], c["stage"]) for c in cards], [(2, "shipped")])

    def test_private_repository_refused_before_title_query(self):
        with patch.object(board, "graphql", return_value={"repository": {"visibility": "PRIVATE"}}) as api:
            with self.assertRaises(ValueError):
                board.snapshot(REPO, ["fixture-owner"], NOW)
            self.assertEqual(api.call_count, 1)
            self.assertNotIn("title", api.call_args.args[0])

    def test_paginates_lists_labels_and_head_check_contexts(self):
        pull = pr(7, "Paginated")
        pull["labels"] = page([], "label2")
        pull["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["contexts"] = page([], "check2")
        repo = board.Repository(REPO)
        with patch.object(board, "graphql", side_effect=[
            {"repository": {"visibility": "PUBLIC", "items": page([], "pull2")}},
            {"repository": {"visibility": "PUBLIC", "items": page([pull])}},
            {"node": {"labels": page([{"name": "needs:decision"}])}},
            {"node": {"contexts": page([run("ci-ios", "CANCELLED")])}},
        ]) as api:
            self.assertEqual(list(repo.listing("pullRequests", "states: OPEN", board.PR)), [pull])
            self.assertEqual(list(repo.children(pull, "PullRequest", "labels", board.LABELS)), [{"name": "needs:decision"}])
            self.assertEqual(board.pr_checks(repo, pull),
                             ({"ci-core": "unknown", "ci-ios": "cancelled"}, {"ci-ios": TODAY}))
            self.assertEqual([call.args[1]["cursor"] for call in api.call_args_list], [None, "pull2", "label2", "check2"])


if __name__ == "__main__":
    if sys.argv[1:] == ["--snapshot"]:
        issues, pulls, merged = fixture()
        print(json.dumps(collect((issues + [status_item()], pulls, merged)), ensure_ascii=False))
    else:
        unittest.main()
