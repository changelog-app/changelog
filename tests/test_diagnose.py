from datetime import datetime, timezone
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from scripts.factory import diagnose as d

REPO, HEAD = "example/factory", "a" * 40
BOT = {"id": 41898282, "login": "github-actions[bot]"}
TEXT = (f"Factory diagnosis (v1) {HEAD}\n\nRoot cause:\n\n- `cannot find 'commit' in scope`: App/QuickLogStore+Commit.swift"
        " is missing from CoreAppTests.\n\nFix:\n\n- project.yml:100: add `- App/QuickLogStore+Commit.swift`\n\n"
        "Check:\n\n- ci-ios builds CoreAppTests\n")


def comment(body, at="2026-12-16T06:00:00Z", user=BOT):
    return {"user": user, "body": body, "created_at": at, "updated_at": at,
            "html_url": f"https://github.com/{REPO}/pull/7#issuecomment-9"}


class DiagnoseTests(unittest.TestCase):
    def test_diagnosis_needs_root_cause_a_named_fix_and_a_check(self):
        self.assertTrue(d.valid(TEXT, HEAD))
        for broken in (TEXT.replace(HEAD, "b" * 40), TEXT.replace("Check:", "Notes:"),
                       TEXT.replace("- project.yml:100: add", "- unknown: log was empty;"),
                       TEXT.replace("is missing", "is missing, ask @kivarsha")):
            self.assertFalse(d.valid(broken, HEAD), broken)
        self.assertTrue(d.valid(TEXT.replace("is missing", "is missing (`@MainActor`)"), HEAD))

    def test_state_is_one_request_then_ready_failed_or_timed_out(self):
        now = datetime(2026, 12, 16, 6, 10, tzinfo=timezone.utc)
        ask = comment(d.REQUEST.format(HEAD))
        self.assertEqual(d.state([], now), "none")
        self.assertEqual(d.state([ask], now), "pending")
        self.assertEqual(d.state([ask], now + d.WAIT), "failed")
        self.assertEqual(d.state([ask, comment(TEXT)], now + d.WAIT), "ready")
        self.assertEqual(d.state([ask, comment(TEXT, user={"id": 5})], now), "pending")
        self.assertEqual(d.state([ask, comment(f"x\n\n<!-- factory-diagnose-failed:v1:{HEAD} -->")], now), "failed")
        self.assertEqual(d.diagnosis([ask, comment(TEXT)], HEAD), f"https://github.com/{REPO}/pull/7#issuecomment-9")

    def test_collect_binds_head_and_sends_errors_annotations_and_named_files(self):
        log = "\n".join([
            "2026-12-16T06:01:00.0000000Z \x1b[36;1m  echo error: not a real one\x1b[0m",
            "2026-12-16T06:01:01.0000000Z CompileSwift App/QuickLogStore.swift",
            "2026-12-16T06:01:02.0000000Z /Users/runner/work/changelog/changelog/App/QuickLogStore.swift:197:24: "
            "error: cannot find 'commit' in scope",
            "2026-12-16T06:01:03.0000000Z ** BUILD FAILED **"])
        runs = [{"check_runs": [
            {"id": 11, "name": "ci-ios", "app": {"id": 15368}, "status": "completed", "conclusion": "failure"},
            {"id": 12, "name": "ci-core", "app": {"id": 15368}, "status": "completed", "conclusion": "success"},
            {"id": 13, "name": "ci-ios", "app": {"id": 99}, "status": "completed", "conclusion": "failure"}]}]
        files = {"project.yml": "targets:\n  CoreAppTests:\n    sources:\n      - App/QuickLogStore.swift\n",
                 "App/QuickLogStore.swift": "let result = await commit(\n"}
        def read(*args):
            path = args[-1]
            if "check-runs?" in path:
                return json.dumps(runs)
            if path.endswith("/actions/jobs/11/logs"):
                return log
            name = path.split("/contents/")[1].split("?")[0]
            if name not in files:
                raise d.GitHubOperationError("HTTP 404")
            return files[name]
        def api(path, **_):
            if "/annotations" in path:
                return [{"annotation_level": "failure", "path": "App/QuickLogStore.swift", "start_line": 197,
                         "message": "cannot find 'commit' in scope"}]
            return [{"filename": "App/QuickLogStore+Commit.swift", "status": "added", "additions": 9, "deletions": 0,
                     "patch": "@@ -0,0 +1 @@\n+extension QuickLogStore {}"}]
        with tempfile.TemporaryDirectory() as tmp, patch.object(d, "read", read), patch.object(d, "api", api), \
                patch.object(d, "pull", return_value={"title": "Synthetic"}) as pull, \
                patch.dict(os.environ, GITHUB_REPOSITORY=REPO, PR_NUMBER="7", HEAD_SHA=HEAD,
                           GITHUB_OUTPUT=f"{tmp}/out"):
            d.collect()
            out = Path(tmp, "out").read_text()
            pull.assert_called_once_with(REPO, 7, HEAD)
            runs[0]["check_runs"][0]["conclusion"] = "success"
            with self.assertRaises(ValueError):
                d.collect()
        self.assertIn(f"Head SHA: {HEAD}", out)
        self.assertIn("Job ci-ios: failure\nAnnotations:\n- App/QuickLogStore.swift:197: cannot find 'commit' in scope", out)
        self.assertIn("App/QuickLogStore.swift:197:24: error: cannot find 'commit' in scope", out)
        self.assertNotIn("not a real one", out)
        self.assertNotIn("\x1b", out)
        self.assertIn("--- project.yml (numbered)\n1: targets:", out)
        self.assertIn("--- App/QuickLogStore.swift (numbered)\n1: let result = await commit(", out)
        self.assertIn("+extension QuickLogStore {}", out)

    def test_excerpt_keeps_a_long_assertion_line_whole(self):
        # #296 run 49744149074: the colour list sat past character 300 of the XCTest failure line.
        line = ("/Users/runner/work/changelog/changelog/QuickLogUITests/EstimateScreens.swift:74: error: -[QuickLogUITests."
                "QuickLogScreenshotTests testSyntheticQuickLogIncreasedContrast] : XCTAssertGreaterThan failed: (\"0\") is "
                "not greater than (\"8\") - quick-log-contrast-light-1 missing the textSecondary stroke 62513C; strip holds "
                "FFF8EC×4579")
        self.assertGreater(len(line), 300)
        self.assertIn("strip holds FFF8EC×4579", d.excerpt("2026-12-16T08:09:00.0000000Z " + line))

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
