import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from tests.test_assignment_isolation import WORKFLOWS, load_workflow


class CIConcurrencyTests(unittest.TestCase):
    def test_grouped_dependency_metadata_requires_a_known_update_for_every_entry(self):
        run = load_workflow(WORKFLOWS / "ci.yml")["jobs"]["dependabot-metadata"]["steps"][-1]["run"]
        row = {"dependencyName": "example/package", "updateType": "version-update:semver-patch"}
        for updates, valid in (([row, row | {"updateType": "version-update:semver-major"}], True),
                               ([], False), ([row, row | {"updateType": "unknown"}], False),
                               ([row | {"dependencyName": ""}], False), (None, False)):
            result = subprocess.run(["bash", "-ec", run], env=os.environ | {"UPDATES": json.dumps(updates)})
            self.assertEqual(result.returncode == 0, valid)

    def test_required_jobs_can_stop_on_cancellation(self):
        ci = load_workflow(WORKFLOWS / "ci.yml")["jobs"]
        for job in ("ci-preflight", "ci-core"):
            self.assertEqual(ci[job]["if"], "${{ !cancelled() && contains(fromJSON("
                             """'["pull_request","merge_group","push"]'), github.event_name) }}""")
        self.assertEqual(ci["ci-ios"]["if"], "!cancelled() && (github.event_name == 'pull_request' || "
                         "github.event_name == 'merge_group' || (github.event_name == 'push' && "
                         "github.ref == 'refs/heads/main'))")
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

    def test_sweep_skips_only_complete_current_artifacts_from_an_eligible_ci_run(self):
        resolve = load_workflow(WORKFLOWS / "ci.yml")["jobs"]["resolve"]
        self.assertEqual(resolve["if"], "github.event_name == 'schedule' || github.event_name == 'workflow_dispatch' "
                         "|| (github.event_name == 'push' && github.ref == 'refs/heads/main')")
        script = '''gh() {
          case "${@: -1}" in
            */actions/artifacts\\?*) echo "$ARTIFACTS" ;;
            */actions/runs/1) echo "$RUN" ;;
            *) exit 2 ;;
          esac
        }
        ''' + resolve["steps"][0]["run"]
        source = {"id": 1, "head_sha": "a" * 40, "head_branch": "main"}
        device, simulator = [
            {"name": "Changelog-unsigned-" + kind, "expired": False, "workflow_run": source}
            for kind in ("device", "simulator")
        ]
        for event, path, artifacts, build in [
                ("push", "ci.yml", [device, simulator], False),
                ("pull_request", "ci.yml", [device, simulator], True),
                ("push", "other.yml", [device, simulator], True),
                ("schedule", "ci.yml", [device, simulator | {"expired": True}], True),
                ("push", "ci.yml", [device, simulator | {"workflow_run": source | {"id": 2}}], True)]:
            with self.subTest(event=event, path=path, artifacts=artifacts), tempfile.TemporaryDirectory() as d:
                output = Path(d) / "output"
                subprocess.run(["bash", "-eo", "pipefail", "-c", script], check=True, env=os.environ | {
                    "EVENT_NAME": "schedule", "GH_REPO": "fixture/repo", "HEAD_SHA": source["head_sha"],
                    "GITHUB_OUTPUT": str(output), "ARTIFACTS": json.dumps({"artifacts": artifacts}),
                    "RUN": json.dumps({"event": event, "path": ".github/workflows/" + path}),
                })
                self.assertEqual(output.read_text(), f"build={str(build).lower()}\n")

    def test_only_pr_runs_cancel_and_other_runs_have_unique_groups(self):
        for name in ("ci.yml", "codeql-swift-shadow.yml"):
            with self.subTest(workflow=name):
                concurrency = load_workflow(WORKFLOWS / name)["concurrency"]
                self.assertEqual(concurrency["cancel-in-progress"],
                                 "${{ github.event_name == 'pull_request' }}")
                self.assertEqual(concurrency["group"],
                                 "${{ github.workflow }}-${{ github.ref }}-"
                                 "${{ github.event_name == 'pull_request' && 'pr' || github.run_id }}")

    def test_queue_checks_use_event_checkout_and_leave_swift_shadow_off_queue(self):
        workflow = load_workflow(WORKFLOWS / "ci.yml")
        self.assertIsNone(workflow["true"]["pull_request"])
        self.assertEqual(workflow["true"]["merge_group"], {"types": ["checks_requested"]})
        for job in ("ci-core", "ci-ios"):
            with self.subTest(job=job):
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
