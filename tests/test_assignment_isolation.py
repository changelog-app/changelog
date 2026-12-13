import json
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
        self.assertIn("!inputs.dry_run", writes[0]["if"])
        self.assertIn("steps.verify.outputs.current == 'true'", writes[0]["if"])
        self.assertEqual(writes[0]["env"]["GH_TOKEN"], "${{ secrets.GH_AW_AGENT_TOKEN }}")
