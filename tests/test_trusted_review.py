from datetime import datetime, timezone, timedelta
import os
import unittest
from unittest.mock import patch

from scripts.factory import guardrail_report as reports, trusted_review as review


class Ledger:
    def __init__(self):
        self.runs = []
        self.comments = []

    def read(self, method, path, body=None):
        if method == "POST":
            assert path == "issues/3/comments"
            self.comments.append({**body, "user": {"id": 41898282}, "created_at": "t", "updated_at": "t"})
            return {}
        if path.startswith("issues/3/comments?"):
            return self.comments
        assert path.startswith(f"commits/{review.ANCHOR}/check-runs?") and "filter=all" in path
        assert "app_id=" not in path
        return {"total_count": len(self.runs), "check_runs": self.runs}

    def app(self, method, path, body):
        if method == "POST":
            assert path == "check-runs"
            self.runs.append({**body, "app": {"id": 42}, "id": len(self.runs) + 1,
                              "output": {}, "conclusion": None})
        else:
            assert path == f"check-runs/{self.runs[-1]['id']}"
            self.runs[-1].update(body)
        return self.runs[-1]


class ReviewTests(unittest.TestCase):
    def setUp(self):
        self.db = Ledger()
        self.changes = [{"path": "tests/test_assignment_isolation.py", "status": "A", "old": None, "new": "new\n"},
                        {"path": "scripts/factory/file", "status": "D", "old": "old\n", "new": None}]
        self.pr = {"number": 3, "base": {"sha": "a" * 40}, "head": {"sha": "b" * 40},
                   "created_at": (datetime.now(timezone.utc) - timedelta(hours=1)).isoformat()}
        for context in [patch.dict(os.environ, {"FACTORY_CHECKS_APP_ID": "42", "FACTORY_APP_ID": "17"}),
                        patch.object(review, "_app", self.db.app)]:
            context.start()
            self.addCleanup(context.stop)

    def run_review(self):
        return review.review(self.pr, self.changes, self.db.read)

    def test_both_families_exact_binding_and_two_round_cap(self):
        with patch.object(review, "_model", return_value=True) as infer:
            self.assertTrue(self.run_review())
            self.assertTrue(self.run_review())
            self.assertEqual([call.args[0] for call in infer.call_args_list], [True, False])
            self.assertIn("new", infer.call_args.args[1])
            self.assertIn("old", infer.call_args.args[1])
            self.pr["base"]["sha"] = "c" * 40
            infer.return_value = False
            self.assertFalse(self.run_review())
            self.pr["head"]["sha"] = "d" * 40
            self.assertFalse(self.run_review())
            self.assertEqual((len(self.db.runs), len(self.db.comments), infer.call_count), (2, 1, 4))

    def test_blocker_needs_a_revision_and_spoofed_state_cannot_pass(self):
        with patch.object(review, "_model", return_value=False) as infer:
            self.assertFalse(self.run_review())
            self.assertFalse(self.run_review())
            self.assertEqual(infer.call_count, 2)
            self.db.runs[0].update(app={"id": 17}, conclusion="success")
            self.assertFalse(self.run_review())
            self.assertEqual(infer.call_count, 2)

    def test_interrupted_second_reservation_with_null_output_escalates_without_inference(self):
        run = {"name": "factory/review-ledger/3", "head_sha": review.ANCHOR, "external_id": "previous",
               "app": {"id": 42}, "status": "in_progress", "conclusion": None, "output": None}
        self.db.runs = [dict(run, id=1), dict(run, id=2)]
        with patch.object(review, "_model") as infer:
            self.assertFalse(self.run_review())
            self.assertFalse(self.run_review())
            infer.assert_not_called()
        self.assertEqual(self.db.runs[-1]["conclusion"], "action_required")
        self.assertEqual(len(self.db.comments), 1)

    def test_partial_or_timed_out_inference_cannot_free_a_reserved_round(self):
        with patch.dict(os.environ, {"COPILOT_GITHUB_TOKEN": "synthetic"}), patch.object(
            review, "_request", side_effect=[{"model": "claude-opus-5.5", "stop_reason": "max_tokens",
                                               "content": [{"type": "text", "text": "PASS"}]}, TimeoutError()]
        ) as service:
            for _ in range(3):
                self.assertFalse(self.run_review())
            self.assertEqual(service.call_count, 2)
        self.assertEqual(len(self.db.runs), 2)

    def test_errors_consume_reserved_round_and_do_not_leak_details(self):
        with patch.object(review, "_model", side_effect=RuntimeError("private synthetic test")):
            self.assertFalse(self.run_review())
            self.assertFalse(self.run_review())
            self.assertFalse(self.run_review())
        self.assertEqual((len(self.db.runs), len(self.db.comments)), (2, 1))
        self.assertNotIn("private synthetic", str(self.db.comments) + str(self.db.runs))

    def test_model_mismatch_or_ambiguous_output_cannot_approve(self):
        with patch.dict(os.environ, {"COPILOT_GITHUB_TOKEN": "synthetic"}):
            for model, text in [("other", "PASS"), ("claude-opus-5.5", "PASS\nBLOCKER")]:
                with patch.object(review, "_request", return_value={
                    "model": model, "stop_reason": "end_turn", "content": [{"type": "text", "text": text}]
                }) as request, self.assertRaises(ValueError):
                    review._model(True, "synthetic patch")
                self.assertEqual(request.call_args.args[:3], ("api.business.githubcopilot.com", "POST", "/v1/messages"))
                self.assertNotIn("tools", request.call_args.args[-1])


class ReportingTests(unittest.TestCase):
    def test_renamed_allowlist_collects_verified_category_without_pr_text_or_writes(self):
        now = datetime(2026, 12, 14, tzinfo=timezone.utc)
        date = "2026-12-10T00:00:00Z"
        pull = {"number": 5, "updated_at": date, "merged_at": date}
        def request(method, path, body=None):
            self.assertEqual(method, "GET")
            if path.startswith("pulls?"):
                return [pull]
            elif path == "pulls/5":
                return {**pull, "base": {"ref": "main"}, "changed_files": 1, "merged": True}
            elif path.startswith("pulls/5/files?"):
                return [{"status": "renamed", "previous_filename": "tests/test_assignment_isolation.py",
                         "filename": "synthetic-sensitive-path", "patch": "untrusted-string"}]
            else:
                self.fail(path)

        self.assertEqual(reports.merged_changes(request, now.replace(day=7), now),
                         [(5, "assignment-secret isolation or its reviewed job allowlist")])

    def test_red_ci_rounds_across_workflows_request_one_decision(self):
        head = "b" * 40
        repo = "example/repo"
        run = {"id": 100, "event": "pull_request", "path": ".github/workflows/ci.yml", "conclusion": "failure",
               "status": "completed", "head_repository": {"full_name": repo}, "head_sha": head, "run_attempt": 1}
        app = {"id": 368122559, "login": "changelog-factory[bot]", "type": "Bot"}
        recovery_labels = [{"name": "factory:revert"}, {"name": "factory:unblocker"}]
        comments, labels = [], []

        def request(method, path, body=None):
            if method == "POST":
                if path.endswith("/comments"):
                    comments.append({"user": {"id": reports.BOT}, "created_at": "t", "updated_at": "t", **body})
                else:
                    labels.append(body)
            elif path.startswith("actions/runs?"):
                return {"workflow_runs": history}
            elif path == "pulls/8":
                return pull | {"head": pull["head"] | {"sha": live_head}}
            else:
                return comments

        for author, ref, pr_labels, eligible in [
                ({"id": 198982749, "login": "bot"}, "copilot/example", [], True),
                (app, "fix/smoke-revert-17", recovery_labels, True),
                (app, "fix/smoke-revert-17", [], False),
                (app, "fix/unrelated", recovery_labels, False)]:
            with self.subTest(author=author, ref=ref, labels=pr_labels):
                comments.clear()
                labels.clear()
                pull = {"number": 8, "state": "open", "user": author, "labels": pr_labels,
                        "head": {"sha": head, "ref": ref, "repo": {"full_name": repo}},
                        "base": {"ref": "main", "repo": {"full_name": repo, "id": 3}}}
                ci = run | {"head_branch": ref, "pull_requests": [pull]}
                prior = ci | {"head_sha": "a" * 40}
                history = [ci, ci | {"path": ".github/workflows/ci-ios.yml"},
                           prior | {"pull_requests": [pull | {"number": 9}]}]
                live_head = "a" * 40  # Head moved while gathering evidence.
                reports.reconcile_red(request, pull, repo, [])
                self.assertEqual(comments, [])
                live_head = head
                reports.reconcile_red(request, pull, repo, [])
                self.assertEqual(len(comments), 1 if eligible else 0)
                self.assertEqual(labels, [])
                history[:] = [prior]  # No red current head: no new authority.
                reports.reconcile_red(request, pull, repo, [])
                self.assertEqual(labels, [])
                history.append(ci)
                for _ in range(2):
                    reports.reconcile_red(request, pull, repo, [])
                self.assertEqual(labels, [{"labels": ["needs:decision"]}] if eligible else [])
                self.assertEqual(len(comments), 3 if eligible else 0)

    def test_missing_run_link_requires_unique_live_head_and_never_resolves_old_branches(self):
        head, old, repo = "a" * 40, "b" * 40, "example/repo"
        repository = {"full_name": repo, "id": 5}
        pr = {"number": 8, "state": "open", "created_at": "2026-03-01T04:00:00Z",
              "head": {"sha": head, "ref": "fix/example", "repo": repository},
              "base": {"ref": "main", "repo": repository}}
        run = {"id": 17, "head_sha": head, "event": "pull_request", "status": "completed",
               "conclusion": "failure", "path": ".github/workflows/ci.yml", "head_branch": "fix/example",
               "created_at": pr["created_at"], "head_repository": repository, "pull_requests": [], "run_attempt": 1}
        history = [run, run | {"head_sha": old}, run | {"created_at": "2026-02-01T04:00:00Z", "run_attempt": 2}]
        for matches, expected in (([pr], {(head, "1")}), ([pr, pr | {"number": 9}], set())):
            def request(method, path):
                if path == f"commits/{head}/pulls?per_page=100":
                    return matches
                self.assertTrue(path.startswith("actions/runs?"))
                return {"workflow_runs": history}
            self.assertEqual(reports.red_history(request, pr, repo), expected)
