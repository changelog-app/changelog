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
        # Gate on PRs and merge groups only; owner 2026-12-15: no TRIGGERS path → skip. Owner 2026-12-20: main shards run
        # only in the 2-hourly full-suite dispatch, one run at a time; main pushes keep ci-core and testflight.
        self.assertEqual(ci["ci-ios"]["if"], "${{ !cancelled() && github.event_name != 'merge_group' && needs.paths.outputs.skip != 'true' && "
                         "github.ref != 'refs/heads/main' }}")
        for shard in ("ci-ios-test", "ci-ios-screens"):
            self.assertIn("github.event_name == 'workflow_dispatch'", ci[shard]["if"])
            self.assertIn("inputs.suite == 'full'", ci[shard]["if"])
            self.assertNotIn("'push'", ci[shard]["if"])
            self.assertEqual(ci[shard]["concurrency"], {
                "group": f"${{{{ github.event_name == 'workflow_dispatch' && 'main-{shard}' || format('{shard}-{{0}}', github.run_id) }}}}",
                "cancel-in-progress": False})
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

    def test_codeql_build_and_qa_tour_run_only_on_the_nightly_main_dispatch(self):
        # Owner 2026-12-18 Mac budget: per-push build (881 Mac-min/day) and qa-tour (542) move to the nightly dispatch.
        jobs = load_workflow(WORKFLOWS / "ci.yml")["jobs"]
        self.assertNotIn("resolve", jobs)
        self.assertEqual(jobs["release-gate"]["if"],
                         "${{ !cancelled() && github.event_name == 'workflow_dispatch' && github.ref == 'refs/heads/main' "
                         "&& inputs.suite != 'full' }}")  # Owner 2026-12-20: the 2-hourly full suite is its own dispatch.
        self.assertIn("github.event_name == 'push'", jobs["testflight"]["if"])  # TestFlight stays per merge.

    def test_only_pr_runs_cancel_and_other_runs_have_unique_groups(self):
        concurrency = load_workflow(WORKFLOWS / "ci.yml")["concurrency"]
        self.assertEqual(concurrency["cancel-in-progress"], "${{ github.event_name == 'pull_request' }}")
        self.assertEqual(concurrency["group"],
                         "${{ github.workflow }}-${{ github.ref }}-"
                         "${{ github.event_name == 'pull_request' && 'pr' || github.run_id }}")

    def test_nightly_release_jobs_run_one_at_a_time_and_skip_what_already_passed(self):
        jobs = load_workflow(WORKFLOWS / "ci.yml")["jobs"]
        for name in ("build", "qa-tour-shipped", "qa-tour-light", "qa-tour-ax5"):
            job = jobs[name]
            self.assertEqual(job["needs"], "release-gate")
            self.assertTrue(job["if"].startswith("${{ !cancelled() && "), name)  # Skipped testflight never skips it.
            self.assertEqual(job["concurrency"], {"group": f"main-{name}", "cancel-in-progress": False})
        self.assertEqual(jobs["testflight"]["concurrency"], {"group": "testflight-upload", "cancel-in-progress": False})
        gate = jobs["release-gate"]
        self.assertEqual(gate["needs"], ["testflight"])
        script = next(st["run"] for st in gate["steps"] if st.get("name") == "Skip release jobs that passed in an earlier attempt")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "gh").write_text('#!/bin/sh\n[ -z "$FAIL" ] || exit 1\ncase "$2" in *attempts/1/*) echo "$PASSED" ;; esac\n')
            (root / "gh").chmod(0o755)
            def gate_for(attempt, passed, fail="", cwd=root):
                out = root / "out"
                out.write_text("")
                subprocess.run(["bash", "-e", "-c", script], check=True, cwd=cwd, env=os.environ | {
                    "PATH": f"{root}:{os.environ['PATH']}", "GITHUB_OUTPUT": str(out), "PASSED": passed,
                    "ATTEMPT": str(attempt), "GH_REPO": "o/r", "RUN_ID": "1", "FAIL": fail,
                    "GITHUB_STEP_SUMMARY": str(root / "summary")})
                return out.read_text()
            tour = lambda merged, shipped, light, ax5: (f"qa_tour={merged}\nqa_tour_shipped={shipped}\n"  # noqa: E731
                                                        f"qa_tour_light={light}\nqa_tour_ax5={ax5}\n")
            self.assertEqual(gate_for(1, "build qa-tour"), "build=true\n" + tour("true", "true", "true", "true"))
            # Owner drain 2026-12-19: drain.json pauses every tour job; CodeQL build still runs.
            drained = root / "drained"
            (drained / ".github/factory").mkdir(parents=True)
            (drained / ".github/factory/drain.json").write_text('{"since": "2026-12-20", "why": "owner drain"}')
            self.assertEqual(gate_for(1, "", cwd=drained), "build=true\n" + tour("false", "false", "false", "false"))
            self.assertIn("QA tour paused (owner drain)", (root / "summary").read_text())
            # Re-run of a failed nightly: the passed build stays done; the tour that never passed runs.
            self.assertEqual(gate_for(2, "release-gate build"), "build=false\n" + tour("true", "true", "true", "true"))
            # The part that passed stays done; the others and the merge run again.
            self.assertEqual(gate_for(2, "build qa-tour-shipped qa-tour-ax5"), "build=false\n" + tour("true", "false", "true", "false"))
            self.assertEqual(gate_for(2, "build qa-tour"), "build=false\n" + tour("false", "false", "false", "false"))
            self.assertEqual(gate_for(2, "build", fail="1"), "build=true\n" + tour("true", "true", "true", "true"))  # API doubt.
        merged = jobs["qa-tour"]
        self.assertEqual(merged["needs"], ["release-gate", "qa-tour-shipped", "qa-tour-light", "qa-tour-ax5"])
        self.assertEqual(merged["runs-on"], "ubuntu-24.04")
        for part in ("qa-tour-shipped", "qa-tour-light", "qa-tour-ax5"):
            self.assertIn(f"contains(fromJSON('[\"success\",\"skipped\"]'), needs.{part}.result)", merged["if"])

    def test_queue_checks_use_event_checkout(self):
        workflow = load_workflow(WORKFLOWS / "ci.yml")
        self.assertIsNone(workflow["true"]["pull_request"])
        self.assertEqual(workflow["true"]["merge_group"], {"types": ["checks_requested"]})
        # Owner 2026-12-26: a merge group starts no Mac job. Each one names the only events it runs on, or excludes groups.
        for name, job in workflow["jobs"].items():
            if job["runs-on"].startswith(("xcode", "macos")):
                with self.subTest(mac=name):
                    self.assertRegex(job["if"], r"event_name != 'merge_group' && |event_name == '(pull_request|push)' &&"
                                                r"|needs\.release-gate\.outputs\.\w+ == 'true'")
        self.assertIn("github.event_name == 'workflow_dispatch'", workflow["jobs"]["release-gate"]["if"])
        self.assertNotIn("event_name", workflow["jobs"]["ci-core"]["if"].replace("github.event_name != 'workflow_dispatch'", "")
                         .replace("github.event_name != 'schedule'", ""))  # The queue keeps its Linux check.
        for job in ("ci-core", "ci-ios-test", "ci-ios-screens"):
            with self.subTest(job=job):
                checkout = next(step for step in workflow["jobs"][job]["steps"]
                                if step.get("uses", "").startswith("actions/checkout@"))
                self.assertNotIn("ref", checkout.get("with", {}))
                self.assertNotIn("repository", checkout.get("with", {}))
