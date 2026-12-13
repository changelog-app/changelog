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
    def test_renamed_allowlist_and_previous_week_stall_reported_without_pr_text(self):
        now = datetime(2026, 12, 14, tzinfo=timezone.utc)
        date = "2026-12-10T00:00:00Z"
        pull = {"number": 5, "updated_at": date, "merged_at": date}
        notice = {"user": {"id": reports.BOT}, "created_at": date, "updated_at": date,
                  "issue_url": "https://api.github.com/repos/example/repo/issues/9",
                  "body": reports.STALL + "\n@kivarsha #9 stopped after two red CI rounds. Please review the failed checks."}
        history, weekly = [], []

        def request(method, path, body=None):
            if method == "POST":
                collection = weekly if path == "issues" else history
                collection.append({**body, "user": {"id": reports.BOT}, "updated_at": date, "created_at": date})
            elif path.startswith("pulls?"):
                return [pull]
            elif path == "pulls/5":
                return {**pull, "base": {"ref": "main"}, "changed_files": 1, "merged": True}
            elif path.startswith("pulls/5/files?"):
                return [{"status": "renamed", "previous_filename": "tests/test_assignment_isolation.py",
                         "filename": "synthetic-sensitive-path", "patch": "untrusted-string"}]
            elif path.startswith("issues/comments?"):
                return [notice]
            elif path.startswith("issues/5/comments?"):
                return history
            elif path.startswith("issues?"):
                return weekly
            else:
                self.fail(path)

        reports.report(request, now, dry_run=True)
        self.assertEqual((history, weekly), ([], []))
        reports.report(request, now)
        reports.report(request, now)
        self.assertEqual((len(history), len(weekly)), (1, 1))
        self.assertIn("allowlist", history[0]["body"])
        self.assertIn("#9", weekly[0]["body"])
        self.assertNotRegex(str(history) + str(weekly), "synthetic-sensitive|untrusted-string")

    def test_red_ci_rounds_across_workflows_request_one_decision(self):
        head = "b" * 40
        repo = "example/repo"
        run = {"event": "pull_request", "path": ".github/workflows/ci.yml", "conclusion": "failure",
               "head_repository": {"full_name": repo}, "head_sha": head, "run_attempt": 1}
        app = {"id": 368122559, "login": "changelog-factory[bot]", "type": "Bot"}
        recovery_labels = [{"name": "factory:revert"}, {"name": "factory:unblocker"}]
        comments, labels = [], []

        def request(method, path, body=None):
            if method == "POST":
                if path.endswith("/comments"):
                    comments.append({"user": {"id": reports.BOT}, "created_at": "t", "updated_at": "t", **body})
                else:
                    labels.append(body)
            elif path.endswith("/pulls?page=1&per_page=100"):
                return [{"number": 8, "state": "open", "user": author, "labels": pr_labels,
                         "head": {"sha": head, "ref": ref, "repo": {"full_name": repo}},
                         "base": {"ref": "main", "repo": {"full_name": repo}}}]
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
                for path, attempt in [("ci.yml", 1), ("ci-ios.yml", 1), ("ci.yml", 2), ("ci-ios.yml", 2)]:
                    event = {"workflow_run": {**run, "path": ".github/workflows/" + path, "run_attempt": attempt}}
                    reports.record_red(request, event, repo, [])
                self.assertEqual(labels, [{"labels": ["needs:decision"]}] if eligible else [])
                self.assertEqual(len(comments), 3 if eligible else 0)
