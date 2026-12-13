import copy
from contextlib import ExitStack
from datetime import timedelta
import json
import unittest
from unittest.mock import patch

from scripts.factory import session_recovery as session
from tests.test_planner import comment_body, example


REPO = "example/repo"
PATH = "repos/example/repo/issues/7"
OWNER = {"login": "owner", "id": 99}
BOT = {"login": "github-actions[bot]", "id": session.BOT_ID}
AGENT = {"login": "copilot-swe-agent[bot]", "id": session.COPILOT_ID}


class Fixture:
    def __init__(self):
        self.now = session.stamp("2026-01-02T10:00:00Z")
        self.issue = {"number": 7, "url": "https://api.github.com/" + PATH, "state": "open", "user": OWNER,
                      "title": "Synthetic issue", "body": "Synthetic request",
                      "assignees": [AGENT], "labels": [{"name": "plan:posted"}]}
        self.rows = []
        self.budgets = {}
        self.writes = []
        self.links = []
        self.pulls = []
        self.activity = []
        self.sha = "a" * 40
        self.event("assigned", assignee=AGENT, actor=OWNER)
        title, body = session.revision(self.issue)
        for text in (comment_body(json.dumps(example())), f"<!-- factory-input:v2:{title}:{body} -->"):
            r = self.event("commented", user=BOT, issue_url=self.issue["url"], body=text)
            r["updated_at"] = r["created_at"]

    def event(self, kind, **data):
        when = self.now.isoformat().replace("+00:00", "Z")
        self.issue["updated_at"] = when
        row = {"event": kind, "id": len(self.rows) + 10, "created_at": when} | data
        self.rows.append(row)
        return row

    def api(self, path, **_):
        if path == PATH:
            return copy.deepcopy(self.issue)
        if path.endswith("/timeline?per_page=100"):
            return copy.deepcopy(self.rows)
        if path.endswith("per_page=1"):
            return []
        if "pulls?state=open" in path:
            return self.pulls
        raise AssertionError(path)

    def run(self, *args):
        if "graphql" in args:
            return json.dumps({"data": {"repository": {"ref": {"target": {"oid": self.sha}},
                                "issue": {"closedByPullRequestsReferences": {
                                    "totalCount": len(self.links), "nodes": self.links}}}}})
        self.assert_mutation(args == ("api", "--method", "DELETE", PATH + "/labels/factory%3Aparked"))
        self.writes.append("unpark")
        self.issue["labels"].remove({"name": session.PARKED})
        self.event("unlabeled", label={"name": session.PARKED}, actor=BOT)

    def assert_mutation(self, match):
        if not match:
            raise AssertionError("unexpected mutation")

    def write(self, path, verb, payload):
        self.now += timedelta(seconds=1)
        if path.endswith("/comments") and verb == "POST":
            row = self.event("commented", user=BOT, issue_url=self.issue["url"], body=payload["body"])
            row["updated_at"] = row["created_at"]
            self.writes.append("notice")
        elif path.endswith("/assignees") and verb == "DELETE":
            self.assert_mutation(payload == {"assignees": [AGENT["login"]]})
            self.issue["assignees"].remove(AGENT)
            self.event("unassigned", assignee=AGENT, actor=BOT)
            self.writes.append("release")
        elif path.endswith("/labels") and verb == "POST":
            self.assert_mutation(payload == {"labels": [session.PARKED]})
            self.issue["labels"].append({"name": session.PARKED})
            self.event("labeled", label={"name": session.PARKED}, actor=BOT)
            self.writes.append("park")
        else:
            raise AssertionError("unexpected mutation")

    def reconcile(self, gate=lambda *_: True):
        with ExitStack() as stack:
            for name, f in (("api", self.api), ("api_pages", lambda *_: [self.activity]), ("run", self.run),
                            ("write_json", self.write)):
                stack.enter_context(patch.object(session, name, side_effect=f))
            return session.reconcile(REPO, 7, {"owner"}, lambda: self.now, gate, self.budgets)


class SessionRecoveryTests(unittest.TestCase):
    def test_server_time_thresholds_duplicate_event_and_complete_session(self):
        f = Fixture()
        start = f.rows[0]
        self.assertIsNone(session.classify(start, [], f.now + timedelta(seconds=1799)))
        self.assertEqual(session.classify(start, [], f.now + timedelta(minutes=30)), "waiting")
        f.now += timedelta(minutes=10)
        started = f.event("copilot_work_started", performed_via_github_app={"id": 1143301})
        self.assertIsNone(session.classify(start, [started], f.now + timedelta(hours=1)))
        self.assertEqual(session.classify(start, [started, started], f.now + timedelta(minutes=61)), "running")
        f.now += timedelta(minutes=5)
        finished = f.event("copilot_work_finished", performed_via_github_app={"id": 1143301})
        self.assertEqual(session.classify(start, [started, finished], f.now), "finished")
        for bad in ([finished], [started | {"performed_via_github_app": {"id": 123}}]):
            with self.assertRaises(session.Unverifiable):
                session.classify(start, bad, f.now)

    def test_one_release_then_two_dated_cycles_across_heads_and_manual_park(self):
        f = Fixture()
        # A previous unrelated park must not consume a session retry.
        for kind in ("labeled", "unlabeled"):
            f.event(kind, label={"name": session.PARKED}, actor=BOT)
        f.now += timedelta(minutes=30)
        self.assertRegex(f.reconcile(), "^[0-9a-f]{64}$")
        self.assertEqual(f.budgets, {7: 2})
        self.assertEqual(f.writes, ["notice", "release"])
        f.reconcile()
        self.assertEqual(len(f.writes), 2)
        for cycle in range(1, 4):
            f.sha = str(cycle) * 40
            f.issue["assignees"].append(AGENT)
            f.event("assigned", assignee=AGENT, actor=OWNER)
            f.now += timedelta(minutes=30)
            self.assertIsNone(f.reconcile())
            self.assertEqual(f.writes[-4:], ["notice", "park", "notice", "release"])
            self.assertIn({"name": session.PARKED}, f.issue["labels"])
            old = len(f.writes)
            self.assertIsNone(f.reconcile())
            self.assertEqual(len(f.writes), old)
            self.assertEqual(f.budgets, {7: max(0, 3 - cycle)})
            f.now += timedelta(days=1)
            if cycle <= 2:
                self.assertRegex(f.reconcile(), "^[a-f0-9]{64}$")
                self.assertEqual(f.budgets, {7: 2 - cycle})
                self.assertEqual(f.writes[-1], "unpark")
            else:
                self.assertIsNone(f.reconcile())
                self.assertEqual(len(f.writes), old)
                self.assertIn("both dated retries have been used", f.rows[-2]["body"])

    def test_stale_assignment_parks_and_releases_with_existing_budget(self):
        f = Fixture()
        f.issue["assignees"].append({"login": "kivarsha", "id": 123})
        f.now += timedelta(hours=24)
        self.assertEqual(session.classify(f.rows[0], f.rows, f.now, stale=True), "waiting")
        f.now += timedelta(seconds=1)
        self.assertIsNone(f.reconcile())
        self.assertEqual(f.writes, ["notice", "park", "notice", "release"])
        self.assertIn(session.REASONS["stale"], f.rows[-2]["body"])
        self.assertEqual(f.issue["assignees"], [{"login": "kivarsha", "id": 123}])
        f.now += timedelta(days=1)
        self.assertTrue(f.reconcile())
        f.issue["assignees"].append(AGENT)
        f.event("assigned", assignee=AGENT, actor=OWNER)
        f.now += timedelta(minutes=30)
        self.assertIsNone(f.reconcile())
        self.assertEqual(f.writes[-4:], ["notice", "park", "notice", "release"])

    def test_old_assignment_with_recent_session_is_not_stale(self):
        f = Fixture()
        f.now += timedelta(hours=25)
        f.event("copilot_work_started", performed_via_github_app={"id": 1143301})
        self.assertIsNone(f.reconcile())
        self.assertEqual(f.writes, [])

    def test_live_halt_outage_changed_head_and_new_links_prevent_writes(self):
        for change in ("halt", "outage", "head", "link", "push", "session"):
            with self.subTest(change=change):
                f = Fixture()
                f.now += timedelta(hours=1)

                def gate(*_):
                    if change == "halt":
                        f.issue["labels"].append({"name": "factory:halt"})
                    elif change == "outage":
                        return False
                    elif change == "head":
                        f.sha = "b" * 40
                    elif change == "link":
                        f.links = [{"number": 8, "state": "OPEN", "closedAt": None}]
                    elif change == "session":
                        f.event("copilot_work_started", performed_via_github_app={"id": 1143301})
                    else:
                        f.event("referenced", commit_id="a" * 40)
                    return True

                self.assertIsNone(f.reconcile(gate))
                self.assertEqual(f.writes, [])

    def test_linked_draft_commit_and_ambiguous_push_do_not_release(self):
        for kind in ("draft", "timeline", "commit", "push"):
            f = Fixture()
            f.now += timedelta(hours=1)
            if kind == "draft":
                f.pulls.append({"body": "Fixes #7"})
            elif kind == "timeline":
                f.rows.append({"event": "cross-referenced", "source": {"issue": {"pull_request": {}}}})
            elif kind == "commit":
                f.rows.append({"event": "committed", "sha": "a" * 40})
            else:
                f.activity = [{"timestamp": "2026-01-02T10:30:00Z", "activity_type": "push", "actor": AGENT,
                               "ref": "refs/heads/copilot/unbound", "after": "a" * 40}]
            with patch.object(session, "unrelated_branch", return_value=False):
                if kind in {"timeline", "push"}:
                    with self.assertRaises(session.Unverifiable):
                        f.reconcile()
                else:
                    self.assertIsNone(f.reconcile())
            self.assertFalse(f.writes)

    def test_reference_from_unrelated_pr_is_not_output(self):
        f = Fixture()
        assigned = f.rows[0]
        source = {"number": 43, "pull_request": {"url": f"https://api.github.com/repos/{REPO}/pulls/43"}}
        timeline = [assigned, {"event": "cross-referenced", "source": {"issue": source}}]
        for author, branch, closes, outcome in (
                (OWNER, "maintenance", [], True), (OWNER, "maintenance", [7], False),
                (AGENT, "copilot/other", [], None), (AGENT, "copilot/other", [8], True)):
            pr = {"number": 43, "body": "Similar to #7.", "assignees": [], "user": author | {"type": "User"},
                  "base": {"repo": {"full_name": REPO}}, "head": {
                      "ref": branch, "repo": {"full_name": REPO}, "sha": "a" * 40}}
            links = {"totalCount": len(closes), "nodes": [{"repository": {"nameWithOwner": REPO}, "number": n} for n in closes]}
            result = {"data": {"repository": {"pullRequest": {"headRefOid": "a" * 40, "closingIssuesReferences": links}}}}
            with self.subTest(author=author, closes=closes), \
                 patch.object(session, "api", side_effect=lambda path, **_: pr if path.endswith("/pulls/43") else []), \
                 patch.object(session, "run", return_value=json.dumps(result)), patch.object(session, "api_pages", return_value=[[]]):
                if outcome is None:
                    with self.assertRaisesRegex(session.Unverifiable, "cannot attribute"):
                        session.no_output(REPO, 7, timeline, assigned, f.now)
                else:
                    self.assertEqual(session.no_output(REPO, 7, timeline, assigned, f.now), outcome)

    def test_known_other_branch_requires_complete_links_at_same_head(self):
        head = {"repo": {"full_name": REPO}, "ref": "copilot/other", "sha": "a" * 40}
        pr = {"number": 12, "head": head}
        for sha, n, total, valid in (("a", 9, 1, True), ("b", 9, 1, False), ("a", 7, 1, False), ("a", 9, 2, False)):
            other = {"headRefOid": sha * 40, "closingIssuesReferences": {
                "totalCount": total, "nodes": [{"number": n, "repository": {"nameWithOwner": REPO}}]}}
            with patch.object(session, "api", return_value=[pr]), patch.object(session, "run", return_value=json.dumps(
                    {"data": {"repository": {"pullRequest": other}}})):
                self.assertEqual(session.unrelated_branch(REPO, "refs/heads/copilot/other", 7, "a" * 40), valid)

    def test_pause_between_mutations_and_recheck_park_receipt(self):
        f = Fixture()
        f.now += timedelta(hours=1)
        self.assertIsNone(f.reconcile(lambda *_: not f.writes))
        self.assertEqual(f.writes, ["notice"])
        self.assertTrue(f.reconcile())
        self.assertEqual(f.writes, ["notice", "release"])
        f.issue["assignees"].append(AGENT)
        f.event("assigned", assignee=AGENT, actor=OWNER)
        f.now += timedelta(hours=1)
        f.reconcile()
        f.now += timedelta(days=2)
        f.rows[-2]["updated_at"] = f.now.isoformat().replace("+00:00", "Z")
        self.assertIsNone(f.reconcile())
        self.assertNotIn("unpark", f.writes)

    def test_finished_session_keeps_running_intent_and_historical_links_do_not_veto(self):
        f = Fixture()
        f.links = [{"number": 90, "state": "CLOSED", "closedAt": "2026-01-01T10:00:00Z"}]
        f.rows.insert(0, {"event": "cross-referenced", "source": {"issue": {"pull_request": {}}}})
        f.now += timedelta(hours=1)
        self.assertTrue(f.reconcile())
        f.issue["assignees"].append(AGENT)
        f.event("assigned", assignee=AGENT, actor=OWNER)
        f.event("copilot_work_started", performed_via_github_app={"id": 1143301})
        f.now += timedelta(minutes=61)
        f.reconcile(lambda *_: len(f.writes) == 2)
        self.assertEqual(f.writes[-1], "notice")
        f.now += timedelta(seconds=1)
        f.event("copilot_work_finished", performed_via_github_app={"id": 1143301})
        f.reconcile()
        self.assertEqual(f.writes[-3:], ["park", "notice", "release"])
        self.assertIn(session.REASONS["running"], f.rows[-2]["body"])

    def test_pr_progress_uses_server_push_not_commit_dates(self):
        f = Fixture()
        assigned = f.rows[0]
        rows = [assigned, {"event": "committed", "sha": "a" * 40}]
        branch = "refs/heads/dependabot/pip/example"
        with patch.object(session, "api", return_value=[]), patch.object(session, "api_pages", return_value=[[]]):
            self.assertTrue(session.no_output(REPO, 7, rows, assigned, f.now, head_ref=branch))
        for kind in ("push", "force_push", "branch_creation", "branch_deletion"):
            activity = {"timestamp": assigned["created_at"], "activity_type": kind, "ref": branch}
            with patch.object(session, "api", return_value=[]), patch.object(session, "api_pages", return_value=[[activity]]):
                self.assertFalse(session.no_output(REPO, 7, rows, assigned, f.now, head_ref=branch))
