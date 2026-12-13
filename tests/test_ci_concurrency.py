import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from tests.test_assignment_isolation import WORKFLOWS, load_workflow


class CIConcurrencyTests(unittest.TestCase):
    def test_required_jobs_can_stop_on_cancellation(self):
        ci = load_workflow(WORKFLOWS / "ci.yml")["jobs"]
        ios = load_workflow(WORKFLOWS / "ci-ios.yml")["jobs"]
        for job in (ci["ci-preflight"], ci["ci-core"]):
            self.assertEqual(job["if"], "${{ !cancelled() }}")
        self.assertEqual(ios["ci-ios"]["if"], "${{ !cancelled() && github.event.action != 'closed' }}")
        self.assertEqual(ci["ci-core"]["needs"], "ci-preflight")
        require = next(step for step in ci["ci-core"]["steps"] if step.get("name") == "Require preflight")
        self.assertEqual(require["run"], 'test "$PREFLIGHT_RESULT" = success')

    def test_branch_name_warning_is_advisory_and_scoped_to_prs(self):
        steps = load_workflow(WORKFLOWS / "ci.yml")["jobs"]["ci-preflight"]["steps"]
        step = next(item for item in steps if item.get("name") == "Check branch name")
        self.assertEqual(step["if"], "github.event_name == 'pull_request'")
        for branch, warning in (
            ("feat/show-version", False),
            ("infra/ci", False),
            ("copilot/show-app-version", False),
            ("dependabot/github_actions/example", False),
            ("factory-watchdog", True),
            ("fix/Not-kebab", True),
            ("feat/more/paths", True),
        ):
            with self.subTest(branch=branch):
                result = subprocess.run(
                    ["bash", "-e", "-c", step["run"]], env=os.environ | {"HEAD_REF": branch},
                    capture_output=True, text=True,
                )
                self.assertEqual(result.returncode, 0)
                self.assertEqual("::warning::" in result.stdout, warning)

    def test_only_pr_runs_cancel_and_other_runs_have_unique_groups(self):
        for name in ("ci.yml", "ci-ios.yml", "codeql-swift-shadow.yml"):
            with self.subTest(workflow=name):
                concurrency = load_workflow(WORKFLOWS / name)["concurrency"]
                pr = "github.event_name == 'pull_request'"
                if name == "ci-ios.yml":
                    pr += " && github.event.action != 'closed'"
                self.assertEqual(concurrency["cancel-in-progress"], "${{ " + pr + " }}")
                self.assertEqual(concurrency["group"],
                                 "${{ github.workflow }}-${{ github.ref }}-"
                                 "${{ " + pr + " && 'pr' || github.run_id }}")

    def test_queue_checks_use_event_checkout_and_leave_swift_shadow_off_queue(self):
        for filename, job in (("ci.yml", "ci-core"), ("ci-ios.yml", "ci-ios")):
            with self.subTest(workflow=filename):
                workflow = load_workflow(WORKFLOWS / filename)
                self.assertEqual(workflow["true"]["merge_group"], {"types": ["checks_requested"]})
                checkout = next(step for step in workflow["jobs"][job]["steps"]
                                if step.get("uses", "").startswith("actions/checkout@"))
                self.assertNotIn("ref", checkout.get("with", {}))
                self.assertNotIn("repository", checkout.get("with", {}))
        shadow = load_workflow(WORKFLOWS / "codeql-swift-shadow.yml")
        self.assertNotIn("merge_group", shadow["true"])

    def test_swift_shadow_gate_uses_base_classifier_and_fails_open(self):
        gate = load_workflow(WORKFLOWS / "codeql-swift-shadow.yml")["jobs"]["pr-inputs"]
        run = next(step["run"] for step in gate["steps"] if step.get("id") == "diff")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)

            def git(*args):
                return subprocess.check_output(["git", *args], cwd=root, text=True).strip()

            def commit():
                git("add", "-A")
                git("-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                    "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null",
                    "commit", "-qm", "Synthetic commit")
                return git("rev-parse", "HEAD")

            def decision(base, head):
                with tempfile.TemporaryDirectory() as runner_temp:
                    output = Path(runner_temp) / "output"
                    result = subprocess.run(
                        ["bash", "-e", "-c", run], cwd=root, check=True, capture_output=True,
                        text=True, env=os.environ | {
                            "RUNNER_TEMP": runner_temp, "GITHUB_OUTPUT": str(output),
                            "BASE_SHA": base, "HEAD_SHA": head,
                        },
                    )
                    return (output.read_text() if output.exists() else "", result.stdout)

            git("init", "-q")
            classifier = Path("scripts/factory/diff_inventory.py")
            (root / classifier).parent.mkdir(parents=True)
            (root / "example.swift").write_text("let example = 0\n")
            old_base = commit()
            (root / classifier).write_bytes((WORKFLOWS.parents[1] / classifier).read_bytes())
            base = commit()
            (root / classifier).write_text("print('skip')\n")
            factory_only = commit()
            self.assertEqual(decision(base, factory_only),
                             ("decision=skip\n", "shadow skipped: no build inputs changed\n"))
            (root / "docs").mkdir()
            (root / "example.swift").rename(root / "docs/example.md")
            mixed = commit()
            self.assertEqual(decision(base, mixed), ("", ""))
            for missing_base, head in ((old_base, mixed), (base, "0" * 40)):
                self.assertEqual(decision(missing_base, head),
                                 ("", "shadow running: unable to classify PR diff\n"))
