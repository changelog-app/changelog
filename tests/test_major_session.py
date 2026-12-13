import copy
from datetime import timedelta
import unittest
from unittest.mock import patch

from scripts.factory import major_session as major
from scripts.factory.session_recovery import stamp
from tests.test_session_recovery import AGENT, BOT, OWNER, REPO, Fixture


class MajorFixture(Fixture):
    def __init__(self):
        super().__init__()
        self.agent = AGENT | {"login": "Copilot"}
        self.issue.update(pull_request={}, user={"id": major.DEPENDABOT_ID, "login": "dependabot[bot]"},
                          assignees=[self.agent], labels=[{"name": major.PENDING}])
        self.rows.clear()
        self.head = {"ref": "dependabot/pkg", "sha": self.sha, "repo": {"full_name": REPO}}
        self.base = {"ref": "main", "sha": "b" * 40, "repo": {"full_name": REPO}}
        self.children = []
        self.receipt()
        self.event("committed", sha=self.sha)
        self.event("assigned", assignee=self.agent, actor=OWNER)
        self.now += timedelta(minutes=31)

    def receipt(self):
        text = f"<!-- factory-dependabot-major:v1:{self.head['sha']} -->"
        row = self.event("commented", user=BOT, issue_url=self.issue["url"], body=text)
        row["updated_at"] = row["created_at"]

    def api(self, path, **kwargs):
        if path.endswith("/pulls/7"):
            return copy.deepcopy(self.issue | {"head": self.head, "base": self.base, "draft": False})
        if "pulls?state=all&base=" in path:
            return self.children
        return super().api(path, **kwargs)

    def write(self, path, verb, payload):
        if verb == "DELETE":
            self.assert_mutation(payload == {"assignees": ["Copilot"]})
            self.issue["assignees"].remove(self.agent)
            self.event("unassigned", assignee=self.agent, actor=BOT)
            self.writes.append("release")
        else:
            super().write(path, verb, payload)


class MajorRecoveryTests(unittest.TestCase):
    @patch.dict("os.environ", {"FACTORY_OWNER_LOGIN": OWNER["login"]})
    def test_comment_launch_disables_legacy_assignment_recovery_for_the_head(self):
        f = MajorFixture()
        row = f.event("commented", user=OWNER, issue_url=f.issue["url"],
                      body=f"@copilot Review.\n\n<!-- factory-dependabot-launch:v1:{f.sha}:1 -->")
        row["updated_at"] = row["created_at"]
        self.assertIsNone(f.reconcile())
        self.assertFalse(f.writes)

    def test_old_head_and_quoted_completion_are_not_current_work(self):
        f = MajorFixture()
        for when, text in (("2026-01-02T09:59:00Z", "Factory major review complete."),
                           ("2026-01-02T10:02:00Z", "Still waiting.\n> Factory major review complete.")):
            f.event("commented", user=f.agent, created_at=when, updated_at=when, body=text)
        self.assertTrue(f.reconcile())

    def test_dependabot_replacement_restarts_clock_only_after_new_head_approval(self):
        for change in ("verified", "unknown", "copilot-before-replacement", "broken-chain", "missing", "late"):
            with self.subTest(change=change):
                f = MajorFixture()
                f.rows[-1]["created_at"] = "2026-01-02T13:21:00Z"
                pushed = "2026-01-02T13:22:19Z"
                f.now = stamp(pushed)
                f.head["sha"] = "c" * 40
                actor = f.issue["user"]
                push = {"ref": "refs/heads/" + f.head["ref"], "timestamp": pushed, "activity_type": "force_push",
                        "actor": actor, "before": "a" * 40, "after": f.head["sha"]}
                f.event("head_ref_force_pushed", actor=actor, commit_id=f.head["sha"])
                f.activity = [push]
                if change == "unknown":
                    f.activity = [push | {"actor": None}]
                elif change in {"copilot-before-replacement", "broken-chain"}:
                    old = push | {"before": "d" * 40, "after": push["before"], "timestamp": "2026-01-02T13:21:48Z"}
                    f.activity.append(old | ({"actor": f.agent} if change.startswith("copilot") else {"after": "e" * 40}))
                elif change == "missing":
                    f.activity = []
                elif change == "late":
                    f.activity = [push | {"timestamp": "2026-01-02T13:25:00Z"}]
                f.now = stamp("2026-01-02T13:24:33Z")
                f.receipt()
                f.now += timedelta(minutes=30, seconds=-1)
                self.assertIsNone(f.reconcile())
                self.assertFalse(f.writes)
                f.now += timedelta(seconds=1)
                self.assertEqual(bool(f.reconcile()), change == "verified")
                self.assertEqual(f.writes, ["notice", "release"] if change == "verified" else [])

    def test_retry_budget_and_dated_parks_survive_new_approved_heads(self):
        f = MajorFixture()
        self.assertRegex(f.reconcile(), "^[0-9a-f]{64}$")
        self.assertEqual(f.writes, ["notice", "release"])
        for cycle in range(1, 4):
            f.now += timedelta(minutes=1)
            f.head["sha"] = str(cycle) * 40
            f.receipt()
            f.issue["assignees"].append(f.agent)
            f.event("assigned", assignee=f.agent, actor=OWNER)
            f.now += timedelta(minutes=31)
            self.assertIsNone(f.reconcile())
            self.assertEqual(f.writes[-4:], ["notice", "park", "notice", "release"])
            f.now += timedelta(days=1)
            self.assertEqual(bool(f.reconcile()), cycle <= 2)

    def test_approval_work_and_outage_guards(self):
        for kind in ("approved-other-head", "edited", "duplicate", "ready", "complete", "spoof", "child",
                     "head-fork", "base-fork", "base-ref", "push", "outage", "late-head"):
            with self.subTest(kind=kind):
                f = MajorFixture()
                if kind == "approved-other-head":
                    f.head["sha"] = "d" * 40
                elif kind == "edited":
                    f.rows[0]["updated_at"] = "2026-01-09T00:00:00Z"
                elif kind == "duplicate":
                    f.receipt()
                elif kind == "ready":
                    f.issue["labels"].append({"name": major.READY})
                elif kind == "complete":
                    row = f.event("commented", user=f.agent, body="Factory major review complete.\n> Details")
                    row["updated_at"] = row["created_at"]
                elif kind == "spoof":
                    f.issue["user"]["id"] = 123
                elif kind == "child":
                    f.children = [{"number": 15}]
                elif kind == "head-fork":
                    f.head["repo"]["full_name"] = "elsewhere/fork"
                elif kind == "base-fork":
                    f.base["repo"]["full_name"] = "elsewhere/fork"
                elif kind == "base-ref":
                    f.base["ref"] = "other"
                elif kind == "push":
                    f.activity = [{"timestamp": "2026-01-02T10:01:00Z", "activity_type": "force_push",
                                   "ref": "refs/heads/dependabot/pkg", "actor": OWNER}]

                def gate(*_):
                    if kind == "late-head":
                        f.head["sha"] = "d" * 40
                    return kind != "outage"

                self.assertIsNone(f.reconcile(gate))
                self.assertFalse(f.writes)
