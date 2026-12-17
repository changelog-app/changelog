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

    def test_feature_heads_never_receive_an_artifact_only_or_duplicate_push_check(self):
        workflow = load_workflow(WORKFLOWS / "ci.yml")
        self.assertEqual(workflow["true"]["push"], {"branches": ["main"]})
        ci = workflow["jobs"]
        self.assertEqual(ci["ci-core"]["if"], "${{ !cancelled() && (github.ref != 'refs/heads/main' || "
                         "(github.event_name != 'workflow_dispatch' && github.event_name != 'schedule')) }}")
        # Main push reuses the merge-group ci-ios pass by SHA; owner 2026-12-15: no TRIGGERS path → skip.
        self.assertEqual(ci["ci-ios"]["if"], "${{ !cancelled() && needs.paths.outputs.skip != 'true' && "
                         "(github.ref != 'refs/heads/main' || "
                         "(github.event_name == 'push' && needs.proof.outputs.tested != 'true')) }}")
        self.assertNotIn("ci-preflight", ci)
        names = [step.get("name") for step in ci["ci-core"]["steps"]]
        self.assertLess(names.index("Scan secrets and workflows"), names.index("Build and test Core"))
        self.assertLess(names.index("Verify the gh-aw locks"), names.index("Build and test Core"))

    def test_branch_name_warning_is_advisory_and_scoped_to_prs(self):
        steps = load_workflow(WORKFLOWS / "ci.yml")["jobs"]["ci-core"]["steps"]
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
        ''' + next(step for step in resolve["steps"] if step.get("id") == "result")["run"]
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

    def test_factory_only_main_push_skips_the_unsigned_build_and_any_doubt_builds(self):
        resolve = load_workflow(WORKFLOWS / "ci.yml")["jobs"]["resolve"]
        self.assertEqual(resolve["steps"][0]["if"], "github.event_name == 'push'")
        run = next(step for step in resolve["steps"] if step.get("id") == "result")["run"]
        repo = WORKFLOWS.parent.parent
        for compare, build in [
                ({"status": "ahead", "files": [{"filename": "scripts/factory/assignment.py"}]}, False),
                ({"status": "ahead", "files": [{"filename": "docs/ARCHITECTURE.md"},
                                               {"filename": "App/QuickLogView.swift"}]}, True),
                ({"status": "ahead", "files": [{"filename": "docs/x.md", "previous_filename": "Widgets/x.swift"}]},
                 True),
                ({"status": "diverged", "files": []}, True),
                (None, True)]:
            with self.subTest(compare=compare), tempfile.TemporaryDirectory() as d:
                fake = Path(d) / "gh"
                body = f"echo '{json.dumps([compare])}'" if compare else "exit 1"
                fake.write_text(f"#!/bin/sh\n{body}\n")
                fake.chmod(0o755)
                output = Path(d) / "output"
                subprocess.run(["bash", "-eo", "pipefail", "-c", run], check=True, cwd=repo, env=os.environ | {
                    "PATH": f"{d}:{os.environ['PATH']}", "EVENT_NAME": "push", "EVENT": "push",
                    "GH_REPO": "fixture/repo", "BASE_SHA": "b" * 40, "HEAD_SHA": "a" * 40,
                    "GITHUB_OUTPUT": str(output)}, stderr=subprocess.DEVNULL)
                self.assertEqual(output.read_text(), f"build={str(build).lower()}\n")

    def test_only_pr_runs_cancel_and_other_runs_have_unique_groups(self):
        concurrency = load_workflow(WORKFLOWS / "ci.yml")["concurrency"]
        self.assertEqual(concurrency["cancel-in-progress"], "${{ github.event_name == 'pull_request' }}")
        self.assertEqual(concurrency["group"],
                         "${{ github.workflow }}-${{ github.ref }}-"
                         "${{ github.event_name == 'pull_request' && 'pr' || github.run_id }}")

    def test_main_release_jobs_wait_for_testflight_and_coalesce_only_pushes(self):
        # Coordinator 2026-12-16: testflight starved 12 of 18 behind build and qa-tour on 5 macOS slots.
        jobs = load_workflow(WORKFLOWS / "ci.yml")["jobs"]
        for name, sweep in (("build", "format('unsigned-build-{0}', github.sha)"),
                            ("qa-tour", "format('qa-tour-{0}', github.run_id)")):
            job = jobs[name]
            self.assertEqual(job["needs"], "release-gate")
            self.assertTrue(job["if"].startswith("${{ !cancelled() && "), name)  # Skipped testflight never skips it.
            # Only pushes cancel: a sweep or dispatch never cancels a push build (Swift CodeQL) or tour.
            self.assertEqual(job["concurrency"], {
                "group": f"${{{{ github.event_name == 'push' && 'main-{name}' || {sweep} }}}}",
                "cancel-in-progress": "${{ github.event_name == 'push' }}"})
        self.assertEqual(jobs["testflight"]["concurrency"], {"group": "testflight-upload", "cancel-in-progress": False})
        gate = jobs["release-gate"]
        self.assertEqual(gate["needs"], ["resolve", "testflight"])
        script = gate["steps"][0]["run"]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "gh").write_text('#!/bin/sh\n[ -z "$FAIL" ] || exit 1\ncase "$2" in *attempts/1/*) echo "$PASSED" ;; esac\n')
            (root / "gh").chmod(0o755)
            def gate_for(attempt, passed, build="true", qa="true", fail=""):
                out = root / "out"
                out.write_text("")
                subprocess.run(["bash", "-e", "-c", script], check=True, env=os.environ | {
                    "PATH": f"{root}:{os.environ['PATH']}", "GITHUB_OUTPUT": str(out), "PASSED": passed,
                    "ATTEMPT": str(attempt), "BUILD": build, "QA_TOUR": qa, "GH_REPO": "o/r", "RUN_ID": "1",
                    "FAIL": fail})
                return out.read_text()
            self.assertEqual(gate_for(1, "build qa-tour"), "build=true\nqa_tour=true\n")
            # Re-run of a starved testflight: the passed build stays done; the tour that never passed runs.
            self.assertEqual(gate_for(2, "resolve build"), "build=false\nqa_tour=true\n")
            self.assertEqual(gate_for(2, "resolve", qa="false"), "build=true\nqa_tour=false\n")
            self.assertEqual(gate_for(2, "build", fail="1"), "build=true\nqa_tour=true\n")  # API doubt: fail open.

    def test_queue_checks_use_event_checkout(self):
        workflow = load_workflow(WORKFLOWS / "ci.yml")
        self.assertIsNone(workflow["true"]["pull_request"])
        self.assertEqual(workflow["true"]["merge_group"], {"types": ["checks_requested"]})
        for job in ("ci-core", "ci-ios-test", "ci-ios-screens"):
            with self.subTest(job=job):
                checkout = next(step for step in workflow["jobs"][job]["steps"]
                                if step.get("uses", "").startswith("actions/checkout@"))
                self.assertNotIn("ref", checkout.get("with", {}))
                self.assertNotIn("repository", checkout.get("with", {}))
