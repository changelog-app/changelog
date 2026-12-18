import io
import os
import re
import unittest
from unittest.mock import patch

from scripts import ci_paths, home_runner
from tests.test_assignment_isolation import WORKFLOWS, load_workflow

ROOT = WORKFLOWS.parents[1]


class CiPathsTests(unittest.TestCase):
    def test_triggers_cover_owner_list_every_project_source_and_every_ci_ios_script(self):
        # Owner 2026-12-15: the list may grow, never shrink unnoticed.
        owner = {"App/", "Packages/", "Controls/", "Shared/", "AppTests/", "QuickLogUITests/", "ControlIntentTests/",
                 "project.yml", "Package.resolved", ".github/workflows/ci.yml"}
        self.assertLessEqual(owner, set(ci_paths.TRIGGERS))
        project = load_workflow(ROOT / "project.yml")
        roots = {package["path"] for package in project["packages"].values() if "path" in package}
        for target in project["targets"].values():
            roots.update(target.get("configFiles", {}).values())
            for source in target.get("sources", []):
                roots.add(source["path"] if isinstance(source, dict) else source)
        for root in roots:
            self.assertTrue(ci_paths.touches([root.rstrip("/") + "/x"]) or ci_paths.touches([root]), root)
        jobs = load_workflow(WORKFLOWS / "ci.yml")["jobs"]
        steps = jobs["ci-ios-test"]["steps"] + jobs["ci-ios-screens"]["steps"] + jobs["build"]["steps"]
        scripts = {m for s in steps for m in re.findall(r"scripts/[\w./-]+", s.get("run", ""))}
        self.assertTrue(scripts)
        self.assertLessEqual(scripts, set(ci_paths.TRIGGERS))

    def test_touches(self):
        for paths, hit in ((["docs/PRODUCT.md", "scripts/factory/admission.py", ".github/workflows/factory-controller.yml"], False),
                           (["App/QuickLogView.swift"], True), (["Packages/Core/Package.resolved"], True),
                           (["Widgets/ChangelogWidget.swift"], True), (["scripts/install-xcodegen.sh"], True),
                           (["AppX/readme.md"], False), ([], False)):
            with self.subTest(paths=paths):
                self.assertIs(ci_paths.touches(paths), hit)

    def run_mode(self, mode, responses, **env):
        def gh(path):
            for prefix, value in responses.items():
                if path.startswith(prefix):
                    return value(path) if callable(value) else value
            raise ci_paths.subprocess.CalledProcessError(1, ["gh", path])
        with patch.dict(os.environ, {"GH_REPO": "o/r", **env}), patch.object(ci_paths, "gh", gh), \
                patch("builtins.print") as printed:
            ci_paths.main(mode)
        return printed.call_args.args[0]

    def test_skip_only_when_no_trigger_path_changed_and_fails_closed(self):
        docs = [[{"filename": "docs/a.md"}, {"filename": "scripts/factory/x.py"}]]
        renamed = [[{"filename": "docs/a.md", "previous_filename": "App/a.swift"}]]
        pr = {"EVENT": "pull_request", "PR_NUMBER": "7"}
        self.assertEqual(self.run_mode("skip", {"pulls/7/files": docs}, **pr), "skip=true")
        self.assertEqual(self.run_mode("skip", {"pulls/7/files": renamed}, **pr), "skip=false")
        self.assertEqual(self.run_mode("skip", {"pulls/7/files": [[{"filename": "docs/a.md"}] * 3000]}, **pr), "skip=false")
        group = {"EVENT": "merge_group", "BASE_SHA": "b" * 40, "HEAD_SHA": "c" * 40}
        compare = f"compare/{'b' * 40}...{'c' * 40}"
        self.assertEqual(self.run_mode("skip", {compare: [{"status": "ahead", "files": docs[0]}]}, **group), "skip=true")
        self.assertEqual(self.run_mode("skip", {compare: [{"status": "ahead", "files": docs[0] * 150}]}, **group), "skip=false")
        self.assertEqual(self.run_mode("skip", {compare: [{"status": "diverged", "files": docs[0]}]}, **group), "skip=false")
        self.assertEqual(self.run_mode("skip", {}, **pr), "skip=false")  # API error → run ci-ios.

    def test_main_push_proof_accepts_a_skipped_group_only_without_trigger_changes_since_last_tested_main(self):
        sha, tested = "c" * 40, "a" * 40
        def jobs(conclusion):
            return [{"jobs": [{"name": "ci-ios", "conclusion": conclusion}]}]
        def runs(path):
            if "event=merge_group&head_sha" in path:
                return [{"workflow_runs": [{"id": 1, "head_sha": sha}]}]
            return [{"workflow_runs": [{"id": 2, "head_sha": "d" * 40}, {"id": 3, "head_sha": tested}]}]
        def responses(group, files):
            return {"actions/workflows/ci.yml/runs": runs, "actions/runs/1/": jobs(group), "actions/runs/2/": jobs("failure"),
                    "actions/runs/3/": jobs("success"), f"compare/{tested}...{sha}": [{"status": "ahead", "files": files}]}
        env = {"HEAD_SHA": sha}
        self.assertEqual(self.run_mode("proof", responses("success", []), **env), "tested=true")
        self.assertEqual(self.run_mode("proof", responses("skipped", [{"filename": "docs/a.md"}]), **env), "tested=true")
        self.assertEqual(self.run_mode("proof", responses("skipped", [{"filename": "App/a.swift"}]), **env), "tested=false")
        self.assertEqual(self.run_mode("proof", responses("failure", []), **env), "tested=false")


if __name__ == "__main__":
    unittest.main()


class DebounceTests(unittest.TestCase):
    """Retro 2026-12-17: superseded PR pushes cost 878 Mac-min in 2 days; shards wait on the cheap paths job."""

    def event(self, kind, app=ci_paths.COPILOT_APP):
        return {"event": kind, "performed_via_github_app": {"id": app}}

    def run_debounce(self, timelines):
        clock, sleeps = [0.0], []
        def sleep(seconds):
            sleeps.append(seconds)
            clock[0] += seconds
        pages = iter(timelines)
        def gh(path):
            self.assertEqual(path, "issues/7/timeline?per_page=100")
            page = next(pages)
            if isinstance(page, Exception):
                raise page
            return [page]
        with patch.dict(os.environ, PR_NUMBER="7"), patch.object(ci_paths, "gh", gh):
            ci_paths.debounce(sleep, lambda: clock[0])
        return sleeps

    def test_waits_quiet_then_while_copilot_works_capped_and_fails_open(self):
        started, finished = self.event("copilot_work_started"), self.event("copilot_work_finished")
        self.assertTrue(ci_paths.working([started]))
        self.assertFalse(ci_paths.working([started, finished]))
        self.assertFalse(ci_paths.working([self.event("copilot_work_started", app=1)]))
        self.assertEqual(self.run_debounce([[]]), [240])  # Human PR or finished session: quiet window only.
        self.assertEqual(self.run_debounce([[started], [started], [started, finished]]), [240, 30, 30])
        self.assertEqual(sum(self.run_debounce([[started]] * 500)), ci_paths.SESSION_CAP)  # Never past the cap.
        self.assertEqual(self.run_debounce([ValueError("api")]), [240])  # Doubt: start ci-ios.
        job = load_workflow(WORKFLOWS / "ci.yml")["jobs"]["paths"]
        step = job["steps"][-1]
        self.assertEqual(step["run"], "python3 -I scripts/ci_paths.py debounce")
        self.assertEqual(step["if"], "github.event_name == 'pull_request' && steps.paths.outputs.skip != 'true'")
        self.assertGreater(job["timeout-minutes"] * 60, ci_paths.SESSION_CAP + 300)


class HomeRunnerTests(unittest.TestCase):
    """Owner 2026-12-18: three home Macs speed up same-repo PR shards and the nightly; hosted on any doubt."""
    NOW = home_runner.datetime(2026, 12, 18, 12, tzinfo=home_runner.timezone.utc)
    HOME, HOSTED = home_runner.HOME, home_runner.HOSTED

    def at(self, minutes):
        return (self.NOW - home_runner.timedelta(minutes=minutes)).strftime("%Y-%m-%dT%H:%M:%SZ")

    def pick(self, live=(), beat=10, previous=(), event="pull_request", attempt=1, **env):
        calls = []
        def gh(path):
            calls.append(path)
            if path.startswith("actions/runs?status="):
                status = path.split("=")[1].split("&")[0]
                return [{"workflow_runs": [{"id": 1, "run_attempt": 1}] if status == "in_progress" else []}]
            if path == "actions/runs/1/attempts/1/jobs?per_page=100":
                return [{"jobs": list(live)}]
            if path == "actions/runs/9/attempts/1/jobs?per_page=100":
                return [{"jobs": list(previous)}]
            if path.startswith("actions/workflows/home-heartbeat.yml/runs?"):
                return [{"workflow_runs": [] if beat is None else [{"updated_at": self.at(beat)}]}]
            raise AssertionError(path)
        values = {"EVENT": event, "GH_REPO": "o/r", "HEAD_REPO": "o/r", "REF": "refs/pull/7/merge", "RUN_ID": "9",
                  "RUN_ATTEMPT": str(attempt)} | env
        with patch.dict(os.environ, values), patch.object(home_runner, "gh", gh):
            return home_runner.pick(self.NOW), calls

    def running(self, n, label=home_runner.LABEL, status="in_progress"):
        return [{"labels": ["self-hosted", label], "status": status}] * n

    def test_home_only_when_free_alive_and_same_repo(self):
        idle, calls = self.pick()
        self.assertEqual((idle["test"], idle["screens"], idle["qa_tour"], idle["build"]),
                         (self.HOME, self.HOME, "xcode-27", "macos-26"))
        self.assertEqual(self.pick(live=self.running(2))[0]["screens"], "xcode-27")  # One slot: the longer test shard.
        self.assertEqual(self.pick(live=self.running(2))[0]["test"], self.HOME)
        self.assertEqual(self.pick(live=self.running(1), beat=None)[0]["screens"], self.HOME)  # A running job is life.
        nightly = self.pick(event="workflow_dispatch", REF="refs/heads/main")[0]
        self.assertEqual((nightly["qa_tour"], nightly["build"], nightly["test"]), (self.HOME, self.HOME, "xcode-27"))
        gone = {"labels": ["self-hosted", home_runner.LABEL], "runner_name": None, "conclusion": "cancelled"}
        for case in ({"live": self.running(3)}, {"live": self.running(1, status="queued")},  # Full; off (queued beat).
                     {"beat": 46}, {"beat": None}, {"HEAD_REPO": "fork/r"}, {"event": "merge_group"},
                     {"event": "push"}, {"event": "workflow_dispatch"},  # Branch dispatch.
                     {"attempt": 2, "previous": [gone]}):  # The controller moved this run off home.
            chosen, calls = self.pick(**case)
            self.assertEqual(chosen, self.HOSTED, case)
        self.assertEqual(self.pick(HEAD_REPO="fork/r")[1], [])  # Forks never even ask.
        self.assertEqual(self.pick(live=self.running(1, label="xcode-27", status="queued"))[0]["test"], self.HOME)

    def test_api_doubt_is_hosted_and_pick_runs_after_paths(self):
        def broken(path):
            raise home_runner.subprocess.CalledProcessError(1, "gh")
        with patch.dict(os.environ, {"EVENT": "pull_request", "GH_REPO": "o/r", "HEAD_REPO": "o/r", "RUN_ID": "9",
                                     "RUN_ATTEMPT": "1"}), patch.object(home_runner, "gh", broken), \
                patch("sys.stdout", new_callable=io.StringIO) as out, patch("sys.stderr", new_callable=io.StringIO):
            home_runner.main()
        self.assertEqual(out.getvalue(), 'test="xcode-27"\nscreens="xcode-27"\nqa_tour="xcode-27"\nbuild="macos-26"\n')
        jobs = load_workflow(WORKFLOWS / "ci.yml")["jobs"]
        self.assertEqual((jobs["pick"]["needs"], jobs["pick"]["permissions"]),
                         (["paths"], {"actions": "read", "contents": "read"}))
        for job in ("ci-ios-test", "ci-ios-screens", "build", "qa-tour"):
            self.assertIn("pick", jobs[job]["needs"], job)
