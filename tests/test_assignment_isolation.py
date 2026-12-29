import json
import re
from pathlib import Path
import subprocess
import unittest


WORKFLOWS = Path(__file__).resolve().parents[1] / ".github/workflows"


def load_workflow(path):
    return json.loads(subprocess.check_output([
        "ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.safe_load_file(ARGV[0]))", str(path),
    ]))


class AssignmentIsolationTests(unittest.TestCase):
    def test_owner_token_never_shares_workspace_with_checked_out_code(self):
        jobs = load_workflow(WORKFLOWS / "factory-controller.yml")["jobs"]
        job = jobs["assign"]
        self.assertEqual(job["environment"], "factory-assign")
        self.assertIn("github.ref == 'refs/heads/main'", job["if"])
        self.assertFalse(any("uses" in step for step in job["steps"]))
        self.assertNotIn("GH_AW_AGENT_TOKEN", json.dumps(jobs["assignment-plan"]))
        self.assertEqual(jobs["assignment-plan"]["outputs"]["grant"], "${{ steps.select.outputs.grant }}")
        self.assertEqual([s["env"]["GRANT"] for s in job["steps"] if "GRANT" in s.get("env", {})],
                         ["${{ needs.assignment-plan.outputs.grant }}"] * 2)
        writes = [s for s in job["steps"] if '"POST"' in s.get("run", "")]
        self.assertEqual(len(writes), 1)
        self.assertIn("steps.verify.outputs.current == 'true'", writes[0]["if"])
        self.assertEqual(writes[0]["env"]["GH_TOKEN"], "${{ secrets.GH_AW_AGENT_TOKEN }}")

    def test_receipt_and_assignment_share_a_run(self):
        # Run 49260040716: receipt posted 09:59:50Z, assignment-plan read labels at 09:59:47Z; nothing woke again.
        jobs = load_workflow(WORKFLOWS / "factory-controller.yml")["jobs"]
        plan = jobs["assignment-plan"]
        self.assertEqual(plan["needs"], ["wake", "decisions"])
        self.assertTrue(plan["if"].startswith("!cancelled() && needs.wake.result == 'success'"))
        self.assertIn("github.event_name == 'issue_comment'", jobs["decisions"]["if"])

    def test_empty_passes_are_skipped(self):
        # Dec 26-29: 50 of 50 searches for work after a closed pull request had no consumer; 640 of 642 upkeep passes
        # outside a sweep or a merge's finished CI found nothing.
        jobs = load_workflow(WORKFLOWS / "factory-controller.yml")["jobs"]
        ci = {"event_name": "workflow_run", "path": ".github/workflows/ci.yml", "event": "push", "head_branch": "main"}
        sweep = {"sweep": "true"}
        for name, values, search, upkeep in (
                ("merge", {"event_name": "pull_request", "merged": True}, False, False),
                ("closed unmerged", {"event_name": "pull_request"}, False, False),
                ("issue", {"event_name": "issues"}, True, False),
                ("comment, decision receipt", {"event_name": "issue_comment"}, True, False),
                ("CI of a merge", ci, True, True),
                ("CI of a pull request", ci | {"event": "pull_request", "head_branch": "fix/x"}, True, False),
                ("CI in the merge queue", ci | {"event": "merge_group", "head_branch": "gh-readonly-queue/main/x"}, True, False),
                ("push of another workflow", ci | {"path": ".github/workflows/factory-ready.yml"}, True, False),
                ("cron", {"event_name": "schedule"} | sweep, True, True),
                ("heartbeat", {"event_name": "issue_comment"} | sweep, True, True),
                ("dispatch", {"event_name": "workflow_dispatch"} | sweep, True, True),
                ("skipped by the weekly drill", ci | {"proceed": "false"}, False, False)):
            values = {"ref": "refs/heads/main", "result": "success", "proceed": "true", "FACTORY_ASSIGN_ENABLED": "true",
                      "FACTORY_PLANNER_ENABLED": "true"} | values

            def runs(job):
                condition = re.sub(r"\b(?:github|needs|vars)\.(?:[\w-]+\.)*(\w+)", lambda key: repr(values.get(key[1], "")),
                                   jobs[job]["if"].replace("!cancelled()", "True"))
                return bool(eval(condition.replace("&&", "and").replace("||", "or"), {"__builtins__": {}}))
            with self.subTest(event=name):
                self.assertEqual((runs("assignment-plan"), runs("autonomy")), (search, upkeep))
                if not search:  # Nobody waits for its result.
                    self.assertEqual((runs("assign"), runs("builder-restart")), (False, False))

    def test_a_stalled_checkout_retries_within_the_shortest_job(self):
        controller = load_workflow(WORKFLOWS / "factory-controller.yml")
        limit, seconds = (int(controller["env"][f"GIT_HTTP_LOW_SPEED_{name}"]) for name in ("LIMIT", "TIME"))
        self.assertGreater(min(limit, seconds), 0)  # Zero turns git's limit off.
        shortest = min(job["timeout-minutes"] for job in controller["jobs"].values()
                       if any(step.get("uses", "").startswith("actions/checkout@") for step in job["steps"]))
        self.assertLess(3 * seconds + 2 * 20, shortest * 60)  # checkout: three tries, up to 20 s between them.

    def test_environment_jobs_skip_pull_request_events(self):
        # Closed-PR runs deploy from refs/pull/N/merge, which main-only environments reject.
        jobs = load_workflow(WORKFLOWS / "factory-controller.yml")["jobs"]
        for name, job in jobs.items():
            if "environment" in job:
                with self.subTest(job=name):
                    guard = job["if"]
                    excluded = re.search(r"github\.event_name != 'pull_request'(?!\s*\|\|)", guard)
                    allowlisted = re.search(r"github\.event_name == '(?:schedule|push)'", guard)
                    self.assertTrue(excluded or ("pull_request" not in guard and allowlisted))
