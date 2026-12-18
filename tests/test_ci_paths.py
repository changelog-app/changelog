import io
import os
from pathlib import Path
import re
import tempfile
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
        lines = [c.args[0] for c in printed.call_args_list if "file" not in c.kwargs]
        return lines[0] if len(lines) == 1 else lines

    def test_skip_only_when_no_trigger_path_changed_and_fails_closed(self):
        docs = [[{"filename": "docs/a.md"}, {"filename": "scripts/factory/x.py"}]]
        renamed = [[{"filename": "docs/a.md", "previous_filename": "App/a.swift"}]]
        pr = {"EVENT": "pull_request", "PR_NUMBER": "7"}
        skip = lambda responses, **env: self.run_mode("skip", responses, **env)[0]  # noqa: E731
        self.assertEqual(skip({"pulls/7/files": docs}, **pr), "skip=true")
        self.assertEqual(skip({"pulls/7/files": renamed}, **pr), "skip=false")
        self.assertEqual(skip({"pulls/7/files": [[{"filename": "docs/a.md"}] * 3000]}, **pr), "skip=false")
        # Owner 2026-12-18 Mac budget: supabase-only PRs skip Mac like docs/factory-only; Core-only still runs.
        self.assertEqual(skip({"pulls/7/files": [[{"filename": "supabase/migrations/1.sql"}, {"filename": "docs/a.md"}]]}, **pr),
                         "skip=true")
        self.assertEqual(skip({"pulls/7/files": [[{"filename": "Packages/Core/Sources/Core/Feed.swift"}]]}, **pr), "skip=false")
        group = {"EVENT": "merge_group", "BASE_SHA": "b" * 40, "HEAD_SHA": "c" * 40}
        compare = f"compare/{'b' * 40}...{'c' * 40}"
        self.assertEqual(skip({compare: [{"status": "ahead", "files": docs[0]}]}, **group), "skip=true")
        self.assertEqual(skip({compare: [{"status": "ahead", "files": docs[0] * 150}]}, **group), "skip=false")
        self.assertEqual(skip({compare: [{"status": "diverged", "files": docs[0]}]}, **group), "skip=false")
        self.assertEqual(self.run_mode("skip", {}, **pr), ["skip=false", "screens=true"])  # API error → run all.

    def test_screens_run_only_for_paths_that_draw(self):
        # Owner 2026-12-18 Mac budget. Data: #271, #308, #351, #394 of the last 30 idea PRs touched no screen path.
        root = Path(__file__).resolve().parents[1]
        read = lambda path: (root / path).read_text() if (root / path).exists() else None  # noqa: E731
        for path, draws in (("App/QuickLogView.swift", True), ("App/QuickLogStore.swift", False),
                            ("App/SyncClient.swift", False), ("App/Pebble/PebbleTokens.swift", True),
                            ("App/Assets.xcassets/AccentColor.colorset/Contents.json", True),
                            ("App/Gone.swift", True), ("Widgets/Anything.swift", True), ("QuickLogUITests/X.swift", True),
                            ("AppTests/SettingsTests.swift", False), ("Packages/Core/Sources/Core/Feed.swift", False),
                            ("QATour/QATour.swift", False), ("supabase/functions/x.ts", False), ("project.yml", True),
                            (".github/workflows/ci.yml", True), ("scripts/ci-ios.sh", True), ("docs/PRODUCT.md", False)):
            with self.subTest(path=path):
                self.assertIs(ci_paths.screen(path, read), draws)
        self.assertTrue(ci_paths.screens(None))
        self.assertFalse(ci_paths.screens(["App/QuickLogStore.swift", "AppTests/A.swift", "docs/a.md"], read))
        pr = {"EVENT": "pull_request", "PR_NUMBER": "7"}
        with patch.object(ci_paths, "read_file", read):
            self.assertEqual(self.run_mode("skip", {"pulls/7/files": [[{"filename": "App/SyncClient.swift"}]]}, **pr),
                             ["skip=false", "screens=false"])
            self.assertEqual(self.run_mode("skip", {"pulls/7/files": [[{"filename": "App/QuickLogView.swift"}]]}, **pr),
                             ["skip=false", "screens=true"])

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
        with patch.dict(os.environ, PR_NUMBER="7", GITHUB_RUN_ID=""), patch.object(ci_paths, "gh", gh):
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
        self.assertEqual(step["id"], "debounce")
        self.assertGreater(job["timeout-minutes"] * 60, ci_paths.QUIET + ci_paths.SESSION_CAP + ci_paths.CORE_CAP + 60)

    def test_red_ci_core_keeps_the_shards_off_a_mac(self):
        # Owner 2026-12-18 Mac budget: 12 of 191 PR runs took a Mac with ci-core already red (171 Mac-min/day).
        clock = [0.0]
        def sleep(seconds):
            clock[0] += seconds
        def run(states, tmp):
            pages = iter(states)
            def gh(path):
                if path.startswith("issues/7/timeline"):
                    return [[]]
                self.assertEqual(path, "actions/runs/9/attempts/2/jobs?per_page=100")
                state = next(pages)
                if isinstance(state, Exception):
                    raise state
                return [{"jobs": [{"name": "ci-core", "status": state[0], "conclusion": state[1]}, {"name": "paths"}]}]
            out = Path(tmp, "out")
            out.write_text("")
            with patch.dict(os.environ, PR_NUMBER="7", GITHUB_RUN_ID="9", GITHUB_RUN_ATTEMPT="2", GITHUB_OUTPUT=str(out)), \
                    patch.object(ci_paths, "gh", gh):
                ci_paths.debounce(sleep, lambda: clock[0])
            return out.read_text()
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(run([("in_progress", None), ("completed", "failure")], tmp), "core=failed\n")
            self.assertEqual(run([("completed", "success")], tmp), "")
            self.assertEqual(run([("in_progress", None)] * 100, tmp), "")  # Still running at CORE_CAP: run the shards.
            self.assertEqual(run([ValueError("api")], tmp), "")  # Doubt: run the shards.
        job = load_workflow(WORKFLOWS / "ci.yml")["jobs"]
        for shard in ("ci-ios-test", "ci-ios-screens"):
            self.assertIn("needs.paths.outputs.core != 'failed'", job[shard]["if"])
        self.assertIn("needs.paths.outputs.screens != 'false'", job["ci-ios-screens"]["if"])
        self.assertNotIn("screens", job["ci-ios-test"]["if"])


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
        self.assertEqual(idle, {"test": self.HOME, "screens": self.HOME, "qa_tour": "xcode-27"})
        self.assertEqual(self.pick(live=self.running(2))[0]["screens"], "xcode-27")  # One slot: the longer test shard.
        self.assertEqual(self.pick(live=self.running(2))[0]["test"], self.HOME)
        self.assertEqual(self.pick(live=self.running(1), beat=None)[0]["screens"], self.HOME)  # A running job is life.
        nightly = self.pick(event="workflow_dispatch", REF="refs/heads/main")[0]
        self.assertEqual(nightly, {"test": "xcode-27", "screens": "xcode-27", "qa_tour": self.HOME})  # CodeQL build: hosted.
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
        self.assertEqual(out.getvalue(), 'test="xcode-27"\nscreens="xcode-27"\nqa_tour="xcode-27"\n')
        jobs = load_workflow(WORKFLOWS / "ci.yml")["jobs"]
        self.assertEqual((jobs["pick"]["needs"], jobs["pick"]["permissions"]),
                         (["paths"], {"actions": "read", "contents": "read"}))
        for job in ("ci-ios-test", "ci-ios-screens", "qa-tour"):
            self.assertIn("pick", jobs[job]["needs"], job)
        self.assertEqual((jobs["build"]["runs-on"], jobs["build"]["needs"]), ("macos-26", "release-gate"))
