import io
import sys
import textwrap
import unittest

from scripts import xcfail

# A stand-in xcodebuild: prints each line, then keeps running until SIGINT (exit 130), like a long test run.
FAKE = textwrap.dedent("""
    import signal, sys, time
    signal.signal(signal.SIGINT, lambda *_: (print("** TEST INTERRUPTED **", flush=True), sys.exit(130)))
    for line in sys.argv[1:]:
        print(line, flush=True)
    if sys.argv[1:] and sys.argv[-1] == "hang":
        time.sleep(60)
    sys.exit(65 if any("failed" in a for a in sys.argv[1:]) else 0)
""")
CASE = "Test Case '-[QuickLogUITests.QuickLogScreenshotTests {}]' {} (12.3 seconds)."


class FastFailTests(unittest.TestCase):
    """Coordinator 2026-12-19 (owner test-time plan, step 1): stop at a test's last failed attempt."""

    def run_fake(self, tries, *lines, check=lambda: False, poll=0.05):
        out = io.StringIO()
        code = xcfail.run(tries, [sys.executable, "-c", FAKE, *lines], stdout=out, poll=poll, check=check)
        return code, out.getvalue()

    def test_stops_when_a_test_fails_its_retry_and_names_it(self):
        code, log = self.run_fake(2, CASE.format("testSyntheticQuickLog", "failed"),
                                  CASE.format("testSyntheticQuickLog", "failed"), "hang")
        self.assertEqual(code, 1)
        self.assertIn("** TEST INTERRUPTED **", log)  # SIGINT: xcodebuild finalizes the partial result bundle.
        self.assertTrue(log.endswith("::error::Fast fail: QuickLogScreenshotTests.testSyntheticQuickLog failed all 2 "
                                     "attempts; this shard stopped.\n"), log)

    def test_a_passing_retry_or_other_tests_failing_once_keep_running(self):
        code, log = self.run_fake(2, CASE.format("testA", "failed"), CASE.format("testA", "passed"),
                                  CASE.format("testB", "failed"))
        self.assertEqual(code, 65)  # xcodebuild's own verdict stands.
        self.assertNotIn("Fast fail", log)
        self.assertEqual(self.run_fake(2, CASE.format("testA", "passed"))[0], 0)

    def test_single_attempt_pass_stops_at_first_failure(self):
        code, log = self.run_fake(1, CASE.format("testSyntheticWidgets", "failed"), "hang")
        self.assertEqual(code, 1)
        self.assertIn("Fast fail: QuickLogScreenshotTests.testSyntheticWidgets failed; this shard stopped.", log)

    def test_stops_once_the_sibling_shard_failed(self):
        code, log = self.run_fake(2, CASE.format("testA", "passed"), "hang", check=lambda: True)
        self.assertEqual(code, 1)
        self.assertIn("Fast fail: the sibling shard failed first; this shard stopped.", log)

    def test_sibling_check_reads_only_this_run_attempt_and_fails_open(self):
        env = {"SHARD": "test", "GITHUB_RUN_ID": "9", "GITHUB_RUN_ATTEMPT": "2", "GITHUB_REPOSITORY": "o/r"}
        calls = []
        def fake(args, **_):
            calls.append(args)
            return type("R", (), {"returncode": 0, "stdout": '{"jobs": [{"name": "ci-ios-screens", "conclusion": "failure"}]}'})
        original = xcfail.subprocess.run
        xcfail.subprocess.run = fake
        try:
            self.assertTrue(xcfail.sibling_failed(env))
            self.assertEqual(calls[0][-1], "repos/o/r/actions/runs/9/attempts/2/jobs?per_page=100")
            self.assertFalse(xcfail.sibling_failed(env | {"SHARD": "screens"}))  # Its sibling is ci-ios-test.
            self.assertFalse(xcfail.sibling_failed({}))  # Local run: no API call.
        finally:
            xcfail.subprocess.run = original
        self.assertEqual(len(calls), 2)

    def test_every_xcodebuild_test_run_in_ci_ios_goes_through_fast_fail(self):
        from pathlib import Path

        script = (Path(__file__).resolve().parents[1] / "scripts/ci-ios.sh").read_text()
        runs = [line for line in script.splitlines()
                if 'xcodebuild "${build_args[@]}"' in line and "build-for-testing" not in line]
        # Test shard unit then UI; screens' lock faces, PR area share, dark-AX, shared dark pass, contrast, widgets. Merge groups
        # only compile.
        self.assertEqual(len(runs), 8)
        for line in runs:
            self.assertIn('python3 -I "$xcfail" ', line)
        self.assertEqual(sum('"$xcfail" 1 ' in line for line in runs), 1)  # Unretried: widgets.
