import os
import unittest
from datetime import datetime, timedelta, timezone
from unittest.mock import patch

from scripts.factory import guardrail_report, retro, watchdog
from tests.factory_fixtures import REPO
from tests.test_assignment_isolation import WORKFLOWS, load_workflow

NO_BUILDS = {"workflow_runs": []}


class ReportTests(unittest.TestCase):
    def test_only_source_bound_stalls_in_completed_week_and_no_duplicate_digest(self):
        now = datetime(2026, 12, 14, tzinfo=timezone.utc)
        base = f"https://api.github.com/repos/{REPO}/issues/"
        comments, calls = [], []
        def stall(n, stamp, mention=""):
            return dict(body=guardrail_report.STALL + f"\n{mention}#{n} stopped after two red CI rounds. Please review the failed checks.",
                        user={"id": retro.BOT_ID}, issue_url=base + str(n), created_at=stamp, updated_at=stamp)
        notice = stall(23, "2026-12-10T10:00:00Z")
        def get(path, **kwargs):
            if path == f"repos/{REPO}/issues?state=closed&labels=shelved&per_page=100":
                return [{"number": 41}, {"number": 42}, {"number": 43, "pull_request": {}}]
            if "/issues/comments?" in path:
                return [notice, notice, notice | {"issue_url": base + "24"}, notice | {"user": {"id": 12}},
                        stall(26, "2026-12-14T01:00:00Z"), stall(29, "2026-12-09T00:00:00Z", "@fixture "), stall(27, "2026-12-07T00:00:00Z") | {"updated_at": "edited"},
                        stall(28, "2026-12-10T00:00:00Z") | {"issue_url": "https://api.github.com/repos/other/repo/issues/28"}]
            return comments
        def post(path, method, data):
            calls.append(data["body"])
            comments.append(data | {"user": {"id": retro.BOT_ID}, "issue_url": base + "147"})
        with patch.dict(os.environ, ASSIGNMENT_EXPIRY="2027-01-11"), patch.object(retro, "api", side_effect=get), \
                patch.object(retro, "issue", return_value=None) as live, \
                patch.object(guardrail_report, "merged_changes", return_value=[]), patch.object(retro, "write_json", side_effect=post):
            retro.digest(REPO, 147, now)
            self.assertEqual(calls, [])
            live.return_value = {"number": 147}
            for _ in range(2):
                retro.digest(REPO, 147, now)
        self.assertEqual(len(calls), 1)
        # Old notices (with @mention) still count after the no-ping change.
        self.assertIn("Stopped after two red CI rounds: #23, #29.", calls[0])
        self.assertIn("factory-digest:v1 2026-W50", calls[0])
        self.assertIn("Shelved ideas: 2. Reopening one revives it.", calls[0])  # Owner 2026-12-22: a count, no ping.

    def test_report_writes_no_status_and_digests_to_the_bot_log(self):
        # Owner 2026-12-22: #147 Factory status retired; stalls on their items, the digest on the #84 bot log.
        now = datetime(2026, 12, 14, tzinfo=timezone.utc)
        stamp = "2026-12-13T04:05:06Z"
        def item(n, *labels, **extra):
            return {"number": n, "labels": [{"name": l} for l in labels], "assignees": [], "updated_at": stamp,
                    "user": {"id": 29, "login": "fixture"}, "title": "Never copy raw issue text"} | extra
        pull = {"head": {"sha": "a" * 40, "repo": {"full_name": REPO}}, "base": {"sha": "b" * 40}}
        issues = [item(2, "plan:posted"), item(30, "factory:plan-failed"), item(3, "needs:decision", "factory:parked")]
        pulls = [item(4, **pull), item(5, "factory:halt", "factory:privacy", **pull)]
        def read(path, **kwargs):
            return NO_BUILDS if "/runs?" in path else issues if "/issues?" in path else [] if "/pulls?state=closed" in path else pulls
        def run(target=""):
            with patch.dict(os.environ, FACTORY_ALLOWED_AUTHORS='["fixture"]', FACTORY_CONTROLS_ISSUE=target), \
                    patch.object(retro, "api", side_effect=read), patch.object(retro, "write_json") as post, \
                    patch.object(retro.health_cards, "publish") as cards, patch.object(retro, "digest") as digest, \
                    patch.object(retro, "expiry_ask") as ask:
                retro.report(REPO, now)
            post.assert_not_called()
            ask.assert_called_once_with(REPO, now)
            return cards.call_args.args[1], digest.call_args.args[1]
        self.assertEqual(run(), ([(retro.timestamp(stamp), 2, "issue"), (retro.timestamp(stamp), 4, "pull request")], 84))
        self.assertEqual(run("12")[1], 12)
        # #233 card: its PR #252 was busy until 20:41Z; an idea with an open PR is measured by the PR.
        pulls[0]["body"] = "Adds growth notes.\n\nFixes changelog-app/changelog#2"
        self.assertEqual(run()[0], [(retro.timestamp(stamp), 4, "pull request")])
        # The ruleset check moved into the digest.
        rules = [{"type": "required_status_checks", "parameters": {"required_status_checks": [{"context": "ci-core"}]}}]
        with patch.object(retro, "api", return_value=rules):
            self.assertEqual(retro.ruleset(REPO), retro.RULESET)

    def test_token_renewal_is_one_owner_ask_two_weeks_before_expiry(self):
        made, existing = [], []
        def write(path, method, data):
            made.append(data)
            existing.append({"user": {"id": retro.BOT_ID}, "body": data["body"]})
        with patch.dict(os.environ, ASSIGNMENT_EXPIRY="2027-01-11", FACTORY_OWNER_LOGIN="lead"), \
                patch.object(retro, "api", side_effect=lambda path: list(existing)), \
                patch.object(retro, "write_json", side_effect=write):
            retro.expiry_ask(REPO, datetime(2026, 12, 27, 23, tzinfo=timezone.utc))  # 15 days out: quiet.
            self.assertEqual(made, [])
            for day in (28, 29):
                retro.expiry_ask(REPO, datetime(2026, 12, day, tzinfo=timezone.utc))
        self.assertEqual(len(made), 1)
        self.assertEqual(made[0]["labels"], ["needs:decision"])
        self.assertTrue(made[0]["body"].startswith("The token the factory uses to start Mac builds and to ask Copilot for designs expires on 2027-01-11."))
        self.assertTrue(made[0]["body"].endswith("<!-- factory-token-expiry:v1:2027-01-11 -->"))

    def test_a_builder_pr_the_app_opened_gets_red_rounds_and_stall_notes_like_the_owners(self):
        pull = {"number": 4, "state": "open", "labels": [], "updated_at": "2026-12-27T04:05:06Z", "user": {"id": 368122559, "login": "app"},
                "head": {"ref": "mac-builder/3-900", "repo": {"full_name": REPO}}, "base": {"ref": "main", "repo": {"full_name": REPO}}}
        revert = pull | {"number": 5, "head": pull["head"] | {"ref": "fix/privacy-revert-1"}}
        self.assertEqual([retro.guardrail_report.eligible(p, REPO, ["kivarsha"]) for p in (pull, revert)], [True, False])
        with patch.dict(os.environ, FACTORY_ALLOWED_AUTHORS='["kivarsha"]'), patch.object(retro, "expiry_ask"), \
                patch.object(retro, "digest"), patch.object(retro.health_cards, "publish") as stalled, \
                patch.object(retro, "api", side_effect=lambda path, **_: NO_BUILDS if "/runs?" in path else
                             [pull, revert] if "/pulls?state=open" in path else []):
            retro.report(REPO, datetime(2026, 12, 28, tzinfo=timezone.utc))
        self.assertEqual([c[1] for c in stalled.call_args[0][1]], [4])

    def test_failed_stall_note_neither_holds_the_token_ask_nor_hides_its_place(self):
        # 2026-12-24 11:52Z-19:49Z: the note on stalled PR #631 got 403 (pull-requests: read) on every run. The token ask
        # came after it, and the log said only "Factory report unavailable".
        stamp, secret = "2026-12-27T04:05:06Z", "Synthetic private title"
        pull = {"number": 4, "state": "open", "labels": [], "assignees": [], "updated_at": stamp, "title": secret,
                "user": {"id": 29, "login": "fixture"}, "head": {"sha": "a" * 40, "repo": {"full_name": REPO}}}
        made = []
        def read(path, **kwargs):
            if "creator=" in path:
                return [{"user": {"id": retro.BOT_ID}, "body": m["body"]} for m in made]
            return NO_BUILDS if "/runs?" in path else pull if path.endswith("/issues/4") else [pull] if "/pulls?state=open" in path else []
        def write(path, method, data):
            if path != f"repos/{REPO}/issues":
                raise watchdog.failure(f"gh: {secret} (HTTP 403)")
            made.append(data)
        with patch.dict(os.environ, FACTORY_ALLOWED_AUTHORS='["fixture"]', FACTORY_CONTROLS_ISSUE="",
                        ASSIGNMENT_EXPIRY="2027-01-11"), \
                patch.object(retro, "api", side_effect=read), patch.object(retro.health_cards, "api", side_effect=read), \
                patch.object(retro, "write_json", side_effect=write), \
                patch.object(retro.health_cards, "write_json", side_effect=write):
            for hour in (9, 10):
                text = ""
                try:  # assertRaises would drop the traceback.
                    retro.report(REPO, datetime(2026, 12, 28, hour, tzinfo=timezone.utc))
                except watchdog.GitHubOperationError as error:
                    text = retro.failed(error)
        self.assertEqual([m["title"] for m in made], ["Renew the factory assignment token by 2027-01-11"])
        self.assertRegex(text, r'health_cards\.py", line \d+, in card\n')
        self.assertIn("\nGitHubOperationError: HTTP 403\n", text)
        self.assertNotIn(secret, text)
        # A code bug's own message can quote data: type and place only.
        try:
            retro.timestamp(secret)
        except ValueError as error:
            text = retro.failed(error)
        self.assertNotIn(secret, text)
        self.assertRegex(text, r'scripts/factory/watchdog\.py", line \d+, in timestamp\n')
        self.assertIn("\nValueError\n", text)
        report = load_workflow(WORKFLOWS / "factory-controller.yml")["jobs"]["report"]
        self.assertEqual(report["permissions"]["pull-requests"], "write")

    def test_planned_idea_behind_other_builds_is_not_a_stall(self):
        # #261, #264: planned at 16:5xZ, waiting for their turn; "No progress" cards at 00:05Z and 00:55Z.
        now, stamp = datetime(2026, 12, 14, tzinfo=timezone.utc), "2026-12-13T04:05:06Z"
        def item(n, assignees=()):
            return {"number": n, "labels": [{"name": "plan:posted"}], "assignees": list(assignees), "updated_at": stamp,
                    "user": {"id": 29, "login": "fixture"}, "title": "Synthetic idea"}
        def run(issues, closed=(), builds=(), pulls=()):
            def read(path, **kwargs):
                if "/runs?" in path:
                    return {"workflow_runs": list(builds)}
                if "/pulls?state=closed" in path:
                    return list(closed)
                return issues if "/issues?" in path else list(pulls)
            with patch.dict(os.environ, FACTORY_ALLOWED_AUTHORS='["fixture", "kivarsha"]', FACTORY_CONTROLS_ISSUE=""), \
                    patch.object(retro, "api", side_effect=read), patch.object(retro, "write_json"), \
                    patch.object(retro.health_cards, "publish") as cards, patch.object(retro, "digest"), \
                    patch.object(retro, "expiry_ask"):
                retro.report(REPO, now)
            return sorted(n for _, n, _ in cards.call_args.args[1])
        waiting = [item(2), item(3, [{"id": 29, "login": "fixture"}])]  # One of them is somebody's.
        self.assertEqual(run(waiting), [2, 3])  # Nothing is being built: waiting is a stall.
        repo = {"repo": {"full_name": REPO}}
        def pull(ref="mac-builder/9-1", **more):
            return {"number": 50, "user": {"id": 368122559, "login": "app"}, "head": repo | {"ref": ref}, "base": repo, "labels": [], "updated_at": stamp} | more
        # #282: carded 1 min after #343 merged and let the next one start; the next wake assigned it 4 min later.
        def merged(minutes, **more):
            return pull(closed_at=(now - timedelta(minutes=minutes)).strftime("%Y-%m-%dT%H:%M:%SZ"), **more)
        # Only one that still moves: not parked, stalled or untouched for a day (review of #864).
        fresh, day = ((now - timedelta(hours=h)).strftime("%Y-%m-%dT%H:%M:%SZ") for h in (5, 25))
        self.assertEqual(run(waiting, pulls=[pull(updated_at=fresh)]), [3, 50])
        for label in ("factory:parked", "factory:halt", "factory:stalled"):
            self.assertEqual(run(waiting, pulls=[pull(updated_at=fresh, labels=[{"name": label}])]), [2, 3], label)
        self.assertEqual(run(waiting, pulls=[pull(updated_at=day)]), [2, 3, 50])
        self.assertEqual(run(waiting, closed=[merged(1)]), [3])
        self.assertEqual(run(waiting, closed=[merged(1, ref="infra/x")]), [2, 3])
        self.assertEqual(run(waiting, closed=[merged(241)]), [2, 3])  # Its turn for 4 h: a real stall.
        # A Mac builds idea 3, up to 5 h, and nothing moves the issue. Once it ended without a pull request the note is right.
        build = {"id": 5, "status": "queued", "head_branch": "main", "display_title": "Mac builder pilot, idea 3, newest version"}
        self.assertEqual(run(waiting, builds=[build]), [])
        self.assertEqual(run(waiting, builds=[build | {"status": "completed"}]), [2, 3])

    def test_stall_card_skips_ideas_waiting_on_an_open_blocked_by(self):
        # #234 is blocked_by open #233 on purpose; the card hit #79 as "No progress on #234".
        from scripts.factory import health_cards
        now = datetime(2026, 12, 15, 20, tzinfo=timezone.utc)
        live = {234: {"state": "open", "updated_at": "2026-12-15T09:00:00Z", "labels": [],
                      "issue_dependencies_summary": {"blocked_by": 1, "total_blocked_by": 1}},
                240: {"state": "open", "updated_at": "2026-12-15T10:00:00Z", "labels": [],
                      "issue_dependencies_summary": {"blocked_by": 0, "total_blocked_by": 1}}}
        candidates = [(datetime(2026, 12, 15, 10, tzinfo=timezone.utc), 240, "issue"),
                      (datetime(2026, 12, 15, 9, tzinfo=timezone.utc), 234, "issue")]
        def api(path, paginate=False):
            return [] if "/comments" in path else live[int(path.rsplit("/", 1)[1])]
        with patch.object(health_cards, "api", side_effect=api), patch.object(health_cards, "card") as card:
            health_cards.publish(REPO, candidates, now)
        card.assert_called_once()
        self.assertEqual(card.call_args.args[1], "stall:240:2026-12-15T10:00:00Z")
        self.assertEqual(card.call_args.kwargs, {"on": 240})  # Owner 2026-12-22: on the item, never #147.

    def test_own_stall_note_as_last_activity_is_not_a_new_stall(self):
        # The note moves the item's updated_at; without this check it re-noted every four hours.
        from scripts.factory import health_cards
        now = datetime(2026, 12, 15, 20, tzinfo=timezone.utc)
        live = {n: {"state": "open", "updated_at": at, "labels": []}
                for n, at in ((240, "2026-12-15T10:00:30Z"), (241, "2026-12-15T11:00:00Z"))}
        notes = {240: [{"user": {"id": health_cards.BOT_ID}, "created_at": "2026-12-15T10:00:00Z",
                        "body": "No progress on this issue.\n\n<!-- factory-health:v1:stall:240:2026-12-15T06:00:00Z -->"}],
                 241: []}
        candidates = [(health_cards.timestamp(live[n]["updated_at"]), n, "issue") for n in live]
        def api(path, paginate=False):
            n = int(path.split("/issues/")[1].split("/")[0].split("?")[0])
            return notes[n] if "/comments" in path else live[n]
        with patch.object(health_cards, "api", side_effect=api), patch.object(health_cards, "card") as card:
            health_cards.publish(REPO, candidates, now)
        card.assert_called_once()
        self.assertEqual((card.call_args.args[1], card.call_args.kwargs), ("stall:241:2026-12-15T11:00:00Z", {"on": 241}))

    def test_cards_never_mention_the_owner_and_owner_asks_post_on_halted_items(self):
        # Owner 2026-12-18: "got a no progress ping - should we remove those?" Stalls go on their item, other health
        # lines on the bot log, no mention (owner 2026-12-22: #147 retired). A privacy revert pings on its PR.
        from scripts.factory import health_cards
        posts, comments, halted = [], {31: [], 84: [], 385: []}, []
        def api(path, paginate=False):
            n = int(path.split("/issues/")[1].split("/")[0].split("?")[0])
            if path.endswith(f"/issues/{n}"):
                return {"labels": [{"name": label} for label in halted]}
            return comments[n]
        def write(path, method, body):
            n = int(path.split("/issues/")[1].split("/")[0])
            posts.append((n, body["body"]))
            comments[n].append({"user": {"id": health_cards.BOT_ID}, "body": body["body"],
                                "issue_url": f"https://api.github.com/repos/{REPO}/issues/{n}"})
        with patch.object(health_cards, "api", api), patch.object(health_cards, "write_json", write):
            self.assertTrue(health_cards.card(REPO, "stall:385:t", "No progress on this pull request.", "Checked.",
                                              ["Stalled since: t"], on=385))
            self.assertFalse(health_cards.card(REPO, "stall:385:t", "No progress on this pull request.", "Checked.", on=385))
            self.assertTrue(health_cards.card(REPO, "log:x", "Bot log incident: x.", "Checked."))
            self.assertTrue(health_cards.card(REPO, "privacy:x", "privacy check failed", "Opened this PR.", on=31, owner=True))
            halted.append("factory:halt")
            self.assertFalse(health_cards.card(REPO, "log:y", "Bot log incident: y.", "Checked."))
            # The revert PR carries factory:halt on purpose; its owner card still posts.
            self.assertTrue(health_cards.card(REPO, "privacy:y", "privacy check failed", "Opened this PR.", on=31, owner=True))
        self.assertEqual(posts, [
            (385, "No progress on this pull request. Stalled since: t Tried: Checked.\n\n<!-- factory-health:v1:stall:385:t -->"),
            (84, "Bot log incident: x. Tried: Checked.\n\n<!-- factory-health:v1:log:x -->"),
            (31, "privacy check failed\n\nTried: Opened this PR.\n\n<!-- factory-health:v1:privacy:x -->"),
            (31, "privacy check failed\n\nTried: Opened this PR.\n\n<!-- factory-health:v1:privacy:y -->")])

    def test_guardrail_categories_cover_control_plane_paths_only(self):
        self.assertEqual(guardrail_report.categories([".github/workflows/ci.yml", "App/View.swift"]), "workflow configuration")
        self.assertEqual(guardrail_report.categories(["Packages/Core/Tests/CoreTests/X.swift", "docs/ARCHITECTURE.md"]), "")
        self.assertEqual(guardrail_report.categories(["scripts/factory/repair.py", "tests/test_x.py", "CODEOWNERS"]),
                         "factory policy code, guardrail tests, repository guardrail configuration")
        self.assertEqual(guardrail_report.categories(["tests/test_assignment_isolation.py"]),
                         "assignment-secret isolation or its reviewed job allowlist")
