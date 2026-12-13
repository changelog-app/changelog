from datetime import datetime, timedelta, timezone
import os
import unittest
from unittest.mock import Mock, patch

from scripts.factory import repair
from tests.test_assignment_isolation import WORKFLOWS, load_workflow

REPO = "example/repo"
HEAD, BASE = "a" * 40, "b" * 40
NOW = datetime(2026, 12, 1, tzinfo=timezone.utc)
REPOSITORY = {"full_name": REPO}
PR = {"number": 7, "state": "open", "title": "Synthetic", "assignees": [], "labels": [],
      "user": {"id": 198982749, "type": "Bot"}, "mergeable_state": "dirty",
      "head": {"sha": HEAD, "repo": REPOSITORY}, "base": {"sha": BASE, "repo": REPOSITORY, "ref": "main"}}
OWNER = {"id": 17, "login": "lead"}


class RepairTests(unittest.TestCase):
    def setUp(self):
        steps = load_workflow(WORKFLOWS / "factory-controller.yml")["jobs"]["repair"]["steps"]
        self.worker = {"__name__": "fixture"}
        exec(steps[0]["run"], self.worker)
        self.enterContext(patch.dict(os.environ, FACTORY_OWNER_LOGIN="lead", TRUSTED_MODE="block"))

    def test_one_post_per_head_two_per_pr_and_no_post_after_halt_or_session_start(self):
        comments, timeline = [], []
        latest = PR
        def api(path, **_):
            return comments if "/comments?" in path else timeline if "/timeline?" in path else latest
        def post(path, token, body):
            self.assertEqual((path, token), (f"repos/{REPO}/issues/7/comments", "synthetic"))
            comments.append({"user": OWNER, "body": body, "created_at": "t", "updated_at": "t"})
            return comments[-1]
        self.worker.update(api=api, queue=lambda *_: "clear", api_pages=lambda _: [{"check_runs": []}], credential=post)
        def wake():
            self.worker["repair"](latest, REPO, [], 17, "synthetic")
        for label in ("factory:halt", "factory:parked", "needs:decision", "factory:major-pending"):
            latest = PR | {"labels": [{"name": label}]}
            wake()
        latest = PR
        timeline.append({"event": "copilot_work_started", "created_at": "t", "performed_via_github_app": {"id": 1143301}})
        wake()
        self.assertEqual(comments, [])
        timeline.clear()
        for head, count in [(HEAD, 1), (HEAD, 1), ("c" * 40, 2), ("d" * 40, 2)]:
            latest = PR | {"head": PR["head"] | {"sha": head}}
            wake()
            self.assertEqual(len(comments), count)
        comments.clear()
        self.worker["api"] = Mock(side_effect=[[], PR, [], PR, [], [], PR | {"labels": [{"name": "factory:halt"}]}])
        self.worker["repair"](PR, REPO, [], 17, "synthetic")
        self.assertFalse(comments)

    def test_only_issuer_bound_check_or_expired_missing_result_authorizes_nudge(self):
        problem = self.worker["problem"]
        live = PR | {"mergeable_state": "clean"}
        core = {"id": 1, "name": "ci-core", "head_sha": HEAD, "app": {"id": 15368}, "status": "completed",
                "conclusion": "success", "completed_at": (NOW - timedelta(minutes=19)).isoformat()}
        check = {"id": 2, "name": "factory/invariants", "head_sha": HEAD, "app": {"id": 6187041},
                 "status": "completed", "conclusion": "failure", "external_id": f"factory:v1:7:{BASE}:{HEAD}"}
        for change in ({"head_sha": BASE}, {"external_id": "stale"}, {"app": {"id": 99}}, {"status": "in_progress"}):
            self.assertIsNone(problem(live, [core, check | change], "clear", NOW))
        for runs, at in (([core, check], NOW), ([core], NOW + timedelta(minutes=1))):
            self.assertEqual(problem(live, runs, "clear", at), "trusted factory check (factory/invariants)")
        self.assertIsNone(problem(live, [core, check | {"status": "in_progress"}], "clear", NOW + timedelta(hours=1)))
        self.assertIsNone(problem(live, [core, check], "wait", NOW))
        for mode in ("warn", ""):
            with patch.dict(os.environ, TRUSTED_MODE=mode):
                self.assertIsNone(problem(live, [core, check], "clear", NOW))

    def test_unknown_or_outage_history_cannot_clear_runner_pause(self):
        recent = {"id": 1, "run_attempt": 1, "event": "push", "head_branch": "main", "head_sha": HEAD,
                  "head_repository": REPOSITORY, "path": ".github/workflows/ci.yml"}
        job = {"name": "ci-ios", "run_id": 1, "head_sha": HEAD, "conclusion": "success",
               "completed_at": NOW.isoformat(), "steps": [{"name": "Build and test simulator", "conclusion": "success"}]}
        failures = [{"id": n, "head_repository": REPOSITORY, "updated_at": NOW.isoformat(),
                     "pull_requests": [{"number": n}], "run_attempt": 1, "conclusion": "failure"} for n in (2, 3, 4)]
        for count, listed, conclusion, expected in ((2, 2, "success", True), (3, 3, "success", False),
                                                    (2, 800, "success", False), (0, 0, "skipped", False)):
            with patch.object(repair, "api", side_effect=[{"workflow_runs": [recent]},
                              {"total_count": 1, "jobs": [job | {"conclusion": conclusion}]}]), \
                 patch.object(repair, "api_pages", return_value=[
                     {"total_count": listed, "workflow_runs": failures[:count]}]):
                self.assertIs(repair.runner_clear(f"repos/{REPO}"), expected)
