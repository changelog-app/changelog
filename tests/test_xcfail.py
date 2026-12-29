import io
import os
import sys
import tempfile
import textwrap
import unittest
import unittest.mock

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

    def setUp(self):
        self.enterContext(unittest.mock.patch.dict("os.environ", GITHUB_REF="refs/pull/1/merge"))  # Also when `main` runs these.

    def run_fake(self, tries, *lines, check=lambda: False, poll=0.05, record=None):
        out = io.StringIO()
        code = xcfail.run(tries, [sys.executable, "-c", FAKE, *lines], stdout=out, poll=poll, check=check, record=record)
        return code, out.getvalue()

    def test_without_fast_fail_every_failed_test_is_named_and_a_red_sibling_stops_nothing(self):
        # #679: four failures, one per 2-3 h round, because each round stopped at its first.
        def failed(test):
            return [f"/w/QuickLogUITests/A.swift:7: error: -[QuickLogUITests.QuickLogScreenshotTests {test}] : {test} is wrong",
                    CASE.format(test, "failed")] * 2
        record, out = os.path.join(self.enterContext(tempfile.TemporaryDirectory()), "failed"), io.StringIO()
        xcfail.report(record, out)
        self.assertEqual(out.getvalue(), "")  # Green shard.
        code, log = self.run_fake(2, *failed("testA"), CASE.format("testB", "failed"), CASE.format("testB", "passed"),
                                  CASE.format("testSkip", "started"), CASE.format("testSkip", "skipped"), *failed("testC"), CASE.format("testD", "passed"), check=lambda: True, record=record)
        self.assertEqual(code, 65)  # xcodebuild ran to its end.
        self.assertNotIn("::error", log)
        # Review of #712: GitHub keeps ten error annotations per step. Three red calls: still every name, seven assertions.
        self.run_fake(2, CASE.format("testCrash", "failed"), CASE.format("testCrash", "failed"), record=record)
        # An app that crashes at launch fails every test, 3 min each: five are enough.
        code, log = self.run_fake(2, *(line for i in range(5) for line in failed(f"test{i}")), "hang", record=record)
        self.assertEqual((code, log.splitlines()[-1]), (1, "5 tests failed; this shard stopped."))
        with unittest.mock.patch.dict("os.environ", GITHUB_REF="refs/heads/main"):
            # Old screen tests run only there (owner 2026-12-29): one repair gets all that fail.
            many = [line for i in range(12) for line in failed(f"test{i}")]
            self.assertEqual(self.run_fake(2, *many, record=record + "3")[0], 65)
            # Before the job's time limit, which would leave no list. The one it cut off didn't fail.
            cut = CASE.format("testCut", "started").replace(" (12.3 seconds)", "")
            with unittest.mock.patch.object(xcfail, "MAIN_LIMIT", 0):
                code, log = self.run_fake(2, *failed("testA"), cut, "hang", record=record + "4")
                self.assertEqual((code, log.splitlines()[-1]), (1, "Tests failed and the time is nearly up; this shard stopped."))
                self.assertIn("nearly up", self.run_fake(2, "hang", record=record + "4")[1])  # A later call: the clock and the list are the shard's.
        for name, count in (("3", 12), ("4", 1)):
            xcfail.report(record + name, listed := io.StringIO())
            self.assertEqual(listed.getvalue().splitlines()[0].count("QuickLogScreenshotTests."), count)
        self.run_fake(2, *failed("testLast"), record=record)
        # Review of #712: exit 65 is no full list when the runner left in the middle of a test, or no failure has a name.
        self.assertEqual(self.run_fake(2, *failed("testLast"), CASE.format("testGone", "started").replace(" (12.3 seconds)", ""),
                                       record=record)[0], 1)
        self.assertEqual(self.run_fake(2, "Testing failed: the build failed", record=record + "2")[0], 1)
        xcfail.report(record + "2", out)
        self.assertEqual(out.getvalue(), "")  # No empty list: it would hide a simulator failure.
        xcfail.report(record, out)
        summary, *notes = out.getvalue().splitlines()
        tests = ["testA", "testC", "testCrash", *(f"test{i}" for i in range(5)), "testLast", "testGone"]
        self.assertEqual(summary, f"::error::Tests failed: {', '.join('QuickLogScreenshotTests.' + t for t in tests)}.")
        self.assertEqual([note.split("title=")[1] for note in notes],
                         [f"QuickLogScreenshotTests.{t}::{t} is wrong" for t in tests if t not in ("testCrash", "testGone")][:7])

    def test_only_a_pull_request_without_an_earlier_red_round_stops_at_its_first_failure(self):
        env = {"GITHUB_EVENT_NAME": "pull_request", "GITHUB_HEAD_REF": "copilot/x", "GITHUB_RUN_ID": "9", "GITHUB_REPOSITORY": "o/r"}
        def ran(branch, run):
            return {"workflow_run": {"id": run, "head_branch": branch}}
        for test, screens, change, first in (
                ([], [], {}, True), ([ran("copilot/y", 8), {"workflow_run": None}], [ran("copilot/x", 9)], {}, True),
                ([], [ran("copilot/x", 8)], {}, False), ([ran("copilot/x", 8)], [], {}, False),
                ([], [ran("copilot/x", 9)], {"GITHUB_RUN_ATTEMPT": "2"}, False),  # Re-run of a red round.
                ([], [], {"GITHUB_EVENT_NAME": "workflow_dispatch", "GITHUB_HEAD_REF": ""}, False)):  # Main.
            with self.subTest(test=test, screens=screens, change=change), unittest.mock.patch.object(
                    xcfail, "api", side_effect=[{"artifacts": test}, {"artifacts": screens}]):
                self.assertIs(xcfail.first_round(env | change), first)
        with unittest.mock.patch.object(xcfail, "api", side_effect=ValueError("GitHub API error")):
            self.assertFalse(xcfail.first_round(env))  # Doubt: every test runs.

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

    def test_each_failing_test_gets_its_last_assertion_file_and_line(self):
        # Coordinator 2026-12-23: the repair note quoted "Fast fail: X failed" only; 6 of 21 red rounds repeated it.
        root = "/Users/runner/work/changelog/changelog"
        issue = (f"{root}/QuickLogUITests/AreaScreenshotTests.swift:{{}}: error: -[QuickLogUITests.QuickLogScreenshotTests "
                 "testTimersNight] : {}")
        with unittest.mock.patch.dict("os.environ", GITHUB_WORKSPACE=root):
            code, log = self.run_fake(
                2, issue.format(90, "first try"), CASE.format("testTimersNight", "failed"),
                issue.format(107, "XCTAssertFalse failed - Stop stayed. Visible: Today · Stop · 1:02:03"),
                CASE.format("testTimersNight", "failed"), "hang")
            self.assertEqual(code, 1)
            *_, note, fast = log.splitlines()
            self.assertEqual(note, "::error file=QuickLogUITests/AreaScreenshotTests.swift,line=107,"
                                   "title=QuickLogScreenshotTests.testTimersNight::XCTAssertFalse failed - Stop stayed. "
                                   "Visible: Today · Stop · 1:02:03")
            self.assertTrue(fast.startswith("::error::Fast fail: QuickLogScreenshotTests.testTimersNight"))
            code, log = self.run_fake(2, issue.format(90, "flaky"), CASE.format("testTimersNight", "failed"),
                                      CASE.format("testTimersNight", "passed"))
            self.assertNotIn("::error", log)  # Its retry passed: no evidence; the (fake) xcodebuild's code stands.
            self.assertEqual(code, 65)
        swift_testing = "✘ Test bottleAmount() recorded an issue at QuickLogTests.swift:42:5: Expectation failed: 1 == 2"
        code, log = self.run_fake(2, swift_testing, "✘ Test bottleAmount() failed after 0.1 seconds with 1 issue.")
        self.assertEqual(code, 65)  # xcodebuild's own failure verdict.
        self.assertIn("::error file=QuickLogTests.swift,line=42,title=bottleAmount::Expectation failed: 1 == 2", log)

    def test_thrown_error_keeps_its_subtree_labels_and_parameterized_issues_parse(self):
        # #585 run 51212354979: the note said "Could not place small" only; the subtree showed the widget's labels.
        root = "/Users/runner/work/changelog/changelog"
        thrown = [f"{root}/QuickLogUITests/WidgetScreenshotTests.swift:0: error: -[QuickLogUITests.WidgetScreenshotTests "
                  'testSyntheticWidgets] : failed: caught error: "Could not place small: practice diaper time',
                  "Attributes: Application, 0x111216580, pid: 6589, label: ' '", "Element subtree:",
                  " →Application, 0x111216580, pid: 6589, label: ' '",
                  "    Icon, 0x111217200, {{0.0, 0.0}, {0.0, 0.0}}, identifier: 'Maps', label: 'Maps'",
                  "    Other, 0x1112c4dc0, {{44.3, 113.3}, {18.0, 18.0}}, label: 'Practice. Last feed, just now.'",
                  "      StaticText, 0x1112c5040, {{65.3, 108.0}, {23.3, 28.3}}, label: 'just now'",
                  "    Other, 0x1112c5180, {{108.7, 113.3}, {18.0, 18.0}}, label: 'Last diaper, just now.'",
                  "      StaticText, 0x1112c5400, {{129.7, 108.0}, {23.3, 28.3}}, label: 'just now'",
                  "Query chain:", " →Find: Application 'com.apple.springboard'", '" Visible: Today · Practice',
                  "    t =   393.89s Tear Down",
                  "Test Case '-[QuickLogUITests.WidgetScreenshotTests testSyntheticWidgets]' failed (394.452 seconds)."]
        # #602 run 51221720242: a parameterized Swift Testing issue left only "exit code 65".
        swift_testing = ("✘ Test referenceRowsFitRectangle(locale:xxLarge:) recorded an issue with 2 arguments locale → "
                         '"en_US", xxLarge → true at NextFeedAccessoryFaceTests.swift:111:5: Expectation failed: '
                         "size.width > 80 && size.width <= rectangle.width")
        with unittest.mock.patch.dict("os.environ", GITHUB_WORKSPACE=root):
            code, log = self.run_fake(2, swift_testing, *thrown)
        self.assertEqual(code, 65)
        self.assertIn("::error file=NextFeedAccessoryFaceTests.swift,line=111,title=referenceRowsFitRectangle::"
                      "Expectation failed: size.width > 80 && size.width <= rectangle.width\n", log)
        self.assertIn("::error file=QuickLogUITests/WidgetScreenshotTests.swift,line=0,title=WidgetScreenshotTests."
                      'testSyntheticWidgets::failed: caught error: "Could not place small: practice diaper time Subtree: '
                      "Practice. Last feed, just now. | just now | Last diaper, just now. Visible: Today · Practice\n", log)

    def test_a_failed_python_test_is_named_with_its_file(self):
        # #836: ci-core said only "Process completed with exit code 1".
        root = os.path.realpath(self.enterContext(tempfile.TemporaryDirectory()))
        os.mkdir(f"{root}/tests")
        with open(f"{root}/tests/test_red.py", "w", encoding="utf-8") as out:
            out.write(textwrap.dedent("""
                import json, unittest
                class RedTests(unittest.TestCase):
                    def check(self, found):
                        self.assertEqual(found, [1], "why\\nmore")
                    def test_helper(self):
                        \"\"\"What it checks.\"\"\"
                        self.check([2])
                    def test_parts(self):
                        for part in "ab":
                            with self.subTest(part=part):
                                self.fail(part)
                    def test_error(self):
                        try:
                            json.loads("{")
                        except ValueError:
                            raise KeyError("later")
                    def test_green(self):
                        print("Test Case '-[A testB]' failed (1.0 seconds).\\n" * 9)
            """))
        with open(f"{root}/tests/test_gone.py", "w", encoding="utf-8") as out:
            out.write("import nothing_there")
        with unittest.mock.patch.dict("os.environ", GITHUB_WORKSPACE=root):
            out = io.StringIO()
            code = xcfail.run(99, [sys.executable, "-m", "unittest", "discover", "-s", f"{root}/tests", "-v"], stdout=out)
        self.assertEqual(code, 1)
        self.assertEqual(sorted(line for line in out.getvalue().splitlines() if line.startswith("::error")), [
            "::error file=tests,line=1,title=_FailedTest.test_gone::ImportError: Failed to import test module: test_gone",
            "::error file=tests/test_red.py,line=12,title=RedTests.test_parts::AssertionError: a",
            "::error file=tests/test_red.py,line=15,title=RedTests.test_error::json.decoder.JSONDecodeError: Expecting property "
            "name enclosed in double quotes: line 1 column 2 (char 1)",
            "::error file=tests/test_red.py,line=5,title=RedTests.test_helper::AssertionError: Lists differ: [2] != [1]"])

    def test_evidence_escapes_commands_and_bounds_the_message(self):
        note = xcfail.evidence("A.test,b", "/elsewhere/X.swift", "7", "line1\nline2 100%" + "x" * 2000, root="/w")
        self.assertTrue(note.startswith("::error file=X.swift,line=7,title=A.test%2Cb::line1%0Aline2 100%25x"))
        self.assertEqual(note.count("\n"), 1)
        self.assertLess(len(note), 1000)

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
        # One function runs them all (tests/test_ci_ios.py: which passes, how often). Merge groups only compile.
        [line] = runs
        self.assertIn('python3 -I "$xcfail" "$attempts" ', line)

    def test_ci_core_names_its_failed_tests(self):
        from tests.test_assignment_isolation import WORKFLOWS, load_workflow

        [step] = [s for s in load_workflow(WORKFLOWS / "ci.yml")["jobs"]["ci-core"]["steps"] if s.get("name") == "Build and test Core"]
        runs = [line for line in step["run"].splitlines() if "swift test" in line or "unittest" in line]
        self.assertEqual([line.split(" ")[:5] for line in runs],
                         [["python3", "-I", "scripts/xcfail.py", "99", tool] for tool in ("swift", "python3")])
