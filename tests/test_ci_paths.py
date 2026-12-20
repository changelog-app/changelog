from datetime import datetime, timedelta, timezone
import os
from pathlib import Path
import re
import tempfile
import unittest
from unittest.mock import patch

from scripts import ci_paths
from tests.factory_fixtures import FAILED_SESSION, RESTARTED, SUCCEEDED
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
                           (["scripts/app-group.sh"], True),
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
        self.assertEqual(self.run_mode("skip", {}, **pr), ["skip=false", "screens=true", "timer=true"])  # API error → run all.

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
                            (".github/workflows/ci.yml", True), ("scripts/ci-ios.sh", True),
                            ("scripts/app-group.sh", True), ("docs/PRODUCT.md", False)):
            with self.subTest(path=path):
                self.assertIs(ci_paths.screen(path, read), draws)
        self.assertTrue(ci_paths.screens(None))
        self.assertFalse(ci_paths.screens(["App/QuickLogStore.swift", "AppTests/A.swift", "docs/a.md"], read))
        pr = {"EVENT": "pull_request", "PR_NUMBER": "7"}
        with patch.object(ci_paths, "read_file", read):
            self.assertEqual(self.run_mode("skip", {"pulls/7/files": [[{"filename": "App/SyncClient.swift"}]]}, **pr),
                             ["skip=false", "screens=false", "timer=false"])
            self.assertEqual(self.run_mode("skip", {"pulls/7/files": [[{"filename": "App/QuickLogView.swift"}]]}, **pr),
                             ["skip=false", "screens=true", "timer=false"])
            self.assertEqual(self.run_mode("skip", {"pulls/7/files": [[{"filename": "QATour/FeedTimerTour.swift"}]]}, **pr),
                             ["skip=false", "screens=true", "timer=true"])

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

    def test_merge_group_skips_mac_when_its_pr_head_passed_both_shards_and_no_trigger_changed_since(self):
        # Owner drain 2026-12-19: 19 groups 12-18/19 cost ~12 Mac-min each; about half only repeated a passed suite.
        base, head, group = "b" * 40, "a" * 40, "c" * 40
        def responses(delta, shards, parents=(base, head)):
            def runs(path):
                if "event=pull_request&head_sha" in path:
                    return [{"workflow_runs": [{"id": 4, "head_sha": head}]}]
                if "event=merge_group&head_sha" in path:
                    return [{"workflow_runs": [{"id": 1, "head_sha": group}]}]
                return [{"workflow_runs": []}]
            return {f"compare/{base}...{group}": [{"status": "ahead", "files": [{"filename": "App/a.swift"}]}],
                    f"commits/{group}": [{"parents": [{"sha": p} for p in parents]}],
                    f"compare/{head}...{group}": [{"status": "ahead", "files": [{"filename": f} for f in delta]}],
                    "actions/workflows/ci.yml/runs": runs,
                    "actions/runs/1/": [{"jobs": [{"name": "ci-ios", "conclusion": "skipped"}]}],
                    "actions/runs/4/": [{"jobs": [{"name": n, "conclusion": c} for n, c in shards.items()]}]}
        green = {"ci-ios-test": "success", "ci-ios-screens": "success", "ci-ios": "success"}
        env = {"EVENT": "merge_group", "BASE_SHA": base, "HEAD_SHA": group}
        skip = lambda *a, **k: self.run_mode("skip", responses(*a, **k), **env)[0]  # noqa: E731
        self.assertEqual(skip(["docs/a.md", "scripts/factory/x.py"], green), "skip=true")
        self.assertEqual(skip([], green), "skip=true")  # Tree equals the tested head.
        self.assertEqual(skip(["App/b.swift"], green), "skip=false")  # main moved app code since.
        self.assertEqual(skip([], green | {"ci-ios-screens": "skipped"}), "skip=false")  # Screens not run: backstop.
        self.assertEqual(skip([], green | {"ci-ios-test": "failure"}), "skip=false")
        self.assertEqual(skip([], green, parents=(base,)), "skip=false")
        # Main push of that group: proof accepts it, so the skip does not move the Mac run to main.
        self.assertEqual(self.run_mode("proof", responses([], green), HEAD_SHA=group), "tested=true")
        self.assertEqual(self.run_mode("proof", responses(["App/b.swift"], green), HEAD_SHA=group), "tested=false")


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
        self.assertFalse(ci_paths.working(FAILED_SESSION))
        self.assertTrue(ci_paths.working([*FAILED_SESSION, RESTARTED]))
        self.assertTrue(ci_paths.working([*FAILED_SESSION, RESTARTED, SUCCEEDED | {"event": "copilot_work_finished_x"}]))
        self.assertFalse(ci_paths.working([*FAILED_SESSION, RESTARTED, SUCCEEDED]))
        self.assertEqual(self.run_debounce([[]]), [240])  # Human PR or finished session: quiet window only.
        self.assertEqual(self.run_debounce([[started], [started], [started, finished]]), [240, 30, 30])
        self.assertEqual(sum(self.run_debounce([[started]] * 500)), ci_paths.SESSION_CAP)  # Never past the cap.
        self.assertEqual(self.run_debounce([ValueError("api")]), [240])  # Doubt: start ci-ios.
        job = load_workflow(WORKFLOWS / "ci.yml")["jobs"]["paths"]
        step = job["steps"][-1]
        self.assertEqual(step["run"], "python3 -I scripts/ci_paths.py debounce")
        self.assertEqual(step["if"], "github.event_name == 'pull_request' && steps.paths.outputs.skip != 'true'")
        self.assertEqual(step["id"], "debounce")
        self.assertGreater(job["timeout-minutes"] * 60,
                           ci_paths.QUIET + ci_paths.SESSION_CAP + ci_paths.CORE_CAP + ci_paths.HOLD_CAP + 60)

    def test_must_fix_head_holds_the_shards_for_its_fix_push(self):
        # Owner 2026-12-18: on most PRs the critic's must-fix push cost a full Mac round; now it is the first one.
        head = "a" * 40
        bot = {"user": {"id": 41898282}}
        asked = bot | {"body": f"<!-- factory-review-requested:v1:{head} -->"}
        verdict = lambda v, sha=head: bot | {"body": f"Factory review (v1) {sha}\n\nVerdict: {v}\n"}  # noqa: E731
        failed = bot | {"body": f"No usable verdict.\n\n<!-- factory-review-failed:v1:{head} -->"}
        def run(states, timeline=()):
            clock, sleeps, pages = [0.0], [], iter(states)
            def gh(path):
                if path == "issues/7/timeline?per_page=100":
                    return [list(timeline)]
                self.assertEqual(path, "issues/7/comments?per_page=100")
                state = next(pages)
                if isinstance(state, Exception):
                    raise state
                return [state]
            def sleep(seconds):
                sleeps.append(seconds)
                clock[0] += seconds
            with patch.object(ci_paths, "gh", gh), patch("builtins.print"):
                ci_paths.hold("7", head, sleep, lambda: clock[0])
            return len(sleeps)
        polls = lambda seconds: seconds // ci_paths.POLL  # noqa: E731
        self.assertEqual(run([[]]), 0)  # Never asked (later heads, human PRs): no wait.
        self.assertEqual(run([[asked], [asked], [asked, verdict("clean")]]), 2)
        self.assertEqual(run([[asked], [asked, failed]]), 1)  # Critic failed: start ci-ios now.
        self.assertEqual(run([[asked]] * 300), polls(ci_paths.CRITIC_CAP))
        self.assertEqual(run([[asked, verdict("must-fix")]] * 300), polls(ci_paths.HOLD_CAP))  # The fix push cancels it.
        self.assertEqual(run([[asked, verdict("must-fix", "b" * 40)]] + [[asked]] * 300), polls(ci_paths.CRITIC_CAP))
        self.assertEqual(run([[verdict("must-fix") | {"user": {"id": 5}}]]), 0)  # Only the bot's verdict counts.
        self.assertEqual(run([ValueError("api")]), 0)
        # Option A: request not posted yet; Copilot's session ended 2 min ago (#409's request came 17.5 min late).
        ago = (datetime.now(timezone.utc) - timedelta(minutes=2)).strftime("%Y-%m-%dT%H:%M:%SZ")
        end = {"event": "copilot_work_finished_failure", "created_at": ago, "performed_via_github_app": {"id": 1143301}}
        self.assertEqual(run([[], [], [asked], [asked, verdict("clean")]], [end]), 3)
        self.assertEqual(run([[]] * 300, [end]), polls(ci_paths.GRACE - 120))  # Never asked: start ci-ios at GRACE.
        self.assertEqual(run([[]], [end | {"performed_via_github_app": {"id": 1}}]), 0)  # Not Copilot's session.
        step = next(s for s in load_workflow(WORKFLOWS / "ci.yml")["jobs"]["paths"]["steps"] if s.get("id") == "debounce")
        self.assertEqual(step["env"]["PR_HEAD"], "${{ github.event.pull_request.head.sha }}")

    def test_red_ci_core_keeps_the_shards_off_a_mac(self):
        # Owner 2026-12-18 Mac budget: 12 of 191 PR runs took a Mac with ci-core already red (171 Mac-min/day).
        clock = [0.0]
        def sleep(seconds):
            clock[0] += seconds
        def run(states, tmp, timeline=()):
            states = list(states)
            def gh(path):
                if path.startswith("issues/7/timeline"):
                    return [list(timeline)]
                self.assertEqual(path, "actions/runs/9/attempts/2/jobs?per_page=100")
                state = states.pop(0) if len(states) > 1 else states[0]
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
            # #409: Copilot read as working for 58.5 min while ci-core was already red. Known red stops the wait.
            clock[0] = 0.0
            self.assertEqual(run([("completed", "failure")], tmp, [self.event("copilot_work_started")]), "core=failed\n")
            self.assertEqual(clock[0], ci_paths.QUIET)
        job = load_workflow(WORKFLOWS / "ci.yml")["jobs"]
        for shard in ("ci-ios-test", "ci-ios-screens"):
            self.assertIn("needs.paths.outputs.core != 'failed'", job[shard]["if"])
        self.assertIn("needs.paths.outputs.screens != 'false'", job["ci-ios-screens"]["if"])
        self.assertNotIn("screens", job["ci-ios-test"]["if"])
