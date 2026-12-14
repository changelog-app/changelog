import json
import unittest
import subprocess
from unittest.mock import patch

from scripts.factory import smoke


SHA = "a" * 40
REPO = "example/repo"
WORKFLOW = "factory-test.yml"


class SmokeTests(unittest.TestCase):
    def test_non_factory_merge_dispatches_nothing(self):
        with patch.object(smoke.subprocess, "check_output", return_value=b"App/File.swift\0"), \
                patch.object(smoke, "api") as api:
            self.assertIsNone(smoke.original_pr(REPO, SHA))
            api.assert_not_called()

    def test_complete_diff_and_exact_merged_pr(self):
        pull = {"number": 17, "merged_at": "now", "base": {"ref": "main", "repo": {"full_name": REPO}}}
        commits = {16: "b" * 40, 17: SHA}
        for path in (b".github/workflows/factory-controller.yml", b".github/factory/models.yml", b"scripts/factory/smoke.py"):
            with self.subTest(path=path), \
                    patch.object(smoke.subprocess, "check_output", return_value=b"App/File\0" * 301 + path + b"\0"), \
                    patch.object(smoke, "merge_commit", lambda repo, n: commits[n]), \
                    patch.object(smoke, "api", return_value=[[pull | {"number": 16}], [pull]]) as api:
                self.assertEqual(smoke.original_pr(REPO, SHA), 17)
                api.assert_called_once_with(REPO, f"commits/{SHA}/pulls?per_page=100", pages=True)

    def test_waits_for_lagging_commit_index_before_skipping_probes(self):
        pull = {"number": 17, "merged_at": "now", "base": {"ref": "main", "repo": {"full_name": REPO}}}
        with patch.object(smoke, "factory_merge", return_value=True), patch.object(smoke.time, "sleep") as sleep, \
                patch.object(smoke, "merge_commit", return_value=SHA), \
                patch.object(smoke, "api", side_effect=[[[]], [[]], [[pull]]]):
            self.assertEqual(smoke.original_pr(REPO, SHA), 17)
            self.assertEqual(sleep.call_count, 2)
        with patch.object(smoke, "factory_merge", return_value=True), patch.object(smoke.time, "sleep") as sleep, \
                patch.object(smoke, "api", return_value=[[]]):
            self.assertIsNone(smoke.original_pr(REPO, SHA))
            self.assertEqual(sleep.call_count, 6)

    def test_rest_without_merge_commit_sha_binds_through_graphql(self):
        pull = {"number": 17, "merged_at": "now", "merge_commit_sha": None, "base": {"ref": "main", "repo": {"full_name": REPO}}}
        graph = {"data": {"repository": {"pullRequest": {"merged": True, "baseRefName": "main", "mergeCommit": {"oid": SHA}}}}}
        run = type("Run", (), {"stdout": json.dumps(graph)})
        with patch.object(smoke, "factory_merge", return_value=True), patch.object(smoke.time, "sleep"), \
                patch.object(smoke, "api", return_value=[[pull]]), patch.object(smoke.subprocess, "run", return_value=run) as gql:
            self.assertEqual(smoke.original_pr(REPO, SHA), 17)
            self.assertEqual(gql.call_args.args[0][:3], ["gh", "api", "graphql"])
            graph["data"]["repository"]["pullRequest"]["mergeCommit"]["oid"] = "b" * 40
            run.stdout = json.dumps(graph)
            self.assertIsNone(smoke.original_pr(REPO, SHA))

    def test_detect_outputs_pr_for_landed_merge_queue_commit(self):
        pull = {"number": 17, "merged_at": "now",
                "base": {"ref": "main", "repo": {"full_name": REPO}},
                "head": {"ref": "feature", "sha": "b" * 40}}
        queue_pull = pull | {"number": 18, "merged_at": None, "head": {"ref": "gh-readonly-queue/main/pr-17", "sha": SHA}}
        with patch.dict(smoke.os.environ, {"GITHUB_REPOSITORY": REPO, "GITHUB_SHA": SHA}), \
                patch.object(smoke.subprocess, "check_output", return_value=b"scripts/factory/smoke.py\0"), \
                patch.object(smoke, "merge_commit", return_value=SHA) as commit, \
                patch.object(smoke, "api", return_value=[[queue_pull, pull]]), patch.object(smoke, "output") as output:
            smoke.main("detect")
            output.assert_called_once_with("original_pr", 17)
            commit.assert_called_once_with(REPO, 17)

    def observe(self, results, names=(WORKFLOW,), required=None):
        with patch.object(smoke, "inventory"), patch.object(smoke, "PROBES", dict.fromkeys(names, required or {"probe"})), \
                patch.object(smoke, "api", side_effect=results) as api, \
                patch.object(smoke, "output") as output:
            try:
                smoke.probe(REPO, SHA, float("inf"))
            finally:
                self.api, self.output = api, output

    def completed(self, **overrides):
        return {"head_sha": SHA, "event": "workflow_dispatch", "head_branch": "main", "run_attempt": 1,
                "head_repository": {"full_name": REPO},
                "path": ".github/workflows/" + WORKFLOW, "status": "completed", "conclusion": "success"} | overrides

    def test_dispatch_receipt_selects_exact_job(self):
        with self.assertRaises(RuntimeError):
            self.observe([{"workflow_run_id": 42}, self.completed(conclusion="failure"),
                          [{"jobs": [{"name": "other", "id": 8, "conclusion": "cancelled"},
                                     {"name": "probe", "id": 9, "conclusion": "failure"}]}]])
        self.assertEqual(self.api.call_args_list[0].kwargs["data"], {"ref": "main", "inputs": {"dry_run": True}})
        self.output.assert_any_call("failure_url", "https://github.com/example/repo/actions/runs/42/job/9")
        self.output.assert_any_call("failed_workflow", WORKFLOW)
        self.output.assert_any_call("verified_failure", "true")

    def test_rejects_all_skipped_or_missing_receipt(self):
        with self.assertRaises(RuntimeError):
            self.observe([{"workflow_run_id": 42}, self.completed(), [{"jobs": [
                {"id": 1, "name": "probe", "conclusion": "skipped"}]}]])
        self.output.assert_any_call("verified_failure", "true")
        with self.assertRaises(RuntimeError):
            self.observe([{}])
        self.output.assert_called_once_with("failed_workflow", WORKFLOW)

    def test_only_confirmed_dispatch_rejection_can_authorize_recovery(self):
        error = subprocess.CalledProcessError(1, ["gh"], output='{"status":"422"}')
        for observed in (SHA, "b" * 40):
            with self.subTest(observed=observed), self.assertRaises(RuntimeError):
                self.observe([error, {"object": {"sha": observed}}])
            self.assertEqual(len(self.output.call_args_list), 2 if observed == SHA else 1)

    def test_poll_timeout_is_inconclusive(self):
        with patch.object(smoke.time, "monotonic", return_value=float("inf")), self.assertRaises(RuntimeError):
            self.observe([{"workflow_run_id": 42}])
        self.output.assert_called_once_with("failed_workflow", WORKFLOW)

    def test_successful_dry_run(self):
        self.observe([{"workflow_run_id": 42}, self.completed(), [{"jobs": [{"name": "probe", "conclusion": "success"}]}]])
        self.output.assert_not_called()

    def test_controller_cannot_hide_a_skipped_credential_probe(self):
        workflow = "factory-controller.yml"
        required = smoke.PROBES[workflow]
        rows = [dict(id=i, name=job, conclusion="skipped" if job == "assign" else "success")
                for i, job in enumerate(sorted(required), 1)]
        with self.assertRaises(RuntimeError):
            self.observe([{"workflow_run_id": 42}, self.completed(path=".github/workflows/" + workflow),
                          [{"jobs": rows}]], names=[workflow], required=required)
        self.output.assert_any_call("verified_failure", "true")
        self.api.assert_called_with(REPO, "actions/runs/42/attempts/1/jobs?per_page=100", pages=True)

    def test_failed_child_job_cannot_hide_behind_green_summary(self):
        with self.assertRaises(RuntimeError):
            self.observe([{"workflow_run_id": 42}, self.completed(),
                          [{"jobs": [{"id": 8, "name": "probe", "conclusion": "success"},
                                     {"id": 9, "name": "other", "conclusion": "failure"}]}]])
        self.output.assert_any_call("failure_url", "https://github.com/example/repo/actions/runs/42/job/9")
        self.output.assert_any_call("verified_failure", "true")

    def test_cancelled_run_opens_incident_only(self):
        with self.assertRaises(RuntimeError):
            self.observe([{"workflow_run_id": 42}, self.completed(conclusion="cancelled"),
                          [{"jobs": [{"id": 9, "name": "probe", "conclusion": "cancelled"}]}]])
        self.output.assert_any_call("failure_url", "https://github.com/example/repo/actions/runs/42/job/9")
        self.assertNotIn(("verified_failure", "true"), [c.args for c in self.output.call_args_list])

    def test_different_revision_origin_or_attempt_never_authorizes_recovery(self):
        for changes in (dict(head_sha="b" * 40), dict(head_repository={"full_name": "other/repo"}), dict(run_attempt=2)):
            with self.subTest(changes=changes), self.assertRaises(RuntimeError):
                self.observe([{"workflow_run_id": 42}, self.completed(**changes)])
            self.output.assert_called_once_with("failed_workflow", WORKFLOW)

    def test_missing_receipt_does_not_hide_another_workflows_failure(self):
        with self.assertRaises(RuntimeError):
            self.observe([{}, {"workflow_run_id": 42}, self.completed(conclusion="failure"),
                          [{"jobs": [{"id": 9, "name": "probe", "conclusion": "failure"}]}]], names=("factory-other.yml", WORKFLOW))
        self.output.assert_any_call("failed_workflow", WORKFLOW)
        self.output.assert_any_call("verified_failure", "true")
