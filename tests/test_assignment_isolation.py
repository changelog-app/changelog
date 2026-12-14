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

    def test_receipt_and_assignment_share_a_run_and_one_poll_chain_waits_for_emoji(self):
        # Run 49260040716: receipt posted 09:59:50Z, assignment-plan read labels at 09:59:47Z; nothing woke again.
        jobs = load_workflow(WORKFLOWS / "factory-controller.yml")["jobs"]
        plan, decisions, poll = jobs["assignment-plan"], jobs["decisions"], jobs["decision-poll"]
        self.assertEqual(plan["needs"], ["wake", "decisions"])
        self.assertTrue(plan["if"].startswith("!cancelled() && needs.wake.result == 'success'"))
        self.assertIn("github.event_name == 'workflow_dispatch'", decisions["if"])
        self.assertEqual(decisions["outputs"]["poll"], "${{ steps.waiting.outputs.poll }}")
        self.assertEqual((poll["needs"], poll["concurrency"]),
                         ("decisions", {"group": "factory-decision-poll", "cancel-in-progress": False}))
        self.assertIn("needs.decisions.outputs.poll == 'true'", poll["if"])
        self.assertNotIn("schedule", json.dumps(poll))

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
