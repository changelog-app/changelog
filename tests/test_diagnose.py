from datetime import datetime, timezone
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from scripts.factory import diagnose as d
from tests.test_assignment_isolation import WORKFLOWS, load_workflow

REPO, HEAD = "example/factory", "a" * 40
BOT = {"id": 41898282, "login": "github-actions[bot]"}
TEXT = (f"Factory diagnosis (v1) {HEAD}\n\nRoot cause:\n\n- `cannot find 'commit' in scope`: App/QuickLogStore+Commit.swift"
        " is missing from CoreAppTests.\n\nFix:\n\n- project.yml:100: add `- App/QuickLogStore+Commit.swift`\n\n"
        "Check:\n\n- ci-ios builds CoreAppTests\n")


def comment(body, at="2026-12-16T06:00:00Z", user=BOT):
    return {"user": user, "body": body, "created_at": at, "updated_at": at,
            "html_url": f"https://github.com/{REPO}/pull/7#issuecomment-9"}


class DiagnoseTests(unittest.TestCase):
    def test_green_needs_every_required_ci_run_passed_from_the_ci_app(self):
        ok = {"app": {"id": 15368}, "status": "completed", "conclusion": "success"}
        core, ios = ok | {"name": "ci-core"}, ok | {"name": "ci-ios"}
        for runs, green in (
            ([core, ios], True),
            ([core, ios | {"conclusion": "skipped"}], True),  # Factory-only paths skip ci-ios.
            ([core | {"conclusion": "skipped"}, ios], False),
            ([core, ios | {"status": "in_progress", "conclusion": None}], False),
            ([core, ios | {"conclusion": "failure"}], False),
            ([core], False),
            ([core, ios | {"app": {"id": 99}}], False),  # Same name, other app: not CI.
            # #553 1e94dfb 2026-12-22: a close/reopen leaves old suites' red runs; the newest run per check decides.
            ([core, ios | {"id": 1, "conclusion": "failure"}, ios | {"id": 2}], True),
            ([core, ios | {"id": 2, "status": "in_progress", "conclusion": None}, ios | {"id": 1}], False),
        ):
            with self.subTest(runs=runs), patch.object(d, "read", return_value=json.dumps([{"check_runs": runs}])):
                self.assertEqual(d.green(REPO, HEAD), green)

    def test_diagnosis_needs_root_cause_fix_and_check(self):
        self.assertTrue(d.valid(TEXT, HEAD))
        for broken in (TEXT.replace(HEAD, "b" * 40), TEXT.replace("Check:", "Notes:"),
                       TEXT[:TEXT.index("Fix:")] + "Fix:\n\n\nCheck:\n- ci-ios", TEXT[:TEXT.index("Check:")],
                       TEXT.replace("is missing", "is missing, ask @kivarsha")):
            self.assertFalse(d.valid(broken, HEAD), broken)
        self.assertTrue(d.valid(TEXT.replace("is missing", "is missing (`@MainActor`)"), HEAD))
        for label in ("Fix (all in `QuickLogUITests/CareTimesEvidence.swift`):", "**Fix:**", "### Fix"):  # #631: deleted.
            self.assertTrue(d.valid(TEXT.replace("\nFix:", f"\n{label}"), HEAD), label)
        self.assertFalse(d.valid(TEXT.replace("\nFix:", "\nFixes:"), HEAD))

    def test_state_is_one_request_then_ready_failed_or_timed_out(self):
        now = datetime(2026, 12, 16, 6, 10, tzinfo=timezone.utc)
        ask = comment(d.REQUEST.format(HEAD))
        self.assertEqual(d.state([], now), "none")
        self.assertEqual(d.state([ask], now), "pending")
        self.assertEqual(d.state([ask], now + d.WAIT), "failed")
        self.assertEqual(d.state([ask, comment(TEXT)], now + d.WAIT), "ready")
        self.assertEqual(d.state([ask, comment(TEXT, user={"id": 5})], now), "pending")
        self.assertEqual(d.state([ask, comment(f"x\n\n<!-- factory-diagnose-failed:v1:{HEAD} -->")], now), "failed")
        failed = [ask, comment(f"x\n\n<!-- factory-diagnose-failed:v1:{HEAD} -->")]
        with patch.object(d, "failures", return_value=[]):
            self.assertEqual([d.again(c, REPO, HEAD) for c in ([], [ask, comment(TEXT)], failed, failed * 2, failed * 3)],
                             [False, False, True, True, False])
        self.assertEqual(d.state([*failed, ask], now), "pending")  # The old failure doesn't answer the new request.
        self.assertEqual(d.diagnosis([ask, comment(TEXT)], HEAD), f"https://github.com/{REPO}/pull/7#issuecomment-9")

    def test_another_failing_test_after_a_fix_that_worked_gets_its_own_diagnosis(self):
        # #679: the fix for testSettingsLight worked, testPracticeLight failed next, and the PR stalled for good.
        ask, told, new = comment(d.REQUEST.format(HEAD)), comment(TEXT), "b" * 40
        def fast(test):
            return [({"id": 1}, [{"message": "Process completed with exit code 1."},
                                 {"message": f"Fast fail: QuickLogScreenshotTests.{test} failed all 2 attempts; this shard stopped."}])]
        first, second, unnamed = fast("testSettingsLight"), fast("testPracticeLight"), [({"id": 1}, [{"message": "Build failed"}])]
        for comments, head, before, now, due in (([ask, told], new, first, second, True),
                                                 ([ask, told], new, first, first, False),
                                                 ([ask, told], new, first, first + second, False),
                                                 ([ask, told], new, first + second, second, True),  # One of two fixed.
                                                 ([ask, told], HEAD, second, second, False),
                                                 ([ask, told], new, first, unnamed, False),
                                                 ([ask, told], new, unnamed, second, False),  # Might be the same one.
                                                 ([ask, ask, ask, told], new, first, second, False)):
            with self.subTest(asked=len(comments) - 1, head=head[0], before=before, now=now), \
                    patch.object(d, "failures", side_effect=lambda _, sha: now if sha == new else before):
                self.assertEqual(d.again(comments, REPO, head), due)
        # Review of #712: Swift Testing names have no `test` prefix; one of two fixed is progress.
        def listed(*names):
            return [({"id": 1}, [{"message": f"Tests failed: {', '.join(names)}."}, {"title": names[0], "message": "wrong"}])]
        with patch.object(d, "failures", side_effect=lambda _, sha: listed("invalidAmount") if sha == new else listed(
                "storedUnit", "invalidAmount")):
            self.assertTrue(d.again([ask, told], REPO, new))
        for unnamed in ("Fast fail: ci-ios-test failed first; this shard stopped.", "Tests failed: ."):
            self.assertEqual(d.failed_tests([{"message": unnamed}]), set())

    def test_limits_count_from_the_bots_restart_note(self):
        ask, new = comment(d.REQUEST.format(HEAD)), "b" * 40
        note = comment("Restarted.\n\n" + d.RESTART.format(HEAD))
        self.assertEqual(d.since_restart([ask, ask, ask, note, ask]), (HEAD, note["created_at"], [ask]))
        for forged in (note | {"user": {"id": 5}}, note | {"updated_at": "edited"}, comment(note["body"] + " x")):
            self.assertEqual(d.since_restart([ask, forged]), (None, "", [ask, forged]))
        self.assertEqual(d.state(d.since_restart([ask, comment(TEXT), note])[-1]), "none")

    def test_collect_binds_head_and_writes_full_logs_ui_trees_and_the_diff(self):
        log = "\n".join(["\x1b[36;1mCompileSwift\x1b[0m " + "x" * 2_000] * 20 + ["App/QuickLogStore.swift:197:24: error: first", "tail"])
        job = {"app": {"id": 15368}, "status": "completed", "conclusion": "failure"}
        runs = [{"check_runs": [
            job | {"id": 11, "name": "ci-ios-test", "details_url": f"https://github.com/{REPO}/actions/runs/51/job/11"},
            job | {"id": 14, "name": "ci-ios"},  # Gate.
            job | {"id": 12, "name": "ci-core", "conclusion": "success"},
            job | {"id": 13, "name": "ci-ios", "app": {"id": 99}}]}]
        def api(path, **_):
            if "/annotations" in path:
                return [{"annotation_level": "failure", "path": "App/QuickLogStore.swift", "start_line": 197, "message": "first"}]
            return [{"filename": "App/New.swift", "status": "added", "patch": "@@ -0,0 +1 @@\n+extension New {}"},
                    {"filename": "App/icon.png", "status": "modified"}]
        here = os.getcwd()
        with tempfile.TemporaryDirectory() as tmp, patch.object(d, "api", api), patch.object(d, "run") as run, \
                patch.object(d, "read", lambda *args: json.dumps(runs) if "check-runs?" in args[-1] else log), \
                patch.object(d, "pull", return_value={"title": "Synthetic"}) as pull, \
                patch.dict(os.environ, GITHUB_REPOSITORY=REPO, PR_NUMBER="7", HEAD_SHA=HEAD, GITHUB_OUTPUT=f"{tmp}/out"):
            self.addCleanup(os.chdir, here)
            os.chdir(tmp)
            d.collect()
            out, prompt = {p.name: p.read_text() for p in Path("evidence").iterdir()}, Path("out").read_text()
            pull.assert_called_once_with(REPO, 7, HEAD)
            runs[0]["check_runs"][0]["conclusion"] = "success"
            with self.assertRaises(ValueError):
                d.collect()
            os.chdir(here)
        self.assertEqual(sorted(out), ["ci-ios-test.log", "pr.diff"])  # The gate mirrors its shard.
        self.assertIn(f"Head SHA: {HEAD}", prompt)
        self.assertIn("Job ci-ios-test: failure\n- App/QuickLogStore.swift:197: first", prompt)
        self.assertTrue(out["ci-ios-test.log"].endswith("197:24: error: first\ntail"))  # Whole, however long.
        self.assertNotIn("\x1b", out["ci-ios-test.log"])
        self.assertIn("+extension New {}", out["pr.diff"])
        self.assertIn("App/icon.png [modified]\nno patch", out["pr.diff"])
        self.assertEqual(run.call_args.args, ("run", "download", "51", "--repo", REPO, "--name", "ci-ios-failure",
                                              "--dir", "evidence/ci-ios-test-ui"))

    def test_the_pull_requests_files_are_only_packed_never_run(self):
        # The upload action follows links, so one in the PR could publish a file of the runner.
        steps = load_workflow(WORKFLOWS / "factory-diagnose.lock.yml")["jobs"]["collect"]["steps"]
        [at] = [i for i, step in enumerate(steps) if (step.get("with") or {}).get("ref") == "${{ inputs.head_sha }}"]
        self.assertEqual(steps[at]["with"]["path"], "evidence/repo")
        self.assertEqual([step.get("run") or step["uses"].split("@")[0] for step in steps[at + 1:]],
                         ["find evidence -type l -delete", "actions/upload-artifact"])

    def test_code_blocks_sub_bullets_and_unknown_are_answers(self):
        named = (f"Factory diagnosis (v1) {HEAD}\n\nRoot cause:\n- `WidgetScreenshotTests.swift:114` cannot find the "
                 "Practice header.\n\nFix:\n- `Widgets/ChangelogWidget.swift`, in the empty branch of `content`:\n"
                 "%s\n\nCheck:\n- Rerun `testSyntheticWidgets`.\n  - Expect the Practice header.")
        footer = "\n\n> Generated by [Factory diagnose](https://example.com/run) · model@1\n\n<!-- gh-aw-execution: {} -->"
        for fix in ("  - Show `Text(\"Practice\")`.\n  - Remove the combined element.",  # #427, deleted 12-19.
                    "\n```swift\n@State private var shown = false\nif !shown { app.launch() }\n```",  # #684 run 51579654016.
                    # #679 run 51547580956: the agent has no checkout; Copilot has.
                    "- unknown: need `App/EstimateGapStrip.swift` and the failure-time accessibility hierarchy."):
            with self.subTest(fix):
                self.assertTrue(d.valid(named % fix, HEAD))
                self.assertTrue(d.valid(named % fix + footer, HEAD))
        for fix in ("  - Ask @kivarsha.", "```swift\nlet a = 1\n```\nThen @copilot runs it.", "```swift\n@State var open"):
            with self.subTest(fix):
                self.assertFalse(d.valid(named % fix, HEAD))

    def test_verify_keeps_a_valid_diagnosis_and_deletes_a_malformed_one(self):
        calls = []
        def run(*args, **kwargs):
            calls.append((args, kwargs.get("input_data")))
        for body, kept in ((TEXT, True), (TEXT.replace("Check:", "Notes:"), False)):
            calls.clear()
            reply = {"user": BOT, "issue_url": f"https://api.github.com/repos/{REPO}/issues/7", "body": body}
            with patch.object(d, "api", return_value=reply), patch.object(d, "run", run), \
                    patch.dict(os.environ, GITHUB_REPOSITORY=REPO, PR_NUMBER="7", HEAD_SHA=HEAD, COMMENT_ID="5"):
                self.assertEqual(d.verify(), 0 if kept else 1)
            self.assertEqual(bool(calls), not kept)
            if not kept:
                self.assertEqual(calls[0][0][:3], ("api", "--method", "DELETE"))
                self.assertIn(f"<!-- factory-diagnose-failed:v1:{HEAD} -->", calls[1][1])
        with patch.object(d, "run", run), patch.dict(os.environ, GITHUB_REPOSITORY=REPO, PR_NUMBER="7",
                                                      HEAD_SHA=HEAD, COMMENT_ID=""):
            self.assertEqual(d.verify(), 1)  # Agent posted nothing: failed marker, PR stalls as before.


if __name__ == "__main__":
    unittest.main()
