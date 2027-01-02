import base64
import contextlib
from datetime import datetime, timedelta, timezone
import io
import itertools
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock
import zipfile

from scripts import mac_builder
from tests.test_assignment_isolation import WORKFLOWS, load_workflow


TITLE, TEXT = "feat(widget): one diaper button", "## Change\n\nOne button (Mixed) & no menu, `AppStorage` keeps it."


def setUpModule():  # Nothing else waits for a Mac, but where a test says so.
    unittest.enterModuleContext(mock.patch("scripts.factory.assignment.finishing", return_value=("", [])))


def comment(user, body, created, updated=None):
    return {"user": {"id": user}, "body": body, "created_at": created, "updated_at": updated or created}


def untouched(path):
    """An issue or pull request nobody closed, parked or halted."""
    return {"number": int(path.split("/")[1]), "state": "open", "labels": [{"name": "bug"}]}


class MacBuilderTests(unittest.TestCase):
    def test_brief_takes_the_newest_plan_and_owner_decisions_of_that_time_only(self):
        bot, owner = mac_builder.BOT, mac_builder.OWNER
        comments = [
            comment(bot, "Factory plan (v1)\nold", "2026-12-01T00:00:00Z"),
            comment(owner, "went into the new plan", "2026-12-01T12:00:00Z"),
            comment(owner, "written while it was planned", "2026-12-01T23:15:00Z"),
            comment(bot, "Factory plan (v1)\nnew", "2026-12-02T00:00:00Z"),
            comment(7, "Factory plan (v1)\nfake", "2026-12-03T00:00:00Z"),
            comment(7, "do this instead", "2026-12-03T00:00:00Z"),
            comment(owner, "/replan", "2026-12-03T00:00:00Z"),
            comment(owner, "Coordinator: on hold.", "2026-12-03T00:00:00Z"),
            comment(owner, "keep it small", "2026-12-03T00:00:00Z"),
            comment(owner, "edited later", "2026-12-03T00:00:00Z", "2026-12-09T00:00:00Z"),
            comment(owner, "it shipped like this", "2026-12-08T00:00:00Z"),
        ]
        self.assertEqual(mac_builder.plan_and_decisions(comments, "2026-12-05T00:00:00Z"), ("Factory plan (v1)\nnew", ["written while it was planned", "keep it small"]))
        with self.assertRaises(SystemExit):
            mac_builder.plan_and_decisions(comments, "2026-12-01T00:00:00Z")

    def test_saved_files_with_the_key_are_deleted(self):
        key = "github_pat_" + "a1B2c3" * 8
        with tempfile.TemporaryDirectory() as root, mock.patch.object(mac_builder, "update"):
            for text in (key.encode(), *(base64.b64encode(b"x" * n + key.encode() + b"tail") for n in range(3))):
                save = Path(root) / "save"
                (save / "logs").mkdir(parents=True)
                (save / "logs/a.log").write_bytes(b"clean")
                mac_builder.scrub(save, key)
                (save / "logs/a.log").write_bytes(b"before " + text)
                with self.assertRaises(SystemExit):
                    mac_builder.scrub(save, key)
                self.assertFalse(save.exists())

    def test_saved_work_is_a_searched_copy_and_leaves_the_agents_git_alone(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            app, save, out = root / "app", root / "save", root / "out"
            (save / "logs").mkdir(parents=True)

            def git(*args):
                return subprocess.run(["git", "-C", app, "-c", "user.name=t", "-c", "user.email=t@example.com", *args],
                                      check=True, capture_output=True, text=True).stdout
            subprocess.run(["git", "init", "-q", app], check=True)
            git("commit", "-q", "--allow-empty", "-m", "base")
            git("read-tree", "HEAD")
            (app / "New.swift").write_text("let new = 1\n")
            (app / ".git/index.lock").touch()
            with mock.patch.multiple(mac_builder, ROOT=root, APP=app, SAVE=save, OUT=out, STATE=root / "state.json"):
                (save / "pull-request.md").write_text(TITLE)
                mac_builder.save("the-key")
                self.assertIn("+let new = 1", (out / "change.patch").read_text())
                self.assertIn("saved", json.loads((out / "state.json").read_text()))
                self.assertEqual((out / "pull-request.md").read_text(), TITLE)  # `push` takes both from here.
                (save / "logs/late.log").write_text("the-key")
                self.assertFalse((out / "logs/late.log").exists())
                with self.assertRaises(SystemExit):
                    mac_builder.save("the-key")
                self.assertFalse((out / "logs/late.log").exists() or (root / "new").exists())
            self.assertEqual(git("--no-optional-locks", "status", "--short"), "?? New.swift\n")

    def test_a_test_counts_only_when_it_ran_and_a_look_leaves_no_trace(self):
        ran, given = [], {}

        def sh(*command, env=None, **_):
            ran.extend(command)
            given.update(env or {})
            if command[0] == "xcodebuild":
                ran.extend(path.name for path in (app / "QuickLogUITests").iterdir())
            if "test-without-building" in command:  # QATour saves its pictures itself.
                tour = Path(env["TEST_RUNNER_QA_TOUR_DIR"])
                tour.mkdir()
                for name in ("light-redacted.png", "manifest.json"):
                    (tour / name).touch()
            if "export" in command:
                (root / "shots").mkdir()
                (root / "shots/manifest.json").write_text(json.dumps([{"attachments": [
                    {"exportedFileName": "1.png", "suggestedHumanReadableName": "timeline-light-1_0_ABC-1.png"},
                    {"exportedFileName": "2.txt", "suggestedHumanReadableName": "failure-ui-tree_0_ABC-2.txt"}]}, {"attachments": [
                        {"exportedFileName": "3.png", "suggestedHumanReadableName": "failure-screen.png"}]}]))
        with tempfile.TemporaryDirectory() as folder:
            root, app = Path(folder), Path(folder) / "app"
            for path in ("QuickLogUITests", "AppTests"):
                (app / path).mkdir(parents=True)
            (app / "AppTests/Volumes.swift").write_text("@Suite(.serialized)\nstruct VolumeTests {\n}\n#if DEBUG\n  extension RingTests {\n// struct OldTests\n")
            own = root / "own.swift"
            own.touch()
            (app / "QuickLogUITests/A.swift").write_text("final class A: XCTestCase {\n  func testB() throws {\n  }\n  func testQuickLogEditor() throws {\n")
            (app / "Packages/Core/Tests").mkdir(parents=True)
            (app / "Packages/Core/Tests/Sync.swift").write_text("struct SyncTests {\n}\n")

            def proven(command, *names, linted="old", failing="", changed=(), **counts):
                ran.clear()
                mac_builder.update(passed={"lint": linted}, phone="phone")

                def run(*command, **options):
                    sh(*command, **options)
                    if command[0] == failing:
                        raise SystemExit(1)
                with contextlib.suppress(SystemExit), contextlib.redirect_stdout(io.StringIO()), mock.patch.multiple(
                        mac_builder, ROOT=root, APP=app, SAVE=root, sh=run, tree=lambda *_: "now", changed=lambda: changed, added=lambda: {"A/testB", "A/testQuickLogEditor"},
                        read=lambda *command, **_: "AppTests/Volumes.swift\nAppTests/Gone.swift\nPackages/Core/Tests/Sync.swift" if command[0] == "git" else json.dumps({"passedTests": 1} | counts)):
                    command(*names)
                return [name for name, mark in mac_builder.load()["passed"].items() if mark == "now"]
            with mock.patch.multiple(mac_builder, ROOT=root, STATE=root / "state.json"):
                for names in ([], ["Timeline"], ["A", "A/testB"], ["A/testB()"], ["B/testB"]):  # All of them, or a name that would run nothing.
                    self.assertEqual((proven(mac_builder.ui, *names), ran), ([], []))
                self.assertEqual((proven(mac_builder.ui, "A/testB", changed=[".github/agent-qa/areas.json"]), ran), ([], []))  # #838
                self.assertEqual(proven(mac_builder.ui, "A/testB", passedTests=0), ["lint", "build"])
                self.assertEqual(proven(mac_builder.ui, "QuickLogUITests/A/testB"), ["lint", "build", "ui", "A/testB"])  # Every other test compiles too.
                self.assertLess(ran.index("QuickLogUITests"), ran.index("swiftlint"))  # As in ci-core.
                self.assertNotIn("appearance", ran)
                with mock.patch.object(mac_builder.time, "sleep"):  # #857: the Home Screen turns dark only once the simulator has been dark.
                    self.assertIn("A/testQuickLogEditor", proven(mac_builder.ui, "A/testQuickLogEditor"))
                self.assertEqual([ran[at + 1] for at, part in enumerate(ran) if part == "appearance"], ["dark", "light"])
                self.assertLess(ran.index("appearance"), ran.index("test-without-building"))
                proven(mac_builder.ui, "A/testB")
                python = [part for part in ran if str(part).startswith("tests.")]
                loader = unittest.TestLoader()
                loader.loadTestsFromNames(python)
                self.assertEqual(loader.errors, [])
                self.assertLess(ran.index("swiftlint"), ran.index("build-for-testing"))
                self.assertLess(ran.index("build-for-testing"), ran.index("test-without-building"))
                self.assertIn("-only-testing:QuickLogUITests/A/testB", ran)
                self.assertEqual((given["TEST_RUNNER_FRESH_QUICK_LOG_SIMULATOR"], given["TEST_RUNNER_WIDGET_FACES"]), ("1", "1"))
                self.assertEqual([path for path in ran if str(path).endswith(".png")], [
                    root / "shots/1.png", root / "pictures/timeline-light-1.png",
                    root / "shots/3.png", root / "pictures/failure-screen.png",
                    root / "tour/light-redacted.png", root / "pictures/light-redacted.png"])
                for names in ([], ["VolumeTest"], ["VolumeTests", "Volumes"], ["OldTests"]):  # All of them, or a name that would run nothing.
                    self.assertEqual((proven(mac_builder.unit, *names), ran), ([], []))
                self.assertEqual(proven(mac_builder.unit, "VolumeTests", "RingTests", passedTests=1, expectedFailures=1), ["lint", "unit", "VolumeTests", "RingTests"])
                self.assertEqual([part for part in ran if str(part).startswith("-only-")], ["-only-testing:CoreAppTests/VolumeTests", "-only-testing:CoreAppTests/RingTests"] * 2)
                # #835: a Core test nobody had named broke.
                self.assertEqual(proven(mac_builder.unit, "VolumeTests", passedTests=2, changed=["App/A.swift", "Packages/Core/Sources/A.swift"]),
                                 ["lint", "unit", "SyncTests", "VolumeTests"])
                self.assertIn("-only-testing:CoreAppTests/SyncTests", ran)
                for command, name in ((mac_builder.unit, "VolumeTests"), (mac_builder.ui, "A/testB")):
                    self.assertEqual((proven(command, name, failing="swiftlint"), "xcodebuild" in ran), ([], False))  # Before anything is built.
                    self.assertIn("lint", proven(command, name, linted="now"))
                    self.assertEqual(("swiftlint" in ran, "xcodebuild" in ran), (False, True))  # Once per state of the code.
                self.assertEqual(proven(mac_builder.look, str(own)), ["look"])
                self.assertIn("BuilderLook.swift", ran)
                self.assertEqual([path.name for path in (app / "QuickLogUITests").iterdir()], ["A.swift"])
                (app / mac_builder.SCRATCH).write_text("the app's own")
                proven(mac_builder.look, str(own))
                self.assertEqual((ran, (app / mac_builder.SCRATCH).read_text()), ([], "the app's own"))

    def test_a_look_stays_open_until_the_app_changes_or_something_is_built(self):
        with tempfile.TemporaryDirectory() as folder:
            root, script = Path(folder) / "mac-builder", Path(folder) / "tools/mac_builder.py"
            app, said = root / "app", root / "said"
            for path in (script.parent, app / "App", app / "QuickLogUITests", Path(folder) / "bin"):
                path.mkdir(parents=True)
            script.write_text(Path(mac_builder.__file__).read_text().replace('Path("/opt/mac-builder")', f'Path("{script.parent}")'))
            (app / "App/A.swift").write_text("1")
            git = ["git", "-C", str(app), "-c", "user.name=t", "-c", "user.email=t@example.com"]
            for command in (["init", "-q"], ["add", "-A"], ["commit", "-q", "-m", "base"]):
                subprocess.run([*git, *command], check=True)
            (root / "state.json").write_text(json.dumps({"started": mac_builder.time.time(), "phone": "phone", "passed": {}}))
            # The open test: knows `Settings` only, answers as Look.swift.
            fake = f'''#!{mac_builder.sys.executable}
import json, os, pathlib, sys, time
said, look = pathlib.Path("{said}"), pathlib.Path(os.environ["TEST_RUNNER_BUILDER_LOOK"])
with open(said, "a") as log:
    print("test" if "test-without-building" in sys.argv else "build", file=log)
if "test-without-building" in sys.argv:
    while look.exists() and not (look / "end").exists():
        time.sleep(0.01)
        if (look / "steps.json").exists():
            steps = json.loads((look / "steps.json").read_text())
            (look / "steps.json").unlink()
            answer = open(look / "answer", "w", buffering=1)
            for at, (step, *rest) in enumerate(steps, 1):
                if step == "pause":
                    time.sleep(float(rest[0]))
                if step == "home":
                    sys.exit("The test died")
                if step == "picture":
                    (look / f"{{rest[0]}}.png").touch()
                    print(f"picture {{rest[0]}}", file=answer)
                if step == "tap" and rest[0] != "Settings":
                    print(f"missed {{at}}: no {{rest[0]}}\\nOn the screen:\\nbutton settings", file=answer)
                    break
                print(f"did {{at}}", file=answer)
            print("missed" if step == "tap" and rest[0] != "Settings" else "done", file=answer)
    with open(said, "a") as log:
        print("ended", file=log)
'''
            for name, text in (("xcodebuild", fake), ("xcodegen", "#!/bin/bash\n"), ("sips", "#!/bin/bash\n"), ("xcrun", f'#!/bin/bash\necho "$2" >> "{said}"\n')):
                (Path(folder) / "bin" / name).write_text(text)
                (Path(folder) / "bin" / name).chmod(0o755)
            env = os.environ | {"RUNNER_TEMP": folder, "PATH": f"{folder}/bin:{os.environ['PATH']}"}

            def builder(*command, steps=None):
                """(exit code, what the agent reads, what ran for it)"""
                said.write_text("")
                done = subprocess.run([mac_builder.sys.executable, "-I", script, *command], env=env, input=steps, capture_output=True, text=True, timeout=30)
                return done.returncode, done.stdout, said.read_text().split()

            def proven():
                return json.loads((root / "state.json").read_text())["passed"].get("look")
            code, text, ran = builder("look", "tap Settings")
            self.assertEqual((code, ran, "Start with `launch`" in text), (1, [], True))  # Before anything is built.
            code, text, ran = builder("look", steps="launch -qaNow 2026-12-15T15:00\ntap Settings\n")
            self.assertEqual((code, ran, proven()), (0, ["build", "bootstatus", "uninstall", "test"], None), text)
            # From where the last one ended: nothing built, nothing started. A missed step says what is there.
            code, text, ran = builder("look", "tap Settings\ntap logGrowth\npicture a-light")
            self.assertEqual((code, ran, proven()), (1, [], None))
            self.assertRegex(text, r"\A> On the screen:\n> button settings\nerror: `tap logGrowth`: no logGrowth\n`builder look`: FAILED")
            self.assertRegex(max((root / "save/logs").glob("*.log")).read_text(), r"(?m)^\d\.\d s: tap Settings$")  # What took how long.
            (app / "QuickLogUITests/B.swift").write_text("a test, not the app")
            code, text, ran = builder("look", "tap Settings", "picture a-light")
            self.assertEqual((code, ran, f"picture: {root}/save/pictures/a-light.png" in text), (0, [], True))
            self.assertTrue(proven())
            # As new, without a build. Each of them.
            self.assertEqual(builder("look", "launch\ntap Settings\nlaunch")[::2], (0, ["bootstatus", "uninstall", "install"] * 2))
            (app / "App/A.swift").write_text("2")
            code, text, ran = builder("look", "tap Settings")
            self.assertEqual((code, ran), (1, []))
            self.assertEqual(builder("look", "launch")[2], ["ended", "build", "bootstatus", "uninstall", "test"])  # Never two at a time.
            self.assertEqual(builder("build")[2], ["ended", "build"])
            code, text, ran = builder("look", "launch", "home")
            self.assertEqual((code, "The test died" in text, "Start again with `launch`" in text), (1, True, True))
            self.assertEqual(builder("look", "launch", "tap Settings")[0], 0)
            script.write_text(script.read_text().replace("signal.alarm(LIMIT)", "signal.alarm(1)"))
            self.assertEqual(builder("look", "pause 20")[0], 124)
            self.assertIn("the app isn't open", builder("look", "tap Settings")[1])  # Gone with the command that hung.

    def test_the_steps_of_a_look_are_checked_before_anything_is_built(self):
        self.assertEqual(mac_builder.parsed('''
            launch -qaNow 2026-12-15T15:00 -note "two words"
            tap "Increase amount"
            tap Day 3 at 0.9 .5
            hold logPump for 0.5
            drag timelineRow from 0.9 0.5 to -0.2 0.5
            type 85
            list'''), [["launch", "-qaNow", "2026-12-15T15:00", "-note", "two words"], ["tap", "Increase amount", "", ""], ["tap", "Day 3", "0.9", ".5"],
                       ["hold", "logPump", "", "", "0.5"], ["drag", "timelineRow", "0.9", "0.5", "-0.2", "0.5", ""], ["type", "85"], ["list"]])
        for wrong in ("", "press logBottle", "tap", "list all", "drag a from 1 to 2", "pause soon", "picture a/b", "picture a-dark", 'launch -note "open'):
            with self.subTest(wrong), self.assertRaisesRegex(SystemExit, "> tap NAME"):
                mac_builder.parsed(wrong)
        # Look.swift does each of them, and the agent's example is one of them.
        folder = Path(mac_builder.__file__).parents[1] / ".github/mac-builder"
        done = re.findall(r'(?m)^    case ((?:"\w+"(?:, )?)+):', (folder / "Look.swift").read_text().split("private func launch")[0])
        self.assertEqual(sorted(re.findall(r"\w+", " ".join(done))), sorted(mac_builder.STEPS))
        example = re.search(r"(?s)builder look <<'E'\n(.*?)E\n", (folder / "prompt.md").read_text())[1]
        self.assertEqual(mac_builder.parsed(example)[0][0], "launch")

    def test_only_the_code_that_passed_its_proof_counts_as_done(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "vitals.tsv").write_text("01:00:00\t111\t900\t0\ta\tb\tsent\n")
            (root / "notes.md").write_text("what I tried")
            env = {"GITHUB_OUTPUT": str(root / "output"), "GITHUB_STEP_SUMMARY": str(root / "summary")}

            def result(now):
                (root / "output").write_text("")
                with mock.patch.object(mac_builder, "tree", return_value=now):
                    mac_builder.finish()
                return (root / "output").read_text().strip()
            (root / "AppTests").mkdir()
            (root / "scripts/screenshot-sets").mkdir(parents=True)
            (root / "scripts/screenshot-sets/widgets.json").write_text('{"paths": ["Widgets/"]}')
            (root / "AppTests/A.swift").write_text("struct ATests {}\n\nextension BTests {}\n\nenum Fixture {}\n")
            with mock.patch.multiple(mac_builder, ROOT=root, APP=root, SAVE=root, OUT=root, STATE=root / "state.json", added=set), \
                    mock.patch.object(mac_builder, "tree", return_value="new"), mock.patch.dict("os.environ", env), \
                    mock.patch.object(mac_builder, "changed") as changed, contextlib.redirect_stdout(io.StringIO()):
                proof = {"unit": "new", "ui": "new", "lint": "new"}
                for passed, paths in (({}, ["App/A.swift"]), (proof | {"unit": "old"}, ["App/A.swift"]),
                                      (proof | {"lint": "old"}, ["docs/a.md"]), (proof | {"ui": "old"}, ["App/A.swift"]),
                                      (proof | {"ui": "old"}, ["Widgets/A.swift"]), (proof, []),
                                      (proof | {"ATests": "new"}, ["AppTests/A.swift"]), (proof | {"ATests": "new", "BTests": "old"}, ["AppTests/A.swift"])):
                    mac_builder.update(started=0, merge="", passed=passed)
                    changed.return_value = paths
                    with self.assertRaises(SystemExit):
                        mac_builder.done()
                self.assertEqual(result("new"), "done=false")
                changed.return_value = ["App/A.swift"]
                mac_builder.update(issue="722", pull="", merge="")
                with self.assertRaisesRegex(SystemExit, "pull-request.md"):  # Not written yet.
                    mac_builder.done()
                self.assertEqual(result("new"), "done=false")
                (root / "pull-request.md").write_text(f"{TITLE}\n\n{TEXT}\n")
                for path in (".github/agent-qa/areas.json", "scripts/factory/flow.py", "App/.gitattributes"):  # As in `push`.
                    changed.return_value = ["App/A.swift", path]
                    with self.assertRaisesRegex(SystemExit, f"may not change {path}. Put it back"):
                        mac_builder.done()
                self.assertEqual(result("new"), "done=false")
                changed.return_value = ["App/A.swift"]
                mac_builder.done()
                self.assertEqual(result("new"), "done=true")
                self.assertEqual(result("edited after done"), "done=false")
                mac_builder.update(passed=proof | {"ui": "old", "ATests": "new", "BTests": "new"})
                changed.return_value = ["Packages/Core/Sources/Core/A.swift", "AppTests/A.swift", "AppTests/Deleted.swift"]
                mac_builder.done()
                mac_builder.update(pull="8")  # A fix names itself. The pull request's text may stay as it is.
                for text, right in (("", False), ("fixed it", False), ("fix: see #7", False), ("fix: a [skip ci]", False), ("fix: a\0b", False), ("fix(widget): keep the button\n", True)):
                    (root / "fix.md").write_text(text)
                    with contextlib.nullcontext() if right else self.assertRaisesRegex(SystemExit, "fix.md"):
                        mac_builder.done()
                (root / "pull-request.md").unlink()
                mac_builder.done()
                changed.return_value = []  # The review missed a picture: only its test ran.
                with self.assertRaisesRegex(SystemExit, "a change"):
                    mac_builder.done()
                mac_builder.update(passed=proof)
                mac_builder.done()
                (root / "pull-request.md").write_text(f"{TITLE}\n\nLike #7")
                with self.assertRaisesRegex(SystemExit, "pull-request.md"):
                    mac_builder.done()
                mac_builder.stuck("no way")
                self.assertEqual(result("new"), "done=false")
            self.assertIn("what I tried", (root / "summary").read_text())

    def test_an_edit_voids_only_the_proofs_that_read_the_file(self):
        with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stdout(io.StringIO()):
            root, app = Path(folder), Path(folder) / "app"
            subprocess.run(["git", "init", "-q", app], check=True)
            subprocess.run(["git", "-C", app, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "--allow-empty", "-m", "base"], check=True)
            (root / "pull-request.md").write_text(f"{TITLE}\n\n{TEXT}\n")
            (app / "App").mkdir()
            (app / "App/View.swift").write_text("one")
            with mock.patch.multiple(mac_builder, ROOT=root, APP=app, SAVE=root, STATE=root / "state.json"):
                for path, void in (("docs/PRODUCT.md", "lint"), ("docs/design/mockups/a.png", "lint"),
                                   ("docs/design/pebble-tokens.json", "lint, unit, look"),  # The unit tests read it.
                                   ("README.md", "lint"), ("scripts/screenshot-sets/a.json", "lint"),
                                   ("QuickLogUITests/A.swift", "lint, look, build"), ("QATour/A.swift", "lint, look, build"), ("AppTests/A.swift", "lint, unit"),
                                   ("Packages/Core/Tests/A.swift", "lint, unit"), ("App/A.swift", "lint, unit, look")):
                    mac_builder.update(issue="7", pull="", merge="", passed={proof: mac_builder.tree(proof) for proof in ("lint", "unit", "ui", "build")})
                    mac_builder.done()
                    (app / path).parent.mkdir(parents=True, exist_ok=True)
                    (app / path).write_text("two")
                    with self.subTest(path=path), self.assertRaisesRegex(SystemExit, f"current code: {void}\\."):
                        mac_builder.done()
                # Only an old UI test or a list changed: it has to compile, no unit test.
                for command in (["reset", "-q"], ["clean", "-qfd", "-e", "QuickLogUITests", "-e", "scripts"]):
                    subprocess.run(["git", "-C", app, *command], check=True)
                for pull, merge, missing in (("", "", "lint, build"), ("8", "a" * 40, "lint, unit, build"), ("", "a" * 40, "lint, build")):  # Last: on top of #8.
                    mac_builder.update(pull=pull, merge=merge, passed={})
                    with self.assertRaisesRegex(SystemExit, f"current code: {missing}\\."):
                        mac_builder.done()

    def test_only_the_ideas_own_screen_tests_run(self):
        # Owner 2026-12-29 (ADR 0025): old ones run on `main` alone. In #798 they took 145 of 229 minutes.
        def swift(*names):
            return "extension Shots {\n" + "".join(f"  func {name}() throws {{\n    try open({name[4:]})\n  }}\n\n" for name in names) + "}\n"
        with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stdout(io.StringIO()):
            root, app = Path(folder), Path(folder) / "app"
            git = ["git", "-C", app, "-c", "user.name=t", "-c", "user.email=t@example.com"]
            subprocess.run(["git", "init", "-q", app], check=True)
            boards, editor = mac_builder.BOARDS, "WidgetScreenshotTests/testQuickLogEditor"

            def write(**files):
                for name, text in files.items():
                    path = app / name.replace("__", "/")
                    path = path if path.suffix else path.with_suffix(".swift")
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_text(text)

            def reset():
                subprocess.run([*git, "reset", "-q", "--hard"], check=True)
                (root / "pull.diff").unlink(missing_ok=True)
                state = {name: mark for name, mark in mac_builder.load().items() if name not in ("failed", "old")}
                (root / "state.json").write_text(json.dumps(state | {"issue": "7", "pull": "", "merge": "", "passed": {}}))

            def refused(*names):
                """Which of these `ui` refuses, each on its own."""
                out = []
                for name in names:
                    try:
                        mac_builder.ui(name)
                    except SystemExit as error:
                        self.assertRegex(str(error), "(?s)run only on `main`.*adapted, not run.*own short test")
                        out.append(name)
                return out

            def missing():
                """What `done` still wants once lint and unit tests have passed."""
                state = mac_builder.load()["passed"]
                mac_builder.update(passed=state | {name: mac_builder.tree(name) for name in ("lint", "unit")})
                try:
                    mac_builder.done()
                except SystemExit as error:
                    return re.search("current code: (.*)\\.", str(error))[1].split(", ")
                return []
            (root / "pull-request.md").write_text(f"{TITLE}\n\n{TEXT}\n")
            sets = Path(__file__).parents[1] / "scripts/screenshot-sets/widgets.json"
            with mock.patch.multiple(mac_builder, ROOT=root, APP=app, SAVE=root, STATE=root / "state.json", test=mock.DEFAULT, lint=mock.DEFAULT) as ran:
                ran["test"].side_effect = lambda *_, whole=False: whole and mac_builder.passed(mac_builder.tree("build"), "build")
                write(QuickLogUITests__Shots=swift("testTimeline", "testToday", "testTrends"), App__A="1", Widgets__A="1", App__QAHooks="1",
                      QuickLogUITests__Widget="class WidgetScreenshotTests: X {\n  func testWidgetBoards() throws {\n  func testQuickLogEditor() throws {\n",
                      QATour__Tour="final class Tour: X {\n  func testTour() throws {\n", **{"scripts__screenshot-sets__widgets.json": sets.read_text()})
                subprocess.run([*git, "add", "-A"], check=True)
                subprocess.run([*git, "commit", "-q", "-m", "base"], check=True)
                old = ["Shots/testTimeline", "Shots/testToday", "Shots/testTrends", editor, "Tour/testTour"]
                reset()
                write(App__A="2", App__QAHooks="2")
                self.assertEqual(refused(*old, boards), [*old, boards])
                self.assertEqual(missing(), ["look"])  # Nobody sees it, or an old pull request without a test of its own.
                own = root / "own.swift"
                own.write_text("func testLook() throws { try testTimeline() }")
                with self.assertRaisesRegex(SystemExit, "Shots/testTimeline: not a test this idea adds"):
                    mac_builder.look(str(own))
                own.write_text("func testLook() throws { try shoot(app) }")
                mac_builder.look(str(own))
                self.assertEqual(missing(), [])
                # Adapted, renamed and moved ones stay old, also next to a new one.
                write(QuickLogUITests__Shots=swift("testTimeline", "testMain").replace("open", "start").replace("start(Main)", "open(Today)"), QuickLogUITests__Own=swift("testTrends", "testOwn"))
                self.assertEqual(refused("Shots/testTimeline", "Shots/testMain", "Shots/testTrends", "Shots/testOwn"),
                                 ["Shots/testTimeline", "Shots/testMain", "Shots/testTrends"])
                self.assertEqual(ran["test"].call_args, mock.call("QuickLogUITests/Shots/testOwn", whole=True))
                self.assertEqual(missing(), [])
                write(QuickLogUITests__Second=swift("testSecond"))  # Each new one has to pass, not only the last command.
                self.assertEqual(missing(), ["Shots/testSecond", "build"])  # The one in a file of its own stays proven.
                write(QuickLogUITests__Second=swift("testSecond").replace("open(Second)", "testTimeline()"))
                with self.assertRaisesRegex(SystemExit, "error: Shots/testTimeline: not a test"):  # Nor through a new one.
                    mac_builder.ui("Shots/testSecond")
                (app / "QuickLogUITests/Second.swift").unlink()
                write(QuickLogUITests__Deep__Second=swift("testSecond"), QATour__New="final class New: X {\n  func testTour() throws {\n")
                mac_builder.ui("Shots/testOwn", "Shots/testSecond")
                self.assertEqual(missing(), [])
                # Renamed on its way to another file, or further down in its own: old. What does something else is new.
                walk = "    let app = try open()\n    app.buttons[\"Log\"].tap()\n    XCTAssert(app.staticTexts[\"Saved\"].exists)\n    try shoot(app)\n"
                for name in ("Shots", "Own"):
                    (app / f"QuickLogUITests/{name}.swift").unlink()
                subprocess.run([*git, "checkout", "-q", "."], check=True)
                write(QuickLogUITests__Long=swift("testLong", "testLast").replace("    try open(Long)\n", walk))
                subprocess.run([*git, "add", "-A"], check=True)
                subprocess.run([*git, "commit", "-q", "-m", "long"], check=True)
                moved = swift("testMoved").replace("    try open(Moved)\n", walk.replace("Saved", "Kept"))
                write(QuickLogUITests__Long=swift("testLast"), QuickLogUITests__Own=moved + swift("testOwn"))
                self.assertEqual(refused("Shots/testMoved", "Shots/testOwn"), ["Shots/testMoved"])
                write(QuickLogUITests__Long=swift("testLast") + moved, QuickLogUITests__Own=swift("testOwn"))
                self.assertEqual(refused("Shots/testMoved", "Shots/testOwn"), ["Shots/testMoved"])
                write(QuickLogUITests__Second="class Other: X {\n  func testTimeline() throws {\n")  # Same name in another class.
                self.assertEqual(refused("Other/testTimeline", "Shots/testTimeline"), ["Shots/testTimeline"])
                (app / "QuickLogUITests/Own.swift").unlink()
                for name in ("QuickLogUITests/Second.swift", "QuickLogUITests/Deep/Second.swift", "QATour/New.swift"):
                    (app / name).unlink()
                reset()
                write(QATour__Tour="final class Tour: X {\n  func testTour() async throws {\n", QuickLogUITests__Shots=swift("testTimeline", "testToday", "testTrends", ).replace("open", "start"))
                self.assertEqual(missing(), ["build"])  # Only adapted: it has to compile.
                reset()
                for change in ({"Widgets__A": "2"}, {"Shared__CareFace": "2"}):
                    write(**change)
                    self.assertEqual(missing(), [boards])
                    write(QuickLogUITests__Own=swift("testOwn"))  # Next to the idea's own, not instead.
                    self.assertEqual(missing(), ["Shots/testOwn", boards, "build"])
                    mac_builder.ui("Shots/testOwn")
                    self.assertEqual((missing(), refused(boards, editor), missing()), ([boards], [editor], []))
                    write(QuickLogUITests__Own=swift("testOwn").replace("open", "start"))  # The boards don't read it.
                    self.assertEqual(missing(), ["Shots/testOwn", "build"])
                    write(QuickLogUITests__Own=swift("testOwn"), QuickLogUITests__Shots=swift("testTimeline", "testToday", "testTrends", "testMore"))
                    self.assertEqual(missing(), ["Shots/testMore", "Shots/testOwn", boards, "build"])  # Not in a file of its own.
                    subprocess.run([*git, "checkout", "-q", "QuickLogUITests/Shots.swift"], check=True)
                    (app / "QuickLogUITests/Own.swift").unlink()
                    reset()
                    (app / "Shared/CareFace.swift").unlink(missing_ok=True)
                # A fix: the pull request's own test runs, moved, renamed or edited too, and its boards may. `main` has a new test and dropped
                # one that this branch still has: both are old.
                reset()
                write(QuickLogUITests__Own=swift("testOwn"), QuickLogUITests__Main=swift("testFromMain"))
                (root / "pull.diff").write_text("diff --git a/Shared/CareFace.swift b/Shared/CareFace.swift\n")
                subprocess.run([*git, "add", "-A"], check=True)
                subprocess.run([*git, "commit", "-q", "-m", "pull"], check=True)
                (root / "fix.md").write_text("fix(today): keep the row\n")
                before = {name: ["try open()"] for name in (*old, boards, "Shots/testLong", "Shots/testLast")}
                mac_builder.update(pull="8", merge="a" * 40, conflicts=[], old=before | {"Shots/testFromMain": []})
                self.assertEqual(refused("Shots/testFromMain", *old), ["Shots/testFromMain", *old])
                write(App__A="3")
                self.assertEqual((missing(), refused(boards), missing()), (["Shots/testOwn"], [], ["Shots/testOwn"]))  # The boards don't stand in for it.
                mac_builder.ui("Shots/testOwn")
                self.assertEqual(missing(), [])
                for change in ({"Own": swift("testOwn").replace("() throws", "() async throws")}, {"Own": "", "Moved": swift("testOwn")},
                               {"Moved": swift("testNamed")}):
                    write(**{f"QuickLogUITests__{name}": text for name, text in change.items()})
                    mine = "Shots/testNamed" if "testNamed" in str(change) else "Shots/testOwn"
                    self.assertEqual((missing(), refused(mine, *old), missing()), ([mine, "build"], old, []))
                # `main`'s new test, renamed after the merge: still old. A comment is no call.
                write(QuickLogUITests__Main=swift("testAgain").replace("Again", "FromMain", 2).replace("testFromMain", "testAgain"),
                      QuickLogUITests__Moved=swift("testNamed").replace("    try", "    // Like testToday(), but\n    try /* not testTrends() */ again() // As testTimeline().\n    try"))
                self.assertEqual(refused("Shots/testAgain", "Shots/testNamed"), ["Shots/testAgain"])
                subprocess.run([*git, "checkout", "-q", "QuickLogUITests/Main.swift"], check=True)
                mac_builder.update(old={})
                with self.assertRaisesRegex(SystemExit, "can't tell which screen tests are old"):
                    mac_builder.ui("Shots/testNamed")
                state = mac_builder.load()
                state.pop("old")
                (root / "state.json").write_text(json.dumps(state))
                # A repair of a red `main`: all that failed there, nothing else.
                reset()
                failed = ["Shots/testToday", "Tour/testTour", editor, "Gone/testGone"]
                mac_builder.update(failed=failed)
                write(App__A="4")
                self.assertEqual(missing(), ["Shots/testToday", "Tour/testTour", editor])
                self.assertEqual(refused("Shots/testToday", "Shots/testTimeline", f"QuickLogUITests/{editor}"), ["Shots/testTimeline"])
                self.assertEqual(missing(), ["Tour/testTour"])
                mac_builder.ui("QATour/Tour/testTour")
                self.assertEqual((missing(), ran["test"].call_args), ([], mock.call("QATour/Tour/testTour", whole=True)))
                subprocess.run([*git, "checkout", "-q", "App/A.swift"], check=True)
                write(QuickLogUITests__Shots=swift("testTimeline", "testTrends"))  # Dropping the test that failed is no repair.
                self.assertEqual(missing(), ["Shots/testToday", "Tour/testTour", editor, "build"])
                subprocess.run([*git, "checkout", "-q", "."], check=True)
                write(**{"project.yml": "a repair without app code"})
                self.assertEqual(missing(), ["Shots/testToday", "Tour/testTour", editor])
                (app / "project.yml").unlink()
                write(**{"scripts__screenshot-sets__widgets.json": '{"paths": []}'})  # Only a list, or nothing at all.
                self.assertEqual(missing(), ["Shots/testToday", "Tour/testTour", editor])
                subprocess.run([*git, "checkout", "-q", "."], check=True)
                (root / "fix.md").write_text("fix(today): keep the row\n")
                mac_builder.update(pull="8")
                mac_builder.ui("Shots/testToday")
                self.assertEqual(missing(), ["Tour/testTour", editor])
                mac_builder.ui("Tour/testTour", editor)
                self.assertEqual(missing(), [])
                mac_builder.update(pull="", passed={})
                write(Widgets__A="5")
                mac_builder.update(failed=["SyncConfigTests/testUnit"], passed={})  # Only a unit test failed: no old screen test, the boards neither.
                self.assertEqual((missing(), refused(boards)), (["look"], [boards]))

    def test_the_full_suite_runs_no_tour_that_is_too_long_for_a_repair(self):
        # A repair runs what failed there. The other tours take over 30 minutes, or need their script.
        sets = (Path(__file__).parents[1] / "scripts/screenshot-sets").glob("*.json")
        self.assertEqual({test for file in sets for test in json.loads(file.read_text())["tests"] if test.startswith("QATour/")},
                         {"QATour/ShippedFlowsTests/testRedactedWidgetsHidePrivateSpeech"})

    def test_an_edited_tour_only_has_to_compile(self):
        with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stdout(io.StringIO()):
            root, app = Path(folder), Path(folder) / "app"
            subprocess.run(["git", "init", "-q", app], check=True)
            subprocess.run(["git", "-C", app, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "--allow-empty", "-m", "base"], check=True)
            (root / "pull-request.md").write_text(f"{TITLE}\n\n{TEXT}\n")
            (app / "QATour").mkdir()
            (app / "QATour/A.swift").write_text("one")

            def sh(*command, **options):
                if command[0] == "git":
                    subprocess.run(command, check=True, **options)
            with mock.patch.multiple(mac_builder, ROOT=root, APP=app, SAVE=root, STATE=root / "state.json", sh=sh):
                mac_builder.update(issue="7", pull="", merge="", phone="phone", passed={"lint": mac_builder.tree("lint")})
                mac_builder.build("-only-testing:A")  # Leaves the tours out.
                with self.assertRaisesRegex(SystemExit, "current code: build\\."):
                    mac_builder.done()
                mac_builder.build()
                mac_builder.done()
                (app / "QATour/A.swift").write_text("two")
                with self.assertRaisesRegex(SystemExit, "current code: lint, build\\."):
                    mac_builder.done()

    def test_the_agent_sees_pictures_and_errors_or_else_how_a_failed_command_ended(self):
        noise = "error: the following command failed with exit code 0 but produced no further output"
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(mac_builder, "load", lambda: {"started": 0}):

            def said(code, *lines):
                log = Path(folder) / "1-ui.log"
                log.write_text("\n".join(lines) + "\n")
                log.with_suffix(".exit").unlink(missing_ok=True)
                if code is not None:
                    log.with_suffix(".exit").write_text(str(code))
                with contextlib.redirect_stdout(io.StringIO()) as out, self.assertRaises(SystemExit) as end:
                    mac_builder.wait(log)
                *shown, status = out.getvalue().splitlines()
                self.assertIn("passed" if code == 0 else f"FAILED ({end.exception.code})", status)
                return end.exception.code, [line for line in shown if line]
            steps = [f"step {number}" for number in range(40)]
            self.assertEqual(said(0, noise, *steps, "picture: a.png"), (0, ["picture: a.png"]))
            self.assertEqual(said(65, noise, "A.swift:3: error: -[A testB] : wrong", *steps, "✘ Test c() failed", "picture: a.png"),
                             (65, ["picture: a.png", "A.swift:3: error: -[A testB] : wrong", "✘ Test c() failed"]))
            self.assertEqual(said(1, noise, *steps), (1, steps[-30:]))
            self.assertEqual(said(None, *steps), (137, steps[-30:]))  # Killed: no result.

    def test_commands_run_one_after_the_other_and_report_their_own_result(self):
        with tempfile.TemporaryDirectory() as folder:
            root, script = Path(folder) / "mac-builder", Path(folder) / "tools/mac_builder.py"
            script.parent.mkdir()  # The installed copy: `prepare` empties the checkout it runs from.
            script.write_text(Path(mac_builder.__file__).read_text().replace('Path("/opt/mac-builder")', f'Path("{script.parent}")'))
            for path in (root / "app/QuickLogUITests", Path(folder) / "bin"):
                path.mkdir(parents=True)
            (root / "state.json").write_text(json.dumps({"started": mac_builder.time.time(), "phone": "phone"}))
            for name, line in (("xcodegen", f'ls QuickLogUITests >> "{root}/order"; echo in >> "{root}/order"; sleep "${{SLOW:-1}}"; echo out >> "{root}/order"'),
                               ("xcrun", ""), ("git", ""), ("xcodebuild", f'if mkdir "{root}/once" 2>/dev/null; then exit 65; fi')):
                (Path(folder) / "bin" / name).write_text(f"#!/bin/bash\n{line}\n")
                (Path(folder) / "bin" / name).chmod(0o755)
            env = os.environ | {"RUNNER_TEMP": folder, "PATH": f"{folder}/bin:{os.environ['PATH']}"}
            both = [subprocess.Popen([mac_builder.sys.executable, "-I", script, name], env=env, stdout=subprocess.PIPE)
                    for name in ("build", "first")]
            said = [process.communicate(timeout=60)[0].decode() for process in both]
            self.assertEqual((root / "order").read_text().split(), ["in", "out"] * 2)
            self.assertEqual(sorted(process.returncode for process in both), [0, 65])
            for name, text in zip(("build", "first"), said):
                self.assertIn(f"`builder {name}`", text)

            # Out of time: stopped. A look's throwaway test leaves the checkout, a file of that name from elsewhere stays.
            own = root / "own.swift"
            own.touch()
            scratch = root / "app" / mac_builder.SCRATCH
            text = script.read_text()
            script.write_text(text.replace("signal.alarm(LIMIT)", "signal.alarm(2)"))
            for name, stays in ((("look", own), False), (("build",), True)):
                if stays:
                    scratch.write_text("the app's own")
                late = subprocess.run([mac_builder.sys.executable, "-I", script, *name], env=env | {"SLOW": "30"}, capture_output=True, timeout=20)
                self.assertEqual((late.returncode, (root / "order").read_text().split()[-2:]), (124, ["BuilderLook.swift", "in"]))
                self.assertEqual(scratch.exists(), stays)
            self.assertEqual(scratch.read_text(), "the app's own")
            script.write_text(text)

            def sh(*command, **options):  # Nobody holds the log before its process runs, so nobody may find it.
                self.assertEqual(len(list((root / "save/logs").glob("*.log"))), 4)
                return subprocess.run([str(part) for part in command], check=True, env=env, **options)
            with mock.patch.multiple(mac_builder, SAVE=root / "save", TOOLS_AT=script.parent, __file__="emptied.py", sh=sh):
                log = mac_builder.start("build")
                self.assertEqual((mac_builder.newest(), mac_builder.running()), (log, True))
                with mock.patch.object(mac_builder, "load", lambda: {"started": 0}), self.assertRaises(SystemExit) as end, \
                        contextlib.redirect_stdout(io.StringIO()):
                    mac_builder.wait()
            self.assertEqual(end.exception.code, 0)

            # #900: the Mac printed this warning and passed, ci-core stopped at it. Xcode says it only when it compiles the file.
            test, other = "Packages/Core/Tests/CoreTests/A.swift", "AppTests/B.swift"
            for path in (test, other):
                (root / "app" / path).parent.mkdir(parents=True)
                (root / "app" / path).touch()
                os.utime(root / "app" / path, (0, 0))
            for paths, code in (((test, other), 1), ((other,), 0)):
                lines = "; ".join(f"echo '{root}/app/{path}:293:25: warning: result of call is unused'" for path in paths)
                (Path(folder) / "bin/xcodebuild").write_text(f"#!/bin/bash\n{lines}\n")
                ended = subprocess.run([mac_builder.sys.executable, "-I", script, "build"], env=env | {"SLOW": "0"}, capture_output=True, text=True, timeout=20)
                self.assertEqual((ended.returncode, re.findall(r"(?m)^(\S+): error: ", ended.stdout)), (code, [f"{test}:293:25"] * code))
            self.assertEqual([(root / "app" / path).stat().st_mtime > 0 for path in (test, other)], [True, False])

    def test_lint_fails_without_a_clean_swiftlint(self):
        def tool(folder, name, code):
            (folder / name).write_text(f"#!/bin/sh\nexit {code}\n")
            (folder / name).chmod(0o755)

        for swiftlint in (None, 2, 0):
            with self.subTest(swiftlint=swiftlint), tempfile.TemporaryDirectory() as folder:
                root = Path(folder)
                tool(root, "xcrun", 0)
                tool(root, "python3", 0)
                if swiftlint is not None:
                    tool(root, "swiftlint", swiftlint)
                with mock.patch.multiple(mac_builder, ROOT=root, APP=root, SAVE=root, STATE=root / "state.json"), \
                        mock.patch.multiple(mac_builder, tree=lambda _: "now", changed=lambda: []), mock.patch.dict(os.environ, {"PATH": folder}), \
                        contextlib.redirect_stdout(io.StringIO()):
                    if swiftlint == 0:
                        mac_builder.lint()
                    else:
                        with self.assertRaises((FileNotFoundError, subprocess.CalledProcessError)):
                            mac_builder.lint()
                    self.assertEqual("lint" in mac_builder.load().get("passed", {}), swiftlint == 0)

    def test_the_agents_pull_request_can_name_no_issue_and_call_nobody(self):
        with tempfile.TemporaryDirectory() as folder:
            file = Path(folder) / "pull-request.md"

            def described(text, title=TITLE):
                file.write_text(f"{title}\n\n{text}\n")
                return mac_builder.described(file, "722")
            for text in (TEXT, "Fixes the row that closes too early.\n\n  - a < b && c | <b>d</b> \\* &amp;"):
                self.assertEqual(described(text), (TITLE, f"Fixes #722\n\n```\n{text}\n```"))
            part = "One button.\n\nMissing: the lock screen, it needs a system control."
            self.assertEqual(described(part), (TITLE, f"Part of #722\n\n```\n{part}\n```"))
            for part in ("- Missing: the lock screen", "1. missing: the lock screen", "## Missing\n\nThe lock screen", "_Missing_: the lock screen"):
                self.assertTrue(described(f"One button.\n{part}")[1].startswith("Part of #722\n"), part)
            for whole in ("Nothing is missing.", "What was missing: a button.", "No jump when a photo is\nmissing or still loading."):
                self.assertTrue(described(whole)[1].startswith("Fixes #722\n"), whole)
            self.assertEqual(described(TEXT, "fix(timer): show 1:05:00, not 65:00")[0], "fix(timer): show 1:05:00, not 65:00")
            # A code block doesn't wrap, and nothing in the text can end it.
            wide = "- " + "word " * 30 + "x" * 90
            self.assertEqual(described(f"{wide}\n````\n```\nend")[1], "\n".join((
                "Fixes #722\n\n`````", "- " + "word " * 14 + "word", "  " + "word " * 14 + "word", "  " + "x" * 90, "````", "```", "end", "`````")))
            self.assertIn("\n" + "`" * 10 + "\n", described("`" * 9)[1])
            # The factory's own code reads the text as written, so these stay out although GitHub would link none of them.
            for link in ("#7", "fixes https://github.com/o/r/issues/7", "o/r#7", "GH-7", "_gh-7_", "https://GitHub.com/o/r", "/issues/7",
                         "/discussions/7", "```\n```\nFixes #7"):
                with self.subTest(link=link), self.assertRaisesRegex(SystemExit, "no issue, pull request or github.com"):
                    described(f"{TEXT}\n\n{link}")
            for wrong, why in (("Ask @someone", "no @"), ("`@State`", "no @"), ("<!-- factory-review-hold:v1 -->", "HTML"), ("", "no text"),
                               ("ü" * 6993, "too long: 7001"), ("a\n" + "`" * 10, "at most 9 backticks"), ("a\n\0\ntoken", r"U\+0000\."), ("a\tb", r"U\+0009\."),
                               ("sec\u200bret", r"U\+200B\."), ("sec\u00adret", r"U\+00AD\."), ("sec\ufe0fret", r"U\+FE0F\."),
                               ("ѕecret", r"U\+0455\.")):
                with self.subTest(wrong=wrong), self.assertRaisesRegex(SystemExit, why):
                    described(wrong)
            for title in ("One diaper button", "feat: ", "feat: ask @copilot", "feat: ask &commat;copilot", "fix: #722", "fix: see GH-7",
                          "fix: https://github.com/o/r/issues/7", "fix: it [skip ci]", "fix: a\0b", "fix: GH\\-7", "fix: &lt;", "fix: timer :shipit: now", "fix: se`c`ret",
                          "fix: se\u200bcret", f"feat: {'a' * 81}", f"feat({'a' * 250}): a", ""):
                with self.subTest(title=title), self.assertRaises(SystemExit):
                    described(TEXT, title)

    def test_push_needs_allowed_files_and_two_clean_scans(self):
        def pushed(*names, privacy="no such text", gitleaks="no such text", text=TEXT, content="new", runs=1, fixed=False, fix=None, there="base", live=None, later=None, parts=()):
            with tempfile.TemporaryDirectory() as folder:
                root = Path(folder)
                remote, work = root / "hub/owner/repo", root / "work"
                (root / "bin").mkdir()
                seen.clear()
                # `privacy`, `gitleaks`: the text a scan stops at. The words of the pull request meet the real denylist.
                for name, line in (("python3", f'echo "$BEFORE..$AFTER" >> "{root}/privacy"; '
                                               f'if git diff "$BEFORE" "$AFTER" | grep -q "^+.*{privacy}"; then echo hit=true; else echo hit=false; fi >> "$GITHUB_OUTPUT"'),
                                   ("gitleaks", f'if [[ $1 == stdin ]]; then tee -a "{root}/words" | {{ ! grep -q "{gitleaks}"; }}; exit; fi; '
                                                f'range="${{@: -2:1}}"; echo "${{range#--log-opts=}}" >> "{root}/gitleaks"; '
                                                f'! git -C "${{@: -1}}" log -p "${{range#--log-opts=}}" | grep -q "^+.*{gitleaks}"')):
                    (root / "bin" / name).write_text(f"#!/bin/bash\n{line}\n")
                    (root / "bin" / name).chmod(0o755)

                def git(*args):
                    return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.com", *map(str, args)],
                                          check=True, capture_output=True, text=True).stdout.strip()
                git("init", "-q", "--bare", remote)
                git("init", "-q", work)
                git("-C", work, "commit", "-q", "--allow-empty", "-m", "base")
                git("-C", work, "push", "-q", remote, "HEAD:refs/heads/main")
                for name in names:
                    (work / name).parent.mkdir(parents=True, exist_ok=True)
                    (work / name).write_text(f"{content}\n")
                git("-C", work, "add", "-Af")
                (root / "change.patch").write_text(git("-C", work, "diff", "--cached", "--binary") + "\n")
                if later:  # What `main` got while the Mac was building.
                    git("clone", "-q", "-b", "main", remote, root / "other")
                    for file, words in later.items():
                        (root / "other" / file).parent.mkdir(parents=True, exist_ok=True)
                        (root / "other" / file).write_text(words)
                    git("-C", root / "other", "add", "-Af")
                    git("-C", root / "other", "commit", "-q", "-m", "later")
                    git("-C", root / "other", "push", "-q", "origin", "main")
                if text:
                    (root / "pull-request.md").write_text(f"{TITLE}\n\n{text}\n")
                (root / "state.json").write_text('{"ended": 1798455723.4}')
                name = "mac-builder/722-1" if fix else "mac-builder/722-9"
                if fix:
                    (root / "fix.md").write_text(fix)
                    git("-C", work, "push", "-q", remote, f"HEAD:refs/heads/{name}")
                    if there != "base":
                        git(f"--git-dir={remote}", "update-ref", *(["-d", f"refs/heads/{name}"] if there == "gone" else [
                            f"refs/heads/{name}", git(f"--git-dir={remote}", "commit-tree", "main^{tree}", "-m", "newer")]))
                was = git(f"--git-dir={remote}", "for-each-ref", "--format=%(objectname)", f"refs/heads/{name}")
                env = {"MERGE": "", "UNDER": "", "READY": "", "NUMBER": "8" if fix else "", "BRANCH": name if fix else "", "READ": "2026-12-28T01:02:03Z", "BASE": git("-C", work, "rev-parse", "HEAD"), "ISSUE": "722", "RESULT": folder, "GH_REPO": "owner/repo",
                       "GITHUB_RUN_ID": "9", "GITHUB_OUTPUT": str(root / "output"), "FACTORY_PRIVACY_DENYLIST": privacy, "PATH": f"{root / 'bin'}:{os.environ['PATH']}", "GIT_CONFIG_COUNT": "1",
                       "GIT_CONFIG_KEY_0": f"url.{root}/hub/.insteadOf", "GIT_CONFIG_VALUE_0": "https://github.com/"}
                with mock.patch.dict("os.environ", env), contextlib.redirect_stdout(io.StringIO()), \
                        mock.patch.object(mac_builder, "api", lambda path: untouched(path) | (live or {}).get(int(path.split("/")[1]), {})), \
                        mock.patch.object(mac_builder, "earlier", return_value=list(parts)):
                    try:
                        for again in range(runs):
                            if again and fixed:
                                git(f"--git-dir={remote}", "update-ref", "refs/heads/mac-builder/722-9", git(
                                    f"--git-dir={remote}", "commit-tree", "-m", "a fix", "-p", "mac-builder/722-9", "mac-builder/722-9^{tree}"))
                            (root / "output").unlink(missing_ok=True)  # Stopped after the push, before this.
                            mac_builder.time.sleep(1.1 * (runs > 1))  # Another second, another commit.
                            mac_builder.push()
                    except (SystemExit, subprocess.CalledProcessError):
                        pass
                seen.update({path.name: path.read_text() for path in root.iterdir() if path.is_file()})
                now = git(f"--git-dir={remote}", "for-each-ref", "--format=%(objectname)", f"refs/heads/{name}")
                self.assertEqual("output" in seen, now != was and not fixed)
                if now == was:
                    return None
                seen["files"] = git(f"--git-dir={remote}", "ls-tree", "-rz", "--name-only", name).split("\0")[:-1]
                *seen["log"], message = git(f"--git-dir={remote}", "log", "-1", "--format=%P%n%aI%n%B", name).split("\n", 2)
                seen["base"], seen["head"], seen["main"] = env["BASE"], now, git(f"--git-dir={remote}", "rev-parse", "main")
                return message
        seen = {}
        self.assertEqual(pushed("App/Größe.swift", "docs/a b.md"), f"{TITLE}\n\nRefs #722")
        pull = lambda: json.loads(bytes.fromhex(seen["output"].split("pull=")[1]))["body"]
        self.assertTrue(pull().startswith("Fixes #722\n"))
        self.assertNotIn("Merged before", pull())
        # Owner 2026-12-29 (ADR 0023): the review sees only this part, so it can't confirm the whole idea. A person closes it.
        for text in (TEXT, f"{TEXT}\n\nMissing: the widget."):
            pushed("App/A.swift", text=text, parts=[7])
            self.assertTrue(pull().startswith("Part of #722\n\n```\n## Change"))
            self.assertTrue(pull().endswith(" Merged before, also only a part: #7."))
        pushed("App/Größe.swift", "docs/a b.md")
        # Both scans read the text too, and it never lands in the repository.
        self.assertIn("One button (Mixed) & no menu, `AppStorage` keeps it.", seen["words"])
        self.assertEqual((seen["gitleaks"], len(seen["gitleaks"].split())), (seen["privacy"], 1))
        self.assertEqual(seen["files"], ["App/Größe.swift", "docs/a b.md"])
        # The runner drops an output with a masked value in it, like base64 of the last three letters of a name on the denylist.
        self.assertRegex(seen["output"], r"\Apull=[0-9a-f]{2}(?: [0-9a-f]{2})+\n\Z")
        pull = json.loads(bytes.fromhex(seen["output"].removeprefix("pull=")))
        body = pull.pop("body")
        self.assertEqual(pull, {"title": TITLE, "head": "mac-builder/722-9", "base": "main", "sha": seen["head"]})
        self.assertTrue(body.startswith(f"Fixes #722\n\n```\n{TEXT}\n```\n\nBuilt by the Mac builder"))
        self.assertIn("(https://github.com/owner/repo/actions/runs/9)", body)
        self.assertFalse(pushed("App/A.swift", text="Like #7"))
        for name in (".github/workflows/ci.yml", ".github/workflows/ä.yml", "App/.gitattributes", ".gitleaks.toml",
                     "scripts/factory/x.py", "scripts/factory/ä.py"):
            self.assertFalse(pushed("App/A.swift", name), name)
        self.assertFalse(pushed())
        self.assertTrue(pushed("App/A.swift", runs=2))
        self.assertEqual(pushed("App/A.swift", runs=2, fixed=True), "a fix")  # Never over newer commits.
        # GitHub refuses the workflow files of an older `main`. Then, and only then, the result goes on top of the newest one.
        flow = {".github/workflows/ci.yml": "new checks", "App/B.swift": "newer"}
        self.assertEqual(pushed("App/A.swift", later=flow, runs=2), f"{TITLE}\n\nRefs #722")
        self.assertEqual((seen["log"], seen["files"]), ([seen["main"], "2026-12-28T01:02:03Z"], [".github/workflows/ci.yml", "App/A.swift", "App/B.swift"]))
        self.assertEqual(json.loads(bytes.fromhex(seen["output"].removeprefix("pull=")))["sha"], seen["head"])
        for more in ({"later": {"App/A.swift": "other"}}, {"later": flow, "fix": "fix(widget): keep it"}):  # That branch has its own.
            self.assertTrue(pushed("App/A.swift", **more))
            self.assertEqual((seen["log"][0], seen["files"]), (seen["base"], ["App/A.swift"]))
        self.assertTrue(pushed("App/A.swift", later=flow | {"App/A.swift": "other"}, runs=2))  # In conflict: as it was built, plus those files.
        self.assertEqual((seen["log"], seen["files"]), ([seen["base"], "2026-12-28T01:02:03Z"], [".github/workflows/ci.yml", "App/A.swift"]))
        # Each scan can stop each part, wherever the word stands: as a diff, a line with `++` in front passed for a file's name.
        for scan in ("privacy", "gitleaks"):
            self.assertFalse(pushed("App/A.swift", content="secret", **{scan: "secret"}), scan)
            for text in ("One secret", "++secret", "--- secret", "`secret`"):
                self.assertFalse(pushed("App/A.swift", text=text, **{scan: "secret"}), (scan, text))
            self.assertFalse(pushed("App/A.swift", **{scan: "diaper button"}), scan)  # The title.
        # Also what the sent text breaks in two.
        for scan in ("privacy", "gitleaks"):
            self.assertFalse(pushed("App/A.swift", text=f"{'word ' * 15}two words", **{scan: "two words"}), scan)
        # A fix goes on top of the same version of the same branch, dated back to when its run read the comments.
        fix = "fix(widget): keep the button"
        for files in (["App/A.swift"], []):  # No file: only a picture was missing.
            self.assertEqual(pushed(*files, fix=fix), f"{fix}\n\nRefs #722")
        self.assertEqual(seen["log"], [seen["base"], "2026-12-28T01:02:03Z"])
        pull = json.loads(bytes.fromhex(seen["output"].removeprefix("pull=")))
        self.assertEqual((pull["head"], pull["title"], pull["body"].count("Built by")), ("mac-builder/722-1", TITLE, 1))
        self.assertIn("run [1](https://github.com/owner/repo/actions/runs/1) and [9](https://github.com/owner/repo/actions/runs/9)", pull["body"])
        self.assertTrue(pushed("App/A.swift", fix=fix, text="", runs=2))
        self.assertEqual(json.loads(bytes.fromhex(seen["output"].removeprefix("pull="))),
                         {"head": "mac-builder/722-1", "base": "main", "sha": seen["head"]})
        for wrong in ({"fix": "fixed"}, {"there": "newer"}, {"there": "gone"}, {"privacy": "secret", "content": "secret"},
                      {"gitleaks": "keep the button"}):
            self.assertIsNone(pushed("App/A.swift", **({"fix": fix, "text": ""} | wrong)), wrong)
        for state, label, item in (("closed", "bug", 8), ("open", "factory:parked", 8), ("open", "factory:halt", 722)):  # Since the Mac started.
            live = {item: {"state": state, "labels": [{"name": label}]}}
            self.assertIsNone(pushed("App/A.swift", fix=fix, text="", live=live), (state, label))

    def test_a_conflict_solved_on_the_mac_becomes_a_merge_of_both_sides(self):
        with tempfile.TemporaryDirectory() as folder:
            root, work, remote, app = (Path(folder, *path) for path in ((), ("work",), ("hub", "owner", "repo"), ("app",)))
            (root / "bin").mkdir()
            for name, line in (("python3", f'git diff "$BEFORE" "$AFTER" >> "{root}/scanned"; echo hit=false >> "$GITHUB_OUTPUT"'), ("gitleaks", "")):
                (root / "bin" / name).write_text(f"#!/bin/bash\n{line}\n")
                (root / "bin" / name).chmod(0o755)

            def git(*args, at=work):
                return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.com",
                                       *(["--git-dir", at] if at == remote and args[0] != "init" else ["-C", at]), *map(str, args)],
                                      check=True, capture_output=True, text=True).stdout.strip()

            def commit(branch, **files):
                git("checkout", "-q", "-B", branch)
                for name, text in files.items():
                    path = work / {"flow": ".github/workflows/ci.yml", "ignored": "build/keep.txt", "moved": "scripts/factory/c.py"}.get(name, f"App/{name}.swift")
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_text(text) if text else path.unlink()
                git("add", "-Af")
                git("commit", "-q", "-m", branch)
                return git("rev-parse", "HEAD")
            for path in (work, remote):
                path.mkdir(parents=True)
            git("init", "-q", "--bare", at=remote)
            git("init", "-q")
            (work / ".gitignore").write_text("build/\n")
            commit("old", A="1\n2\n3\n", ignored="kept")
            base = commit("mac-builder/722-1", A="1\nidea\n3\n", B="the idea")
            git("checkout", "-q", "old")
            main = commit("main", A="1\nmain\n3\n", C="newer", flow="new checks")
            git("push", "-q", remote, "main", "mac-builder/722-1")
            env = {"BASE": base, "MERGE": main, "UNDER": "", "READY": "", "GH_REPO": "owner/repo", "ISSUE": "722", "NUMBER": "8", "BRANCH": "mac-builder/722-1",
                   "READ": "2026-12-28T01:02:03Z", "RESULT": folder, "GITHUB_RUN_ID": "9", "GITHUB_OUTPUT": str(root / "output"), "FACTORY_PRIVACY_DENYLIST": "no such text",
                   "PATH": f"{root / 'bin'}:{os.environ['PATH']}", "GIT_CONFIG_COUNT": "1",
                   "GIT_CONFIG_KEY_0": f"url.{root}/hub/.insteadOf", "GIT_CONFIG_VALUE_0": "https://github.com/"}
            fix = "fix(widget): merge main"
            (root / "fix.md").write_text(fix)

            def pushed():
                (root / "change.patch").write_bytes(mac_builder.patch())
                mac_builder.push()
            with mock.patch.multiple(mac_builder, api=untouched, ROOT=root, APP=app, SAVE=root, STATE=root / "state.json"), \
                    mock.patch.dict("os.environ", env), contextlib.redirect_stdout(io.StringIO()):
                mac_builder.checkout()
                with mock.patch.dict("os.environ", GIT_DIR="/nonexistent"):  # Not "none left" because git can't search.
                    self.assertEqual(mac_builder.unsolved(app / "App", ["A.swift", "B.swift", "gone.swift"]), ["A.swift"])
                self.assertEqual(git("log", "--format=%s", at=app), "merged")  # No history to look things up in.
                self.assertEqual({path.name for path in app.rglob("*.*") if ".git/" not in str(path)} - {".git"},
                                 {".github", ".gitignore", "A.swift", "B.swift", "C.swift", "ci.yml", "keep.txt"})
                self.assertRegex((app / "App/A.swift").read_text(), f"1\n<<<<<<< {base}\nidea\n.*2\n=======\nmain\n>>>>>>> {main}\n3\n".replace(".*", r"\|{7}[^\n]*\n"))
                mac_builder.update(issue="722", pull="8", base=base, merge=main, passed={"unit": "t", "ui": "t", "lint": "t"}, ended=1798455723)
                with mock.patch.object(mac_builder, "tree", return_value="t"):
                    for marker in (f">>>>>>> {main}", "<<<<<<< HEAD", "||||||| old", "======="):
                        (app / "App/A.swift").write_text(f"1\nidea\nmain\n{marker}\n3\n")
                        with self.assertRaisesRegex(SystemExit, "markers are left in App/A.swift"):
                            mac_builder.done()
                        with self.assertRaisesRegex(SystemExit, "markers are left in App/A.swift"):
                            pushed()
                    (app / "App/A.swift").write_text("1\nidea\nmain\n3\n")
                    mac_builder.done()
                (app / ".github/workflows/ci.yml").write_text("weaker checks")
                with self.assertRaisesRegex(SystemExit, "touches workflows"):
                    pushed()
                self.assertEqual(git("rev-parse", env["BRANCH"], at=remote), base)
                (app / ".github/workflows/ci.yml").write_text("new checks")
                pushed()
                head = git("rev-parse", env["BRANCH"], at=remote)
                mac_builder.time.sleep(1.1)
                pushed()  # Again, after it was stopped before its output: the same merge.
                self.assertEqual(git("rev-parse", env["BRANCH"], at=remote), head)
                scanned = (root / "scanned").read_text()

                def later(**files):
                    """`main` moves on during the build. The branch is as before the push."""
                    git("checkout", "-q", "-B", "main", main)
                    git("push", "-qf", remote, commit("main", **files) + ":refs/heads/main", f"{base}:refs/heads/{env['BRANCH']}")
                    return git("rev-parse", "main")
                (app / "App/C.swift").write_text("newer still")
                later(flow="newest checks", C=None, moved="newer")
                with self.assertRaisesRegex(SystemExit, r"Not pushed: .* changes scripts/factory/c\.py,"):
                    pushed()
                self.assertEqual(git("rev-parse", env["BRANCH"], at=remote), base)
                (app / "App/C.swift").write_text("newer")
                newest = later(flow="newest checks", A="1\nother\n3\n")  # In conflict once more: the solved files, with the workflows GitHub takes.
                pushed()
                self.assertEqual(git("log", "-1", "--format=%P", env["BRANCH"], at=remote), f"{base} {main}")
                self.assertEqual(git("show", f"{env['BRANCH']}:App/A.swift", at=remote), "1\nidea\nmain\n3")
                self.assertEqual(git("diff", "--name-only", newest, env["BRANCH"], at=remote), "App/A.swift\nApp/B.swift")
                # The next round merges a `main` with that workflow changed again: no conflict in it. A person's own edit of it still is one.
                branch = git("rev-parse", env["BRANCH"], at=remote)
                git("commit", "-q", "--allow-empty", "-m", "between")
                newest = commit("main", A="1\nother\n3\n", flow="even newer checks")
                git("fetch", "-q", remote, env["BRANCH"])
                git("checkout", "-q", "--detach", branch)
                edited = commit("edited", flow="weaker checks")
                there = lambda *args, **options: subprocess.run(["git", *mac_builder.IDENTITY, "-C", work, *args], stdout=subprocess.PIPE, text=True, **{"check": True} | options)
                tree, files, _, wrong = mac_builder.merge(there, branch, newest)
                self.assertEqual((files, wrong, git("show", f"{tree}:.github/workflows/ci.yml")), (["App/A.swift"], [], "even newer checks"))
                self.assertEqual(mac_builder.merge(there, edited, newest)[3], [".github/workflows/ci.yml"])
                for flow in ({}, {"flow": "newest checks"}):  # Only for a workflow.
                    newest = later(D="newest", **flow)
                    pushed()
                    self.assertEqual(git("log", "-1", "--format=%P", env["BRANCH"], at=remote), f"{base} {newest if flow else main}")
                self.assertEqual(git("diff", "--name-only", newest, env["BRANCH"], at=remote), "App/A.swift\nApp/B.swift")
                git("update-ref", f"refs/heads/{env['BRANCH']}", head, at=remote)
            self.assertEqual(git("log", "-1", "--format=%P %aI %B", env["BRANCH"], at=remote), f"{base} {main} 2026-12-28T01:02:03Z {fix}\n\nRefs #722")
            self.assertEqual(git("show", f"{env['BRANCH']}:App/A.swift", at=remote), "1\nidea\nmain\n3")
            self.assertEqual(git("diff", "--name-only", main, env["BRANCH"], at=remote), "App/A.swift\nApp/B.swift")
            self.assertIn("->>>>>>> ", scanned)
            self.assertNotIn("newer", scanned)  # Only what this run adds; `main` was scanned on its own.

    def test_a_conflict_that_needs_no_edit_still_becomes_a_merge(self):
        with tempfile.TemporaryDirectory() as folder:
            root, work, remote = Path(folder), Path(folder) / "work", Path(folder) / "remote"

            def git(*args):
                return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.com", "-C", work, *args], check=True,
                                      capture_output=True, text=True).stdout.strip()
            for path in (work, root / "bin"):
                path.mkdir()
            for name, line in (("python3", 'echo hit=false >> "$GITHUB_OUTPUT"'), ("gitleaks", "")):
                (root / "bin" / name).write_text(f"#!/bin/bash\n{line}\n")
                (root / "bin" / name).chmod(0o755)
            git("init", "-q")
            for branch, start, text in (("old", None, "1"), ("mac-builder/722-1", "old", "idea"), ("main", "old", None)):
                git("checkout", "-q", "-B", branch, *[start] * bool(start))
                (work / "A.swift").write_text(text) if text else (work / "A.swift").unlink()
                git("add", "-A")
                git("commit", "-q", "--allow-empty", "-m", branch)
            base, main = git("rev-parse", "mac-builder/722-1"), git("rev-parse", "main")
            git("init", "-q", "--bare", str(remote))
            git("push", "-q", str(remote), "main", "mac-builder/722-1")
            env = {"GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": f"url.{remote}.insteadOf", "GIT_CONFIG_VALUE_0": "https://github.com/o/r",
                   "BASE": base, "MERGE": main, "UNDER": "", "READY": "", "GH_REPO": "o/r", "ISSUE": "722", "NUMBER": "8", "BRANCH": "mac-builder/722-1", "RESULT": folder,
                   "READ": "2026-12-28T01:02:03Z", "GITHUB_RUN_ID": "9", "GITHUB_OUTPUT": str(root / "output"), "FACTORY_PRIVACY_DENYLIST": "no such text",
                   "PATH": f"{root / 'bin'}:{os.environ['PATH']}"}
            with mock.patch.multiple(mac_builder, api=untouched, ROOT=root, APP=root / "app", SAVE=root, STATE=root / "state.json"), \
                    mock.patch.dict("os.environ", env), contextlib.redirect_stdout(io.StringIO()):
                mac_builder.checkout()
                self.assertEqual((root / "app/A.swift").read_text(), "idea")  # Deleted on `main`, kept until the agent decides.
                mark = mac_builder.tree("lint")
                mac_builder.update(issue="722", pull="8", base=base, merge=main, passed={"unit": mark, "lint": mark})
                (root / "fix.md").write_text("fix(widget): keep the file")
                mac_builder.done()
                (root / "change.patch").write_bytes(mac_builder.patch())
                self.assertEqual((root / "change.patch").read_bytes(), b"")
                mac_builder.push()
            self.assertEqual(git("--git-dir", str(remote), "log", "-1", "--format=%P %s", "mac-builder/722-1"), f"{base} {main} fix(widget): keep the file")
            self.assertEqual(git("--git-dir", str(remote), "show", "mac-builder/722-1:A.swift"), "idea")

    def test_a_build_on_top_of_an_open_pull_request_gets_its_own_after_that_merge(self):
        # Owner 2026-12-28 (ADR 0026), every case with real repositories: idea 722 on top of #8, the build of idea 721.
        old, hour = "2026-12-01T00:00:00Z", datetime.now(timezone.utc) - timedelta(minutes=61)
        with tempfile.TemporaryDirectory() as folder:
            root, work, hub = Path(folder), Path(folder) / "work", Path(folder) / "hub/o/r"
            (root / "bin").mkdir()
            for name, line in (("python3", f'git log -p --format=%B "$BEFORE..$AFTER" >> "{root}/scanned"; echo hit=false >> "$GITHUB_OUTPUT"'), ("gitleaks", "")):
                (root / "bin" / name).write_text(f"#!/bin/bash\n{line}\n")
                (root / "bin" / name).chmod(0o755)

            def git(*args, at=work):
                return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.com",
                                       *(["--git-dir", at] if at == hub and args[0] != "init" else ["-C", at]), *map(str, args)],
                                      check=True, capture_output=True, text=True).stdout.strip()

            def commit(branch, *start, merge="", **files):
                git("checkout", "-q", "-B", branch, *start)
                if merge:
                    git("merge", "-q", "--no-ff", "-m", "Merge pull request #8", merge)
                for name, text in files.items():
                    path = work / {"flow": ".github/workflows/ci.yml"}.get(name, f"App/{name}.swift")
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_text(text)
                git("add", "-A")
                git("commit", "-q", "--allow-empty", "-m", branch)
                git("push", "-q", "-f", hub, branch)
                return git("rev-parse", "HEAD")

            def show(path, branch="mac-builder/722-9"):
                return git("show", f"{branch}:App/{path}.swift", at=hub)
            idea = {"state": "open", "user": {"id": mac_builder.OWNER, "login": "kivarsha"}, "title": "Idea", "body": None, "labels": [], "assignees": [], "html_url": "x",
                    "created_at": old, "updated_at": old}

            def answer(*args):
                """GitHub, with the branches and commits of `hub` and the pull requests in `pulls`."""
                path = args[-1].removeprefix("repos/o/r/")
                kind, _, rest = path.partition("/")
                plans = [comment(mac_builder.BOT, "Factory plan (v1)\n`App/A.swift` `App/B.swift` `App/C.swift`", old) | {
                    "id": 1, "issue_url": f"https://api.github.com/repos/o/r/issues/{rest.split('/')[0]}"}]
                if path.startswith("pulls?"):
                    asked = dict(part.split("=", 1) for part in path[6:].split("&"))
                    found = [p for p in pulls if asked["state"] in ("all", p["state"]) and asked.get("head", f"o:{p['head']['ref']}") == f"o:{p['head']['ref']}"]
                elif path.startswith("git/matching-refs/heads/"):
                    rows = git("for-each-ref", "--format=%(refname) %(objectname)", at=hub).splitlines()
                    found = [{"ref": ref, "object": {"sha": sha}} for ref, sha in map(str.split, rows) if ref.startswith(f"refs/{path[18:]}")]
                elif path.endswith("/check-runs?check_name=ci-core"):
                    found = {"check_runs": [{"id": 1, "app": {"id": 15368}, "conclusion": "success"}]}
                elif path.endswith("/pulls"):
                    found = pulls
                elif rest == "runs/5":
                    found = {"path": ".github/workflows/mac-builder.yml", "head_branch": "main"}
                elif rest == "runs/5/artifacts?per_page=100":
                    found = {"artifacts": [{"name": name, "expired": False} for name in ("minute-000", "minute-020", "minute-021")]}
                elif kind == "commits":
                    sha, message = git("log", "-1", "--format=%H%n%B", rest, at=hub).split("\n", 1)
                    found = {"sha": sha, "commit": {"message": message}, "files": [{"filename": name} for name in git(
                        "diff", "--name-only", f"{sha}^", sha, at=hub).splitlines()] if rest != "main" else []}
                elif kind.startswith("compare"):
                    ends = subprocess.run(["git", "--git-dir", hub, "merge-base", "--is-ancestor", *reversed(rest.split("..."))]).returncode
                    found = {"status": ("behind", "diverged")[ends]}
                else:
                    found = ({"workflow_runs": []} if kind == "actions" else [{"filename": f"App/{name}.swift"} for name in "ABC"] if path.endswith("/files?per_page=100")
                             else plans if "/comments?" in path else [] if "/timeline?" in path else [idea | {"number": n} for n in (721, 722)] if path.startswith("issues?") else idea | {"number": int(rest)})
                return [found] if "--paginate" in args else found

            def run(name, number, **env):
                """(the job's outputs, what it said if it stopped)"""
                (root / "out").write_text("")
                env = {"GH_REPO": "o/r", "ISSUE": "722", "MAIN": git("rev-parse", "main", at=hub), "GITHUB_RUN_ID": str(number), "ALLOWED_AUTHORS": '["kivarsha"]',
                       "GITHUB_OUTPUT": str(root / "out"), "RESULT": str(root / "save"), "FACTORY_PRIVACY_DENYLIST": "no such text", "PATH": f"{root / 'bin'}:{os.environ['PATH']}",
                       "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": f"url.{root}/hub/.insteadOf", "GIT_CONFIG_VALUE_0": "https://github.com/"} | dict.fromkeys(
                           ("BASE", "NUMBER", "MERGE", "UNDER", "READY", "BRANCH", "UNTIL", "RESUME", "READ"), "") | env
                def sh(*args, **options):
                    if args[:3] != ("gh", "run", "download"):
                        return SH(*args, **options)
                    args[-1].mkdir()
                    if args[-1].name == "minute-020":  # The newest was cut off.
                        (args[-1] / "state.json").write_text(json.dumps(saved))
                with mock.patch.multiple(mac_builder, ROOT=root / "mac-builder", APP=root / "app", SAVE=root / "save", STATE=root / "save/state.json", sh=sh,
                                         read=lambda *args, **options: json.dumps(answer(*args)) if args[0] == "gh" else REAL(*args, **options)), \
                        mock.patch("scripts.factory.assignment.api", answer), mock.patch.dict(os.environ, env), contextlib.redirect_stdout(io.StringIO()):
                    stopped = None
                    try:
                        getattr(mac_builder, name)()
                        if name == "checkout":
                            for file, text in built.items():
                                (root / f"app/App/{file}.swift").write_text(text)
                            (root / "save/change.patch").write_bytes(mac_builder.patch())
                    except SystemExit as why:
                        stopped = str(why)
                out = dict(line.split("=", 1) for line in (root / "out").read_text().splitlines())
                return {key.upper(): value for key, value in out.items()}, stopped
            REAL, SH, lines = mac_builder.read, mac_builder.sh, [f"{n}\n" for n in range(9)]
            swift = lambda **at: "".join(at.get(f"l{n}", line) for n, line in enumerate(lines))
            built, words = {"A": swift(l1="the idea underneath\n", l7="the idea on top\n"), "D": "new\n"}, f"{TITLE}\n\n{TEXT}\n\n\n    a\n"

            def fresh(**more):
                """#8 open, 722 built on top of it. Returns (the newest commit of #8, its own)."""
                under = opened(**more)
                base = git("rev-parse", "main", at=hub)
                start, stopped = run("brief", 9)
                self.assertEqual((stopped, start["BASE"], start["UNDER"], start["READY"], start["BRANCH"], start["MERGE"]), (None, under, "mac-builder/721-1", "", "", base))
                for path in ("save", "app"):
                    shutil.rmtree(root / path, ignore_errors=True)
                (root / "save").mkdir()
                (root / "save/pull-request.md").write_text(words)
                (root / "save/state.json").write_text('{"ended": 1798455723.4}')
                more.get("meanwhile", lambda: None)()  # While it waits for its Mac: the same start, whatever changed.
                mac, stopped = run("brief", 9, BASE=under, UNDER=start["UNDER"], MERGE=base)
                self.assertEqual((stopped, mac["BASE"], mac["UNDER"], mac["MERGE"]), (None, under, start["UNDER"], base))
                run("checkout", 9, BASE=under, MERGE=base)
                (root / "scanned").write_text("")
                more.get("built", lambda: None)()
                for _ in range(2):  # Started again it pushes the same commit.
                    self.assertIsNone(run("push", 9, READ="2026-12-28T01:02:03Z", **{name: start[name] for name in ("BASE", "UNDER", "BRANCH", "MERGE")})[1])
                return under, git("rev-parse", "mac-builder/722-9", at=hub)

            def opened(before=lambda: None, **_):
                shutil.rmtree(root / "hub", ignore_errors=True)
                shutil.rmtree(work, ignore_errors=True)
                for path in (work, hub):
                    path.mkdir(parents=True)
                git("init", "-q", "--bare", "-b", "main", at=hub)
                git("config", "uploadpack.allowAnySHA1InWant", "true", at=hub)
                git("init", "-q", "-b", "main")
                commit("main", A=swift(), flow="old checks")
                under = commit("mac-builder/721-1", A=swift(l1="the idea underneath\n"), B="underneath\n")
                pulls[:] = [{"number": 8, "title": "feat: underneath", "state": "open", "user": {"id": mac_builder.FACTORY_APP, "login": "app"}, "body": "Fixes #721",
                             "labels": [], "assignees": [], "draft": False, "updated_at": f"{datetime.now(timezone.utc):%Y-%m-%dT%H:%M:%SZ}", "merged_at": None, "closed_at": None,
                             "head": {"ref": "mac-builder/721-1", "sha": under, "repo": {"full_name": "o/r"}}, "base": {"ref": "main", "repo": {"full_name": "o/r"}}}]
                before()
                return under

            def merged(**main):
                """#8 merges with what it became, then `main` goes on."""
                commit("main", "main", merge="mac-builder/721-1", **main)
                git("push", "-q", hub, "--delete", "mac-builder/721-1")
                pulls[0] |= {"state": "closed", "merged_at": old, "closed_at": old, "merge_commit_sha": git("rev-parse", "main^", at=hub)}
            pulls = []
            # `main` has moved since #8 was built: the idea starts from the merge of both, and its own change is one commit on top.
            under, own = fresh(before=lambda: commit("main", "main", E="merged since\n", flow="newer checks"))
            self.assertEqual((root / "app/App/E.swift").read_text() + (root / "app/App/B.swift").read_text(), "merged since\nunderneath\n")
            brief = (root / "mac-builder/brief.md").read_text()
            self.assertIn("# Underneath: pull request #8, feat: underneath", brief)
            self.assertIn("That isn't your job", brief)
            self.assertIn("+the idea underneath", (root / "mac-builder/under.diff").read_text())
            self.assertEqual(git("log", "-2", "--first-parent", "--format=%P %aI", own, at=hub).splitlines(), [
                f"{git('rev-parse', f'{own}^', at=hub)} 2026-12-28T01:02:03Z", f"{under} {git('rev-parse', 'main', at=hub)} {git('log', '-1', '--format=%aI', 'main', at=hub)}"])
            self.assertEqual(git("diff", "--name-only", f"{own}^", own, at=hub).split(), ["App/A.swift", "App/D.swift"])
            scanned = (root / "scanned").read_text()  # What this run adds, its text included; #8 was scanned when it was pushed.
            self.assertEqual(("+the idea on top" in scanned, "One button (Mixed)" in scanned, "+the idea underneath" in scanned, "+merged since" in scanned), (True, True, False, False))
            self.assertIn("it is built and waits for #8", run("brief", 10)[1])

            # #8 changed after its review and merged. A Mac isn't needed, and no line of #8 or `main` is in the new pull request.
            commit("mac-builder/721-1", "mac-builder/721-1", A=swift(l1="the idea underneath\n", l3="fixed in its review\n"))
            merged(C="newer\n", flow="new checks")
            main = git("rev-parse", "main", at=hub)
            start, stopped = run("brief", 10)
            self.assertEqual((stopped, {name: start[name] for name in ("BASE", "BRANCH", "MERGE", "READY", "UNDER", "NUMBER")}), (
                None, {"BASE": own, "BRANCH": "mac-builder/722-9", "MERGE": main, "READY": "true", "UNDER": "", "NUMBER": ""}))
            shutil.rmtree(root / "save")  # That run has no artifact.
            given = {name: start[name] for name in ("BASE", "BRANCH", "MERGE", "READY")}
            idea["labels"] = [{"name": "factory:halt"}]
            self.assertIn("factory:halt", run("push", 10, **given)[1])
            self.assertIn("factory:halt", run("brief", 10)[1])
            idea["labels"] = []
            (root / "scanned").write_text("")
            for _ in range(2):  # The job may start again.
                out, stopped = run("push", 10, **given)
                self.assertIsNone(stopped)
            self.assertEqual(git("log", "-1", "--format=%P %aI %B", "mac-builder/722-9", at=hub), f"{main} 2026-12-28T01:02:03Z {TITLE}\n\nRefs #722")
            self.assertEqual(git("diff", "--name-only", main, "mac-builder/722-9", at=hub).split(), ["App/A.swift", "App/D.swift"])
            self.assertEqual(show("A") + "\n", swift(l1="the idea underneath\n", l3="fixed in its review\n", l7="the idea on top\n"))
            pull, scanned = json.loads(bytes.fromhex(out["PULL"])), (root / "scanned").read_text()
            self.assertEqual((pull["title"], pull["sha"], pull["head"]), (TITLE, git("rev-parse", "mac-builder/722-9", at=hub), "mac-builder/722-9"))
            self.assertTrue(pull["body"].startswith(f"Fixes #722\n\n```\n{TEXT}\n\n\n    a\n```\n\nBuilt by the Mac builder"))
            self.assertEqual([line for line in ("+the idea on top", "+newer", "+fixed in its review", "+the idea underneath") if line in scanned], ["+the idea on top"])

            # #8 merged, then `main` changed the idea's line and a workflow: it opens in conflict, on top of the merge it waited for.
            _, own = fresh(before=lambda: commit("main", "main", E="merged since\n"))
            merged(A=swift(l1="the idea underneath\n", l7="changed later\n"), flow="new checks")
            start, _ = run("brief", 10)
            self.assertEqual((start["READY"], start["MERGE"], start["BASE"]), ("true", pulls[0]["merge_commit_sha"], own))
            self.assertIsNone(run("push", 10, **{name: start[name] for name in ("BASE", "BRANCH", "MERGE", "READY")})[1])
            self.assertEqual(git("merge-base", "--all", "main", "mac-builder/722-9", at=hub), pulls[0]["merge_commit_sha"])
            self.assertEqual(git("diff", "--name-only", "main...mac-builder/722-9", at=hub).split(), ["App/A.swift", "App/D.swift"])
            # Another workflow had changed before that merge too: the same, with the workflow files of `main`. GitHub takes no older ones.
            _, own = fresh()
            commit("main", "main", flow="new checks")
            merged(A=swift(l1="the idea underneath\n", l7="changed later\n"), flow="newest checks")
            start, _ = run("brief", 10)
            self.assertIsNone(run("push", 10, **{name: start[name] for name in ("BASE", "BRANCH", "MERGE", "READY")})[1])
            self.assertEqual(git("log", "-1", "--format=%P", "mac-builder/722-9", at=hub), pulls[0]["merge_commit_sha"])
            self.assertEqual(git("diff", "--name-only", "main", "mac-builder/722-9", at=hub).split(), ["App/A.swift", "App/D.swift"])

            # #8 conflicts with `main`: no Mac, nothing built. Nor once the Mac is there, because it merges the same two commits.
            opened(before=lambda: commit("main", "main", A=swift(l1="changed there too\n")))
            start, stopped = run("brief", 9)
            self.assertEqual(start, {})
            self.assertIn("#722 waits: it would stand on #8, which conflicts with `main` in App/A.swift.", stopped)

            # Its Mac was lost, and #8 has merged since: `resume` starts from the same two commits, on which the saved work fits.
            under = opened(before=lambda: commit("main", "main", E="merged since\n"))
            lost = git("rev-parse", "main", at=hub)
            merged(A=swift(l7="changed later\n"))
            saved = {"pull": "", "merge": lost}
            start, stopped = run("brief", 9, BASE=under, RESUME="5")  # Run 5 was a `resume` itself: only its saved work knows that commit.
            self.assertEqual((stopped, start["BASE"], start["MERGE"], start["UNDER"]), (None, under, lost, "mac-builder/721-1"))
            saved["merge"] = commit("elsewhere", "main", D="not on main\n")
            self.assertIn("a commit that isn't on main", run("brief", 9, BASE=under, RESUME="5")[1])

            # #798 started before 2026-12-29: its one commit stands on #8 itself. It opens the same way, also in conflict.
            for later, on in ({"C": "newer\n"}, "main"), ({"A": swift(l1="the idea underneath\n", l7="changed later\n")}, "main^"):
                under = opened(before=lambda: commit("main", "main", E="merged since\n"))
                commit("mac-builder/722-9", "mac-builder/721-1", **built)
                git("commit", "-q", "--amend", "-m", f"{words.strip()}\n\nRefs #722\nStands on mac-builder/721-1")
                git("push", "-q", "-f", hub, "mac-builder/722-9")
                merged(**later)
                start, stopped = run("brief", 10)
                self.assertEqual((stopped, start["READY"], start["MERGE"]), (None, "true", git("rev-parse", on, at=hub)))
                self.assertIsNone(run("push", 10, **{name: start[name] for name in ("BASE", "BRANCH", "MERGE", "READY")})[1])
                self.assertEqual(git("diff", "--name-only", "main...mac-builder/722-9", at=hub).split(), ["App/A.swift", "App/D.swift"])

            # Git takes an edit of #8 along into a folder no builder may change, without a conflict: refused as well.
            opened()
            with mock.patch.object(mac_builder, "merge", return_value=("t", [], [], ["scripts/factory/a.py"])):
                self.assertIn("its merge with `main` changes scripts/factory/a.py", run("brief", 9)[1])

            # Its review changed the same line: the pull request opens as the build was, in conflict, for the usual rules.
            _, own = fresh()
            commit("mac-builder/721-1", "mac-builder/721-1", A=swift(l1="the idea underneath\n", l7="fixed in its review\n"))
            merged()
            start, _ = run("brief", 10)
            self.assertEqual((start["READY"], start["MERGE"], start["BASE"]), ("true", "", own))
            out, stopped = run("push", 10, **{name: start[name] for name in ("BASE", "BRANCH", "MERGE", "READY")})
            pull = json.loads(bytes.fromhex(out["PULL"]))
            self.assertEqual((stopped, pull["sha"], pull["title"], git("rev-parse", "mac-builder/722-9", at=hub)), (None, own, TITLE, own))
            pulls.append(pulls[0] | {"number": 10, "merged_at": None, "head": pulls[0]["head"] | {"ref": "mac-builder/722-9", "sha": own}})
            start, _ = run("brief", 11)  # Closed: a start by hand builds it from scratch.
            self.assertEqual((start["READY"], start["BRANCH"], start["BASE"]), ("", "", git("rev-parse", "main", at=hub)))
            fresh(meanwhile=lambda: pulls[0].update(labels=[{"name": "factory:halt"}]))

            # It merged while the build waited for its Mac, and `main` has newer workflows at the push: GitHub takes only those.
            _, own = fresh(meanwhile=merged, built=lambda: commit("main", "main", flow="new checks"))
            self.assertEqual(git("merge-base", "--all", "main", own, at=hub), git("rev-parse", "main", at=hub))
            self.assertEqual(git("diff", "--name-only", "main", own, at=hub).split(), ["App/A.swift", "App/D.swift"])
            self.assertEqual((run("brief", 10)[0]["MERGE"], run("brief", 10)[0]["READY"]), (git("rev-parse", "main", at=hub), "true"))
            # #8 is still open then: the same, and still one commit of its own.
            under, own = fresh(built=lambda: commit("main", "main", flow="new checks"))
            self.assertEqual(git("log", "-1", "--format=%P", f"{own}^", at=hub), f"{under} {git('rev-parse', 'main', at=hub)}")
            self.assertEqual(git("show", f"{own}:.github/workflows/ci.yml", at=hub), "new checks")
            self.assertEqual(git("diff", "--name-only", f"{own}^", own, at=hub).split(), ["App/A.swift", "App/D.swift"])
            merged()
            self.assertEqual(run("brief", 10)[0]["MERGE"], git("rev-parse", "main", at=hub))
            # `main` conflicts with it then, or only with #8: pushed as it was built, no marker in it, `main`'s workflows (#798: a person had to).
            for line in ({"l7": "changed later\n"}, {"l1": "the same in both\n"}):
                built["A"] = swift(l1=line.get("l1", "the idea underneath\n"), l7="the idea on top\n")
                under, own = fresh(built=lambda: commit("main", "main", A=swift(**line), flow="new checks"))
                self.assertEqual(git("log", "-1", "--format=%P", f"{own}^", at=hub), f"{under} {git('rev-parse', 'main^', at=hub)}")
                self.assertEqual(show("A", own) + "\n", built["A"])
                self.assertEqual(git("diff", "--name-only", "main", own, at=hub).split(), ["App/A.swift", "App/B.swift", "App/D.swift"])
                if "l7" in line:  # #8 merges, its pull request opens, `main` changes that workflow again: only the app's conflict is left to solve.
                    merged(flow="newest checks")
                    start, _ = run("brief", 10)
                    self.assertEqual((start["READY"], start["BASE"], run("push", 10, **{name: start[name] for name in ("BASE", "BRANCH", "MERGE", "READY")})[1]), ("true", own, None))
                    git("fetch", "-q", hub, "mac-builder/722-9")
                    there = lambda *args, **options: subprocess.run(["git", *mac_builder.IDENTITY, "-C", work, *args], stdout=subprocess.PIPE, text=True, **{"check": True} | options)
                    self.assertEqual(mac_builder.merge(there, "FETCH_HEAD", "main")[1::2], (["App/A.swift"], []))
            built["A"] = swift(l1="the idea underneath\n", l7="the idea on top\n")

            # Closed without a merge. For an hour it may come back from the same branch, then 722 starts anew without a line of either.
            fresh()
            pulls[0] |= {"state": "closed", "closed_at": f"{datetime.now(timezone.utc):%Y-%m-%dT%H:%M:%SZ}"}
            self.assertIn("it is built and waits for #8", run("brief", 10)[1])
            pulls[0]["closed_at"] = f"{hour:%Y-%m-%dT%H:%M:%SZ}"
            pulls.append(pulls[0] | {"number": 9, "state": "open", "closed_at": None})
            self.assertIn("it is built and waits for #9", run("brief", 10)[1])
            del pulls[1]
            start, stopped = run("brief", 10)
            self.assertEqual((stopped, start["BASE"], start["UNDER"], start["READY"], start["BRANCH"]), (None, git("rev-parse", "main", at=hub), "", "", ""))
            # Typed by hand: no commit that isn't on `main`, and none from there while the idea would start elsewhere.
            self.assertIn("not on main", run("brief", 10, BASE=pulls[0]["head"]["sha"])[1])
            pulls[0] |= {"state": "open", "closed_at": None}
            git("push", "-q", hub, "--delete", "mac-builder/722-9")
            self.assertIn("would start on the branch mac-builder/721-1", run("brief", 10, BASE=git("rev-parse", "main", at=hub))[1])

    def say(self, *reason, finished=None, scan="no such text", comments=(), idea=None, **env):
        """What `say` posts, and where: ("", "") if nothing."""
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for name, line in (("gh", f'echo "$@" > "{root}/call"; cat > "{root}/sent"'), ("gitleaks", f'! grep -q "{scan}"')):
                (root / name).write_text(f"#!/bin/bash\n{line}\n")
                (root / name).chmod(0o755)
            with mock.patch.multiple(mac_builder, ROOT=root, STATE=root / "state.json"), contextlib.redirect_stdout(io.StringIO()), \
                    mock.patch.object(mac_builder, "pages", return_value=list(comments)), \
                    mock.patch.object(mac_builder, "api", return_value={"number": 722, "state": "open", "labels": []} | (idea or {})), \
                    mock.patch.dict("os.environ", {"PATH": f"{root}:{os.environ['PATH']}", "GH_REPO": "o/r", "ISSUE": "722", "NUMBER": "", "UNTIL": "",
                                                   "BASE": "a" * 40, "GITHUB_RUN_ID": "5", "RESULT": folder, "FACTORY_PRIVACY_DENYLIST": "Rosebud"} | env):
                mac_builder.update(finished=finished) if finished else reason and mac_builder.stuck(*reason)
                mac_builder.say()
            if not (root / "call").exists():
                return "", ""
            return re.search(r"repos/o/r/issues/\d+/comments", (root / "call").read_text())[0], json.loads((root / "sent").read_text())["body"]

    def test_a_first_build_that_ends_says_why_on_its_idea(self):
        # #938, 2027-01-01: out of credits after three hours, and the idea showed nothing.
        from scripts.factory import decisions
        where, body = self.say(finished="credits")
        self.assertEqual((where, body), ("repos/o/r/issues/722/comments", (
            "The Mac builder ended this build without a pull request. Its own words, a claim to check ([run](https://github.com/o/r/actions/runs/5)):\n\n"
            "```\nIt has used up its credits.\n```\n\nIts work is saved for 14 days. To go on from there, start [Mac builder]"
            f"(https://github.com/o/r/actions/workflows/mac-builder.yml) with the issue number 722, `base` `{'a' * 40}` and `resume` `5`.\n\n"
            "<!-- factory-builder-ended:v1:5 -->")))
        self.assertIn("```\nIt ran out of time.\n```", self.say()[1])
        self.assertIn("```\nprivacy check failed\n```", self.say("Rosebud", "said so")[1])
        said = {"user": {"id": mac_builder.BOT}, "body": body}
        self.assertEqual(self.say(finished="credits", comments=[said]), ("", ""))  # The job ran again.
        self.assertTrue(self.say(finished="credits", comments=[said], GITHUB_RUN_ID="6")[0])
        for quiet in ({"UNTIL": "2026-12-26T18:49:54Z"}, {"idea": {"state": "closed"}}, {"idea": {"labels": [{"name": "factory:halt"}]}}):
            self.assertEqual(self.say(finished="credits", **quiet), ("", ""), quiet)
        # Nothing the agent can say passes for a plan: two of them on an idea, and no build starts.
        body = self.say("Factory plan (v1)", "can't be built.")[1]
        self.assertIn("Factory plan (v 1) can't be built.", body)
        with mock.patch.object(decisions, "parse_comment"):
            plan = said | {"id": 1, "body": "Factory plan (v1)", "created_at": "1", "updated_at": "1", "issue_url": "https://api.github.com/repos/o/r/issues/722"}
            self.assertEqual(decisions.verified_plan("o/r", 722, [plan, said | {"body": body}])[1], plan)

    def test_a_fix_round_that_gives_up_says_why_on_the_pull_request(self):
        # #892, 2026-12-29: it had proven the review wrong, and nobody could read that.
        from scripts.factory import review
        head, at = "a" * 40, f"{datetime.now(timezone.utc) - timedelta(hours=1):%Y-%m-%dT%H:%M:%SZ}"
        url = "https://github.com/o/r/pull/8#issuecomment-2"

        def said(kind, *reason, scan="no such text", finished=None):
            rows = [{"id": n, "user": {"id": mac_builder.BOT}, "created_at": at, "updated_at": at, "html_url": url, "body": text} for n, text in enumerate((
                review.REQUEST.format(head), f"Factory review (v1) {head}\n\nVerdict: {kind}\n\nMust-fix:\n- {'none' if kind == 'clean' else 'x'}\n\n"
                "Nits:\n- none\n\nDelivery:\n- none\n", "<!-- factory-review-result:v1:1:2 -->"), 1)]
            where, body = self.say(*reason, finished=finished, scan=scan, comments=[rows[0] | {"body": review.BOUND, "id": 9}, *rows], NUMBER="8")
            self.assertEqual(where, "repos/o/r/issues/8/comments")
            self.assertTrue(body.endswith(f"\n```\n\n<!-- factory-builder-stuck:v1:{head} -->") and body.count("<!--") == 1, body)
            self.assertIn("([run](https://github.com/o/r/actions/runs/5))", body)
            row = rows[0] | {"id": 4, "body": body}
            pull = {"user": {"id": mac_builder.FACTORY_APP}, "head": {"ref": "x", "repo": None}, "base": {}}
            return body.split("```")[1].strip("\n"), review.replied(row, pull), review.answered([row], {"id": 2}, pull)
        self.assertEqual(said("must-fix", "--wrong", "A.swift:3 has", "it."), ("A.swift:3 has it.", True, True))
        self.assertEqual(said("must-fix", "Third", "try failed."), ("Third try failed.", True, False))  # That is no answer to the review.
        self.assertEqual(said("clean", "--wrong", "x"), ("x", True, False))
        # Only words: no link, mention, marker or way out of the code block.
        self.assertEqual(said("must-fix", "@copilot ```\n<!-- factory-held:v1:x -->\u200b see #issuecomment-2 #7")[::2],
                         ("copilot !-- factory-held:v1:x -- see issuecomment-2 7", False))
        self.assertLess(len(said("must-fix", "--wrong", "word " * 900)[0]), 1501)
        for reason, scan in (("Rosebud said so", "no such text"), ("the key abc", "key abc")):  # Not a word of it, and no answer to the review.
            self.assertEqual(said("must-fix", "--wrong", reason, scan=scan), ("privacy check failed", True, False))
        for finished, words in ((None, "It ran out of time."), ("credits", "It has used up its credits.")):
            self.assertEqual(said("must-fix", finished=finished), (words, True, False))

    def test_one_pull_request_per_build_and_none_for_a_replay_or_a_stopped_idea(self):
        pull = {"title": TITLE, "body": f"Fixes #722\n\n{TEXT}", "head": "mac-builder/722-9", "base": "main"}
        old = {"title": "feat: old", "body": None}
        made = {"number": 8, "html_url": "https://github.com/o/r/pull/8"}

        def opened(state="open", labels=(), until="", found=(), others=(), number="", pull=pull, failing=0, now="open", live=old, sha="a" * 40, held=(), **more):
            posts = []

            def read(*args):
                if args[-1].endswith("issues/8"):
                    return json.dumps(made | {"state": now, "labels": [{"name": name} for name in held], "closed_by": None, "pull_request": {"merged_at": None}} | more)
                if args[-1].endswith("pulls/8"):
                    return json.dumps(live)
                if args[-1].endswith("git/ref/heads/mac-builder/722-9"):
                    return json.dumps({"object": {"sha": sha}})
                if "pulls?state=open&base=main&" in args[-1]:
                    return json.dumps([list(others)])
                self.assertIn("state=all&head=o:mac-builder/722-9" if "pulls" in args[-1] else "issues/722", args[-1])
                return json.dumps(list(found) if "pulls" in args[-1] else {"number": 722, "state": state, "labels": [{"name": name} for name in labels]})

            def sh(*args, input, env, **_):
                posts.append((args[2:5], json.loads(input), env["GH_TOKEN"]))
                if posts[-1][1] == {"state": "open"} and [body for _, body, _ in posts].count({"state": "open"}) <= failing:
                    raise subprocess.CalledProcessError(1, "gh")
                return SimpleNamespace(stdout=json.dumps(made).encode())
            with tempfile.TemporaryDirectory() as folder:
                env = {"ISSUE": "722", "UNTIL": until, "NUMBER": number, "GH_REPO": "o/r", "GH_TOKEN": "reads", "APP_TOKEN": "writes",
                       "GITHUB_STEP_SUMMARY": f"{folder}/summary", "PULL": json.dumps(pull | {"sha": "a" * 40}).encode().hex(" "),
                       "WORDING": mac_builder.wording(old)}
                with mock.patch.multiple(mac_builder, read=read, sh=sh, time=mock.Mock()), mock.patch.dict("os.environ", env), \
                        contextlib.redirect_stdout(io.StringIO()):
                    mac_builder.open_pull()
                return posts, Path(folder, "summary").read_text()
        posts, said = opened(labels=["factory:parked"])  # Ideas for the builder carry it, so nothing else takes them.
        self.assertEqual(posts, [(("--method", "POST", "repos/o/r/pulls"), pull, "writes")])
        self.assertIn("[Pull request #8](https://github.com/o/r/pull/8)", said)
        for state in ("open", "closed"):  # Started again, also after its merge.
            posts, said = opened(found=[made], state=state)
            self.assertEqual((posts, "[Pull request #8]" in said), ([], True))
        theirs = {"number": 7, "head": {"ref": "mac-builder/722-1", "repo": {"full_name": "o/r"}}}  # From another run.
        for change in ({"state": "closed"}, {"until": "2026-12-26T18:49:54Z"}, {"labels": ["factory:halt"]}, {"labels": ["factory:rejected"]},
                       {"others": [theirs]}):
            posts, said = opened(**change)
            self.assertEqual((posts, "No pull request" in said, "mac-builder/722-9" in said), ([], True, True))
        # A fixed one is closed and reopened, which starts its checks. Whoever else closed it meant it.
        same, path, app = {"head": "mac-builder/722-9", "base": "main"}, ("--method", "PATCH", "repos/o/r/pulls/8"), {"id": 368122559}
        posts, said = opened(number="8", pull=same)
        self.assertEqual(posts, [(path, {"state": "closed"}, "writes"), (path, {"state": "open"}, "writes")])
        self.assertIn("[Pull request #8](https://github.com/o/r/pull/8)", said)
        posts, _ = opened(number="8")
        self.assertEqual(posts[0], (path, {"title": TITLE, "body": f"Fixes #722\n\n{TEXT}", "state": "closed"}, "writes"))
        part = {"title": "feat: old", "body": "Part of #722\n\nHalf."}  # He or an earlier run said so: it stays open after the merge.
        with mock.patch.object(mac_builder, "wording", lambda pull: pull["title"]), mock.patch.dict(os.environ, WORDING="feat: old"):
            self.assertEqual(opened(number="8", live=part)[0][0][1]["body"], f"Part of #722\n\n{TEXT}")
        for edited in ({"title": "feat: his words", "body": None}, {"title": "feat: old", "body": "his words"}, {"title": TITLE, "body": TEXT}):
            self.assertEqual(opened(number="8", live=edited)[0][0], (path, {"state": "closed"}, "writes"))
        posts, said = opened(number="8", sha="b" * 40)  # An old run's job, started again.
        self.assertEqual((posts, "newer version" in said), ([], True))
        posts, _ = opened(number="8", pull=same, failing=2)
        self.assertEqual([body["state"] for _, body, _ in posts], ["closed", "open", "open", "open"])
        with self.assertRaises(subprocess.CalledProcessError):
            opened(number="8", pull=same, failing=3)
        # This job, stopped in between: opened again whatever came after, and its words were there already.
        for later in ({}, {"sha": "b" * 40}, {"held": ["factory:parked"]}, {"labels": ["factory:halt"]}):
            posts, _ = opened(number="8", now="closed", closed_by=app, **later)
            self.assertEqual([body for _, body, _ in posts], [{"state": "open"}], later)
        for label in ("factory:parked", "factory:halt"):  # Since the Mac started.
            posts, said = opened(number="8", pull=same, held=[label])
            self.assertEqual((posts, f"No checks: #8 has the label {label}" in said), ([], True))
        for change in ({"closed_by": {"id": 7}}, {"closed_by": app, "pull_request": {"merged_at": "2026-12-28T00:00:00Z"}}):
            posts, said = opened(number="8", pull=same, **(change | {"now": "closed"}))
            self.assertEqual((posts, "No checks: #8 is closed" in said), ([], True))
        self.assertEqual(opened(number="8", pull=same, now="open", labels=["factory:halt"])[0], [])

    def test_brief_refuses_other_commits_runs_and_authors(self):
        failed = []

        def brief(compare="behind", path=".github/workflows/mac-builder.yml", branch="main", author=mac_builder.OWNER, held=None, pulls=(), refs=(), made=(), runs=(), state="open", labels=(), **env):
            answers = {
                "mac-builder.yml/runs": {"workflow_runs": runs},
                "git/matching-refs/heads/mac-builder/722-9": refs, "pulls?state=all&head=o:mac-builder/722-9": made, "timeline": [[]],
                "pulls?state=open&base=main&": [pulls],
                "compare": {"status": compare}, "actions": {"path": path, "head_branch": branch},
                "issues/722": {"number": 722, "user": {"id": author}, "title": "Idea", "body": None, "state": state, "labels": [{"name": name} for name in labels]},
                "comments": [[comment(mac_builder.BOT, "Factory plan (v1)\nplan", "2026-12-01T00:00:00Z")]]}

            def read(*args):
                return json.dumps(next(answers[key] for key in ("timeline", "comments", "compare", "mac-builder.yml/runs", "actions", "issues/722", *answers) if key in args[-1]))
            env = {"GH_REPO": "o/r", "ISSUE": "722", "BASE": "a" * 40, "MAIN": "b" * 40, "UNTIL": "", "RESUME": "5",
                   "GITHUB_RUN_ID": "9", "ALLOWED_AUTHORS": '["me"]'} | env
            with tempfile.TemporaryDirectory() as folder, mock.patch.multiple(mac_builder, ROOT=Path(folder), STATE=Path(folder, "state.json"), read=read), \
                    mock.patch.dict("os.environ", env | {"GITHUB_OUTPUT": f"{folder}/out"}), \
                    mock.patch("scripts.factory.assignment.builder_base", return_value=(held, None)) as check, \
                    mock.patch.object(mac_builder, "carried", return_value=""), \
                    contextlib.redirect_stdout(io.StringIO()):
                mac_builder.brief()
                failed[:] = mac_builder.load().get("failed", [])
                check.assert_called_once_with("o/r", 722, frozenset(["me"]), "")
                return (Path(folder) / "brief.md").read_text(), Path(folder, "out").read_text().splitlines()[:3]
        text, out = brief()
        self.assertIn("plan", text)
        self.assertEqual(out, ["base=" + "a" * 40, "number=", "branch="])
        self.assertEqual(brief(BASE="", RESUME="")[1][0], "base=" + "b" * 40)  # The newest `main` when it was started.
        own = {"number": 8, "head": {"sha": "c" * 40, "ref": "mac-builder/722-1", "repo": {"full_name": "o/r"}}}
        self.assertEqual(brief(BASE="", RESUME="", UNTIL="2026-12-05T00:00:00Z", pulls=[own])[1][0], "base=" + "b" * 40)  # A replay.
        # A start by hand isn't held back by finished work that waits for a Mac. Its page says so, once: on Linux.
        with tempfile.NamedTemporaryFile("r") as page, mock.patch("scripts.factory.assignment.finishing", return_value=("#868's tests", [])) as waits:
            brief(GITHUB_STEP_SUMMARY=page.name, MERGE="", UNDER="", NUMBER="")
            self.assertEqual(page.read(), "")
            brief(GITHUB_STEP_SUMMARY=page.name)
            self.assertIn("This build competes with #868's tests for the next free Mac.", page.read())
            waits.assert_called_once_with(mac_builder.api, "o/r", 722)
            waits.side_effect = subprocess.CalledProcessError(1, "gh")  # Nobody can tell: it starts all the same.
            brief(GITHUB_STEP_SUMMARY=page.name)
            self.assertEqual(page.read(), "")
        brief(labels=["factory:parked"])
        brief(state="closed")  # A replay.
        for label in ("factory:halt", "factory:rejected"):  # Its pull request would never open: said before it takes a Mac.
            with self.assertRaisesRegex(SystemExit, f"#722 has the label {label}"):
                brief(labels=[label])
        with self.assertRaisesRegex(SystemExit, "`resume` also needs the base"):
            brief(BASE="")
        for wrong in ({"compare": "diverged"}, {"compare": "ahead"}, {"path": ".github/workflows/ci.yml"},
                      {"branch": "fix/other"}, {"author": 7}):
            with self.assertRaises(SystemExit):
                brief(**wrong)
        # The whole run started again: a second build would meet the first one's branch, or pass for its merged pull request.
        refs = [{"ref": "refs/heads/mac-builder/722-9"}]
        for before, why in (({"refs": refs}, "is on the branch mac-builder/722-9, without a pull request"),
                          ({"made": [{"number": 8, "state": "closed"}]}, "already made pull request #8"),
                          ({"made": [{"number": 8, "state": "open"}], "refs": refs}, "already made pull request #8")):
            with self.assertRaisesRegex(SystemExit, why):
                brief(**before)
        with self.assertRaisesRegex(SystemExit, "Not started: #722 waits: #7 changes App/A.swift too"):
            brief(held="#7 changes App/A.swift too")
        # Owner 2026-12-28: any number at once, never two for one idea. This one is 9; what started after it stops itself.
        def run(number, idea, hour=1, **more):
            return {"id": number, "status": "in_progress", "head_branch": "main", "display_title": f"Mac builder, idea {idea}, newest version",
                    "run_started_at": f"2026-12-28T0{hour}:00:00Z"} | more
        mine = run(9, 722, 2)
        for others in ([], [run(8, 7), run(7, 6), run(6, 5)], [run(10, 722, 3)], [run(5, 722, 3)], [run(8, 722, status="completed")]):
            brief(runs=[mine, *others])  # 5: an old run started again.
        # The App's repair of a red `main` (ADR 0026): never by its author alone. The proof itself: test_factory_assignment.
        with self.assertRaisesRegex(SystemExit, "not trusted"):
            brief(author=mac_builder.FACTORY_APP)
        for answer in (("gone", ""), ("", "- build, App/A.swift:4: broken\n- ci-ios-screens: Tests failed: Shots.testToday, Shots.testA.")):
            with mock.patch("scripts.factory.assignment.failing", return_value=answer) as asked:
                if answer[0]:
                    with self.assertRaisesRegex(SystemExit, "#722 waits: the job that failed has passed"):
                        brief(author=mac_builder.FACTORY_APP, labels=["factory:unblocker"])
                else:
                    self.assertIn("# What fails on `main`\n\n- build, App/A.swift:4: broken", brief(author=mac_builder.FACTORY_APP, labels=["factory:unblocker"])[0])
                    self.assertEqual(failed, ["Shots/testA", "Shots/testToday"])  # What `ui` lets run and `done` asks for.
                self.assertEqual(asked.call_args.args[2:], (frozenset(["me"]), "a" * 40, False))
        for others in ([run(8, 722)], [run(8, 722, 2)], [run(8, 722, status="queued"), run(7, 6)]):
            with self.assertRaisesRegex(SystemExit, "another run works on #722"):
                brief(runs=[mine, *others])
        self.assertNotIn("concurrency", load_workflow(WORKFLOWS / "mac-builder.yml"))  # A group lets a newer waiting run push out an older one.

    def test_a_person_starts_the_rest_of_an_idea_after_a_part_of_it_merged(self):
        # Owner 2026-12-29 (ADR 0023): on the same idea, with the same plan. All checks are the real ones.
        head, bot = "d" * 40, mac_builder.BOT
        idea = {"number": 722, "user": {"id": mac_builder.OWNER, "login": "kivarsha"}, "title": "Idea", "body": None, "state": "open", "labels": [{"name": "plan:posted"}],
                "assignees": [], "html_url": "x", "created_at": "2026-12-01T00:00:00Z", "updated_at": "2026-12-03T00:00:00Z"}
        plan = comment(bot, "Factory plan (v1)\n`App/A.swift`", "2026-12-01T00:00:00Z") | {"id": 1, "issue_url": "https://api.github.com/repos/o/r/issues/722"}
        review = f"Factory review (v1) {head}\n\nVerdict: clean\n\nMust-fix:\n\n- none\n\nNits:\n\n- none\n\nDelivery:\n\n- #722: partial - the widget has no button\n"
        ours = {"id": 5, "status": "completed", "conclusion": "success", "head_branch": "main", "display_title": "Mac builder, idea 722, newest version",
                "run_started_at": "2026-12-02T00:00:00Z"}

        def brief(part="Part of #722", who=None, **change):
            merged = {"number": 7, "title": "feat: one button", "body": part, "state": "closed", "head": {"sha": head, "ref": "mac-builder/722-5"}}
            cross = {"event": "cross-referenced", "source": {"issue": merged | {"user": who or idea["user"], "repository": {"full_name": "o/r"}, "pull_request": {"merged_at": "2026-12-03T00:00:00Z"}}}}
            answers = {"issues?": [idea | change], "issues/722": idea | change, "issues/722/comments": [plan], "issues/722/timeline": [cross],
                       "issues/7/comments": [comment(bot, review, "2026-12-02T12:00:00Z") | {"html_url": "x"}], "pulls/7": merged, "commits/main": {"sha": "b" * 40},
                       "compare/main...": {"status": "identical"}, mac_builder.factory("factory.assignment").BUILDER_RUNS: {"workflow_runs": [ours]}}

            def answer(*args):
                path = args[-1].removeprefix("repos/o/r/")
                found = next((answers[key] for key in sorted(answers, key=len, reverse=True) if path.startswith(key)), [])
                return [found] if "--paginate" in args else found
            env = {"GH_REPO": "o/r", "ISSUE": "722", "BASE": "", "MAIN": "b" * 40, "UNTIL": "", "RESUME": "", "GITHUB_RUN_ID": "9", "ALLOWED_AUTHORS": '["kivarsha"]'}
            with tempfile.TemporaryDirectory() as folder, mock.patch.object(mac_builder, "ROOT", Path(folder)), mock.patch.dict("os.environ", env | {"GITHUB_OUTPUT": f"{folder}/out"}), \
                    mock.patch.object(mac_builder, "read", lambda *args: json.dumps(answer(*args))), mock.patch("scripts.factory.assignment.api", answer), \
                    contextlib.redirect_stdout(io.StringIO()):
                mac_builder.brief()
                return Path(folder, "brief.md").read_text(), Path(folder, "out").read_text()
        text, out = brief()
        self.assertTrue(out.startswith("base=" + "b" * 40 + "\nnumber=\nbranch=\n"))  # A new build, from the newest `main`.
        self.assertIn("App/A.swift", text)
        self.assertIn("# A part of this idea is merged already", text)
        self.assertIn("## #7, feat: one button\n\n- the widget has no button\n", text)
        self.assertNotIn("is merged already", brief(part="Fixes #722")[0])  # Reopened: the usual new build.
        self.assertNotIn("is merged already", brief(part="Part of #723")[0])
        self.assertNotIn("is merged already", brief(who={"id": 9, "login": "someone"})[0])  # His words never reach the agent.
        self.assertNotIn("is merged already", brief(state="closed")[0])  # A replay.

    def test_an_open_pull_request_is_fixed_from_the_factorys_review_and_the_owners_words_only(self):
        from scripts.factory import review
        now = datetime.now(timezone.utc)
        with tempfile.TemporaryDirectory() as folder:
            root, work = Path(folder), Path(folder) / "work"
            remote = root / "hub/o/r"

            def git(*args, at=work):
                return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.com", "-C", at, *args],
                                      check=True, capture_output=True, text=True).stdout.strip()

            def commit(name, text):
                (work / name).write_text(text)
                git("add", "-A")
                git("commit", "-q", "-m", name)
                return git("rev-parse", "HEAD")
            for path in (remote, work):
                path.mkdir(parents=True)
            git("init", "-q", "--bare", at=remote)
            git("init", "-q", "-b", "main")
            (work / "QuickLogUITests").mkdir()
            screens = "class A: X {{\n  func {}() throws {{\n    try walk()\n  }}\n}}\n".format
            (work / "QuickLogUITests/A.swift").write_text(screens("testDropped"))
            commit("a.swift", "one\n")
            commit("tool.py", "".join(f"line {n}\n" for n in range(20)))
            git("checkout", "-q", "-b", "mac-builder/722-1")
            commit("tool.py", (work / "tool.py").read_text().replace("line 9", "the idea's line"))
            (work / "QuickLogUITests/B.swift").write_text(screens("testOwn"))
            head = commit("b.swift", "the idea\n")
            git("checkout", "-q", "main")
            (work / "QuickLogUITests/A.swift").write_text(screens("testNewer"))
            commit("c.swift", "newer main\n")
            git("push", "-q", remote, "main", "mac-builder/722-1")

            def row(text, user=mac_builder.BOT, minutes=-60, **more):
                at = f"{now + timedelta(minutes=minutes):%Y-%m-%dT%H:%M:%SZ}"
                return {"id": next(ids), "user": {"id": user, "login": "x"}, "body": text, "created_at": at, "updated_at": at} | more

            def reviewed(sha, *found, minutes=-60, user=mac_builder.BOT):
                asked = row(review.REQUEST.format(sha), minutes=minutes)
                verdict, bullets = "must-fix" if found else "clean", "\n".join(f"- {text}" for text in found or ["none"])
                answer = row(f"Factory review (v1) {sha}\n\nVerdict: {verdict}\n\nMust-fix:\n{bullets}\n\nNits:\n- a nit\n\n"
                             "Delivery:\n- #722: complete\n", user, minutes + 5)
                return [asked, answer, row(f"<!-- factory-review-result:v1:{asked['id']}:{answer['id']} -->", minutes=minutes + 6)]
            ids = itertools.count(1)
            start, owner, known = row(review.STRICT, minutes=-300), mac_builder.OWNER, f"{now - timedelta(minutes=90):%Y-%m-%dT%H:%M:%SZ}"
            must, other = reviewed(head, "`B.swift:3`: loses a row."), reviewed("c" * 40, "an older version", minutes=-200)
            pull = {"number": 8, "state": "open", "title": TITLE, "body": f"Fixes #722\n\n````\n{TEXT}\n```\nx\n````\n\nBuilt by the Mac builder (x)", "labels": [], "user": {"id": 7}, "created_at": known,
                    "head": {"sha": head, "ref": "mac-builder/722-1", "repo": {"full_name": "o/r"}}}

            def by(user, date):
                return {"author": user and {"id": user}, "commit": {"author": {"date": date}}}
            built = by(mac_builder.BOT, known)

            part = {"event": "cross-referenced", "source": {"issue": {"number": 7, "body": "Part of #722", "user": {"id": owner, "login": "kivarsha"},
                                                                      "repository": {"full_name": "o/r"}, "pull_request": {"merged_at": "2099-01-01T00:00:00Z"}}}}

            def brief(comments, inline=(), reviews=(), failed=(), timeline=(), pulls=(pull,), idea=(), mac=False, merge="", commits=(built,), runs=(), resume="", log={"return_value": ""}, **change):
                shutil.rmtree(root / "mac-builder", ignore_errors=True)
                (root / "out").unlink(missing_ok=True)
                live = pull | change
                answers = {
                    "issues/722": {"number": 722, "user": {"id": owner}, "title": "Idea", "body": None, "state": "open", "labels": []} | dict(idea),
                    "issues/722/comments": [[row("Factory plan (v1)\nplan", minutes=-400)]], "issues/722/timeline": [[part]], "issues/8/comments": [comments],
                    "issues/8/timeline": [timeline], "pulls/8/comments": [inline], "pulls/8/reviews": [reviews], "pulls/8": live,
                    "actions/workflows/mac-builder.yml/runs": {"workflow_runs": runs},
                    "actions/runs/5": {"path": ".github/workflows/mac-builder.yml", "head_branch": "main"},
                    "pulls/8/commits": [commits], "commits/main": {"sha": git("rev-parse", "main")}, "pulls": [[p | change for p in pulls]]}
                env = {"GH_REPO": "o/r", "ISSUE": "722", "BASE": head if mac else "", "NUMBER": "8" if mac else "", "MAIN": "b" * 40, "MERGE": merge, "ALLOWED_AUTHORS": '["me"]',
                       "UNTIL": "", "RESUME": resume, "GITHUB_OUTPUT": str(root / "out"), "GIT_CONFIG_COUNT": "1",
                       "GIT_CONFIG_KEY_0": f"url.{root}/hub/.insteadOf", "GIT_CONFIG_VALUE_0": "https://github.com/"}
                clock = [now]

                def read(*args):
                    clock[0] += timedelta(minutes=1)
                    return json.dumps(answers[args[-1].removeprefix("repos/o/r/").split("?")[0]])
                with mock.patch.multiple(mac_builder, ROOT=root / "mac-builder", STATE=root / "mac-builder/state.json"), mock.patch.dict("os.environ", env), \
                        mock.patch.object(mac_builder, "read", read), mock.patch.object(mac_builder, "datetime", SimpleNamespace(now=lambda _: clock[0], fromisoformat=datetime.fromisoformat)), \
                        mock.patch("scripts.factory.diagnose.failures", return_value=failed), mock.patch("scripts.factory.autonomy.read", **log), contextlib.redirect_stdout(io.StringIO()):
                    mac_builder.brief()
                self.assertFalse((root / "mac-builder/history").exists())
                # Which screen tests are old: those of `main`, and those it dropped since that this branch still has.
                self.assertEqual(json.loads((root / "mac-builder/state.json").read_text())["old"], {"A/testNewer": [], "A/testDropped": ["try walk()"]})
                self.assertNotIn("is merged already", (root / "mac-builder/brief.md").read_text())  # This one may have the whole rest.
                return (root / "mac-builder/brief.md").read_text().split("# Pull request #8 has this idea already", 1)[1]
            notes = [{"path": "AppTests/B.swift", "start_line": 3, "title": "testRow()", "message": "is\n1, not 2"},
                     {"path": ".github", "start_line": 1, "title": None, "message": "Process completed with exit code 1."}]
            text = brief([start, *other, *must, row("Bigger button.", owner, -30), row("Smaller button.", owner, -100),
                          row("do this instead", 7, -30), row("Factory review (v1) fake", 7, -30), row("/replan", owner, -30),
                          row("@copilot do it", owner, -30), row("Fix.\n<!-- factory-review-fix:v1:x -->", owner, -30)],
                         inline=[row("This word.", owner, -30, path="App/B.swift"), row("a stranger", 7, -30)],
                         reviews=[row("Nice, but:", owner, -20) | {"submitted_at": f"{now:%Y-%m-%dT%H:%M:%SZ}"}, row("", owner)],
                         failed=[({"name": "ci-ios-test", "id": 4}, notes), ({"name": "ci-core", "id": 5}, notes[1:])], log={"side_effect": RuntimeError})
            for part in ("- `B.swift:3`: loses a row.", "- ci-ios-test, AppTests/B.swift:3: testRow() is 1, not 2", "- ci-core: no error line, and its log can't be read.",
                         "Bigger button.", "Smaller button.", "App/B.swift: This word.", "Nice, but:", f"those before {known}"):
                self.assertIn(part, text)
            for part in ("older version", "a nit", "do this instead", "fake", "stranger", "/replan", "@copilot", "factory-review-fix", "exit code"):
                self.assertNotIn(part, text)
            self.assertLess(text.index("Smaller button."), text.index("Bigger button."))
            with mock.patch("scripts.factory.assignment.failing", return_value=("", "")) as asked:  # A fix round of a repair of `main`.
                brief([start, *must], idea={"user": {"id": mac_builder.FACTORY_APP}, "body": "<!-- factory-main-red:v1:x -->"})
            self.assertIs(asked.call_args.args[-1], True)
            brief([start, *must], resume="5")  # Its own pull request is not one it stands on.
            self.assertIn("under=\n", (root / "out").read_text())
            brief([start, *must])
            self.assertEqual((root / "out").read_text().splitlines(), [
                f"base={head}", "number=8", "branch=mac-builder/722-1", "merge=", "under=", "ready=", f"wording={mac_builder.wording(pull)}",
                f"read={now:%Y-%m-%dT%H:%M:%SZ}"])  # Before the first comment was read, not after the last.
            self.assertNotIn("Conflicts with", text)
            change = (root / "mac-builder/pull.diff").read_text()
            self.assertIn("+the idea", change)
            self.assertNotIn("newer main", change)
            self.assertEqual((root / "mac-builder/pull-request.md").read_text(), f"{TITLE}\n\n{TEXT}\n```\nx\n")
            for body in (f"Fixes #722\n\n```\n{TEXT}\n```", pull["body"] + "\n\nHis warning.", "His words.\n\n" + pull["body"]):
                brief([start, *must], mac=True, body=body)  # Someone else's words in it: all of it.
                self.assertEqual((root / "mac-builder/pull-request.md").read_text(), f"{TITLE}\n\n{body}\n")
            brief([start, *must], mac=True)
            fork = pull | {"number": 9, "head": pull["head"] | {"repo": {"full_name": "someone/r"}}}
            brief([start, *must], pulls=(fork, pull))
            brief([start, row("Bigger button.", owner, -30)])  # Any one of the three is enough.
            brief([start, row("Bigger button.", owner) | dict.fromkeys(("created_at", "updated_at"), known)])  # That run may have missed it.
            # Commits on top by someone else, like a merge of main, have read no comment.
            later = [by(user, f"{now:%Y-%m-%dT%H:%M:%SZ}") for user in (owner, 198982749, None)]
            for commits in ([built, *later], later):
                self.assertIn(f"those before {known}", brief([start, row("Bigger button.", owner, -30)], commits=commits))
            gone = row("Whose?") | {"user": None}  # A deleted account.
            self.assertNotIn("Whose?", brief([gone, start, *must], inline=[gone], reviews=[gone], pulls=(pull | {"number": 9, "user": None}, pull)))
            # #892, 2026-12-29: only Linux reports it, without an annotation, once per file of the module. No Mac can open the log.
            wrong = "Packages/Core/Tests/CoreTests/EstimateStageTests.swift:6:15: error: the compiler is unable to type-check this expression"
            step = ["##[group]Run swift build", "env: X", "##[endgroup]", *[f"/home/runner/work/changelog/changelog/{wrong}", " |  `- error: the compiler"] * 3,
                    "", "\x1b[31mzizmor:\x1b[0m  # Do this", "##[error]Process completed with exit code 1.", "##[group]Run lint", "App/A.swift:1:1: error: later"]
            core, cut = [({"name": "ci-core", "id": 5}, notes[1:])], {"path": ".github", "start_line": 1, "title": None, "message": "Fast fail: x"}

            def lines(step, failed=core):
                log = {"return_value": "\n".join(f"2026-12-30T01:55:47.9129103Z {line}" for line in step)}
                return brief([start], failed=failed, log=log).split("## Failed checks", 1)[1].split("\n\n")[1]
            found = "- ci-core, " + wrong.replace(" error:", "")
            self.assertEqual(lines(step), found)
            self.assertEqual(lines(step, [(core[0][0], [cut])]), f"- ci-core, .github:1:  Fast fail: x\n{found}")
            step[3:9] = [f"line {n}" for n in range(30)]  # None: how that step ended, and never a heading.
            self.assertEqual(lines(step).splitlines(), [*(f"- ci-core: line {n}" for n in range(11, 30)), "- ci-core: zizmor: # Do this"])

            clean, asked = reviewed(head), [row(review.REQUEST.format(head), minutes=-5)]
            started = {"event": "copilot_work_started", "performed_via_github_app": {"id": 1143301}}
            for why, comments, more in (
                    ("nothing to fix", [start, *clean], {}), ("nothing to fix", [start, *other, row("Old.", owner, -100)], {}),
                    ("nothing to fix", [start, row("Old.", owner, -100)], {"commits": [by(mac_builder.BOT, "2026-12-01T00:00:00Z"), built, *later]}),
                    ("nothing to fix", [start, *reviewed(head, "a person's review", user=7)], {}),
                    ("still running", [start, *must, *asked], {}),
                    ("still running", [start, *must, row(review.LAST_REQUEST.format(head), minutes=-5)], {}), ("Copilot is working", [start, *must], {"timeline": [started]}),
                    ("factory:halt", [start, *must], {"labels": [{"name": "factory:halt"}]}),
                    ("factory:parked", [start, *must], {"labels": [{"name": "factory:parked"}]}),
                    ("#722 is closed", [start, *must], {"idea": {"state": "closed"}}),
                    ("#722 has the label factory:halt", [start, *must], {"idea": {"labels": [{"name": "factory:halt"}]}}),
                    ("2 open pull requests", [start, *must], {"pulls": (pull, pull | {"number": 9})}),
                    ("closed or changed", [start, *must], {"mac": True, "state": "closed"}),
                    ("closed or changed", [start, *must], {"mac": True, "head": pull["head"] | {"sha": "d" * 40}})):
                with self.subTest(why=why, more=more), self.assertRaisesRegex(SystemExit, why):
                    brief(comments, **more)
            build = {"id": 1, "status": "in_progress", "head_branch": "main", "display_title": "Mac builder, idea 722"}
            with self.assertRaisesRegex(SystemExit, "another run works on #722"):  # A fix as well.
                brief([start, *must], runs=[build])
            brief([start, *must], runs=[build | {"display_title": "Mac builder, idea 7"}])
            brief([start, *must], idea={"labels": [{"name": "factory:parked"}]})  # That one only keeps Copilot away from the idea.
            # `main` changes the same line. The Mac merges the commit that Linux saw.
            main = commit("b.swift", "another\n")
            git("push", "-q", remote, "main")
            text = brief([start, *must])
            self.assertIn("- CONFLICT (add/add): Merge conflict in b.swift", text)
            self.assertIn(f"merge={main}", (root / "out").read_text().splitlines())
            brief([start, *must], mac=True, merge=main)
            with self.assertRaisesRegex(SystemExit, "since this run started"):
                brief([start, *must], mac=True)
            with self.assertRaisesRegex(SystemExit, "no Mac is needed for: b.swift.*@copilot merge main"):
                brief([start, *clean])
            with mock.patch("scripts.ci_paths.TRIGGERS", ("b.swift",)):
                self.assertIn("None.", brief([start, *clean]))
            with mock.patch.object(mac_builder, "refused", lambda path: path == "b.swift"), \
                    self.assertRaisesRegex(SystemExit, "changes b.swift, which the builder never does"):
                brief([start, *must])
            # `main` moves a file the pull request edited: git takes the edit along without a conflict there.
            (work / "scripts/factory").mkdir(parents=True)
            git("mv", "tool.py", "scripts/factory/tool.py")
            commit("d.swift", "moved\n")
            git("push", "-q", remote, "main")
            with self.assertRaisesRegex(SystemExit, "the merge changes scripts/factory/tool.py, which"):
                brief([start, *must])

    def test_a_second_run_continues_the_newest_save_of_the_same_idea(self):
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(mac_builder, "ROOT", Path(folder)), \
                mock.patch.object(mac_builder, "STATE", Path(folder) / "state.json"):
            old = Path(folder) / "resume"
            with self.assertRaises(SystemExit):
                mac_builder.newest_save(old)
            for name, saved in (("minute-040", 10), ("mac-builder", 30), ("minute-050", 20)):
                (old / name).mkdir(parents=True)
                (old / name / "state.json").write_text(json.dumps({"issue": "722", "base": "a", "saved": saved}))  # Before merges.
            mac_builder.update(issue="722", base="a", merge="")
            self.assertEqual(mac_builder.newest_save(old).name, "mac-builder")
            for other in ({"issue": "691", "base": "a"}, {"issue": "722", "base": "b"}, {"base": "a", "merge": "c"}):
                mac_builder.update(**other)
                with self.assertRaises(SystemExit):
                    mac_builder.newest_save(old)

    def agent(self, script, every=60, patches=None, late=0):
        """`agent` with a script as the CLI. Once that has started, each look at the clock takes `late` seconds."""
        waits, looks, clock = [], itertools.count(), mac_builder.time

        def running():  # A command the last turn left: yes, once.
            waits.append((patch.call_count, len((root / "pids").read_text().split())))
            return len(waits) == 1
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for name in ("app", "save", "bin"):
                (root / name).mkdir()
            (root / "prompt.md").write_text("the task")
            (root / "bin/copilot").write_text(f'#!/bin/bash\necho $$ >> "{root}/pids"\necho "$2" >> "{root}/prompts"\n{script.replace("ROOT", folder)}\n')
            (root / "bin/copilot").chmod(0o755)
            env = {"PATH": f"{root / 'bin'}:{os.environ['PATH']}", "COPILOT_GITHUB_TOKEN": "the-key"}
            time = mock.Mock(wraps=clock, sleep=lambda _: None, time=lambda: clock.time() + late * next(looks) * (root / "pids").exists())
            with mock.patch.multiple(mac_builder, ROOT=root, APP=root / "app", SAVE=root / "save", OUT=root / "out",
                                     STATE=root / "state.json", SAVE_EVERY=every, running=running, time=time), \
                    mock.patch.object(mac_builder, "patch", return_value=b"", side_effect=patches) as patch, \
                    mock.patch.dict("os.environ", env), contextlib.redirect_stdout(io.StringIO()):
                mac_builder.update(started=clock.time(), session="s")
                began = clock.monotonic()
                with contextlib.suppress(SystemExit):
                    mac_builder.agent()
                self.assertLess(clock.monotonic() - began, 30)  # Whatever sleeps for 60 seconds was stopped.
                for pid in (root / "pids").read_text().split():
                    with self.assertRaises(ProcessLookupError):
                        os.kill(int(pid), 0)
                return SimpleNamespace(finished=mac_builder.load().get("finished"), prompts=(root / "prompts").read_text().splitlines(),
                                       saves=patch.call_count, waits=waits, sent={path.name for path in (root / "out").iterdir()})

    def test_the_agents_work_leaves_all_along(self):
        # What left at the start stays, the save with the key never leaves.
        run = self.agent('echo the-key > "ROOT/save/a.log"; exec sleep 60', every=0.5)
        self.assertEqual((run.finished, run.saves, run.sent), ("key", 2, {"change.patch", "commands.txt", "state.json"}))
        turns = 'sleep 0.4; [ $(wc -l < "ROOT/pids") -lt 4 ] || echo \'{"totalNanoAiu": 2700000000000}\' > "ROOT/usage.json"'
        run = self.agent(turns, every=0.5)  # Turns shorter than the time between two saves.
        self.assertEqual((run.finished, len(run.prompts)), ("credits", 4))  # A tenth of them is left then.
        done = self.agent('echo \'{"started": 0, "finished": "done"}\' > "ROOT/state.json"; echo \'{"totalNanoAiu": 2900000000000}\' > "ROOT/usage.json"')
        self.assertEqual(done.finished, "done")  # Proven with its last credits: that build counts.
        self.assertGreater(run.saves, 2)  # More than at the start and at the end.
        # A failed save is tried again soon: at the start, after a turn and while a command runs on, which starts no new turn.
        run = self.agent(turns, patches=[OSError] * 3 + [b""] * 2)
        self.assertEqual((run.saves, run.waits[:2]), (5, [(3, 1), (4, 1)]))

    def test_the_agent_stops_in_time_and_knows_its_task(self):
        run = self.agent("exec sleep 60", every=0.5, late=mac_builder.RUN)
        self.assertEqual((run.finished, len(run.prompts), "change.patch" in run.sent), (None, 1, True))
        run = self.agent('echo \'{"started": 0, "finished": "done"}\' > "ROOT/state.json"; exec sleep 60', every=0.5, late=61)
        self.assertEqual((run.finished, len(run.prompts)), ("done", 1))
        # Without network CLI 1.0.129 leaves an empty session, then one without the task (tried 2026-12-28). A CLI that always
        # ends at once doesn't go on for hours.
        run = self.agent('mkdir -p "ROOT/home/session-state/s"; case $(wc -l < "ROOT/pids") in *1) ;; *2) echo \'{"type":"session.start"}\' ;; '
                         '*) echo \'{"type":"user.message"}\' ;; esac >> "ROOT/home/session-state/s/events.jsonl"')
        self.assertEqual((run.prompts[:3], len(run.prompts)), (["the task"] * 3, 40))
        self.assertTrue(all(prompt.startswith("Continue the same task") for prompt in run.prompts[3:]))

    def test_the_workflow_fits_the_script(self):
        start, build, push, opens, say = load_workflow(WORKFLOWS / "mac-builder.yml")["jobs"].values()
        steps = start["steps"] + build["steps"] + push["steps"] + opens["steps"] + say["steps"]
        commands = [step["run"].split()[-1] for step in steps if "mac_builder.py" in step.get("run", "")]
        self.assertEqual(commands, ["brief", "brief", "prepare", "agent", "finish", "push", "open", "say"])
        self.assertLessEqual({*commands, "watch"}, set(mac_builder.NOW))
        (sent,), (taken,) = ([step for step in job["steps"] if step.get("uses", "").startswith(f"actions/{kind}-artifact@")]
                             for job, kind in ((build, "upload"), (push, "download")))
        self.assertEqual((sent["if"], sent["with"]["name"]), ("always()", taken["with"]["name"]))
        # Only the job on Linux looks for the commit, the pull request and its branch. Whoever needs them takes its answer.
        self.assertEqual(set(start["outputs"]), {"base", "number", "branch", "wording", "merge", "under", "ready"})
        for job, names in ((build, {"BASE", "NUMBER", "MERGE", "UNDER"}), (push, {"BASE", "NUMBER", "BRANCH", "READ", "MERGE", "UNDER", "READY"}),
                           (opens, {"NUMBER", "WORDING"}), (say, {"BASE", "NUMBER"})):
            given = {name: value for step in job["steps"] for name, value in step.get("env", {}).items()
                     if name in ("BASE", "NUMBER", "BRANCH", "READ", "WORDING", "MERGE", "UNDER", "READY")}
            self.assertEqual(given, {name: f"${{{{ needs.{'build' if name == 'READ' else 'start'}.outputs.{name.lower()} }}}}" for name in names})
        self.assertLessEqual({"ISSUE": "${{ inputs.issue }}", "UNTIL": "${{ inputs.until }}"}.items(), say["steps"][-1]["env"].items())
        # On top of an open pull request: no pull request yet. The run that opens it later: no Mac, and no artifact to fetch.
        # A build without a result says so; not one that lost its Mac or starts again.
        for under, ready, done, pushed, number, ended, jobs in (
                ("", "", "true", "success", "", "success", [build, push, opens]), ("mac-builder/7-1", "", "true", "success", "", "success", [build, push]),
                ("", "true", "", "success", "", "skipped", [push, opens]), ("", "", "", "skipped", "", "success", [build, say]), ("", "true", "", "failure", "", "skipped", [push]),
                ("", "", "true", "success", "8", "success", [build, push, opens]), ("", "", "false", "skipped", "8", "success", [build, say]),
                ("", "", "", "skipped", "8", "cancelled", [build]), ("", "", "", "skipped", "8", "failure", [build])):
            values = {"start.outputs.under": under, "start.outputs.ready": ready, "build.outputs.done": done, "push.result": pushed,
                      "start.outputs.number": number, "build.result": ended}

            def runs(condition):
                condition = re.sub(r"needs\.([\w.]+)", lambda name: repr(values[name[1]]), re.sub(r"github\.\w+ == '[^']*'|!cancelled\(\)", "True", condition))
                return eval(condition.replace("&&", "and").replace("||", "or"), {"__builtins__": {}})
            self.assertEqual([job for job in (build, push, opens, say) if runs(job["if"])], jobs, values)
            self.assertEqual(runs(next(step for step in push["steps"] if "download-artifact" in step.get("uses", ""))["if"]), not ready)
        self.assertEqual(build["outputs"]["read"], "${{ steps.brief.outputs.read }}")  # What the Mac read, before the agent starts.
        self.assertEqual([step["run"].split()[-1] for step in build["steps"] if step.get("id") == "brief"], ["brief"])
        prompts = WORKFLOWS.parent / "mac-builder"
        whole, fix = (mac_builder.task(prompts, pull) for pull in ("", "8"))
        self.assertTrue(fix.startswith("This idea has an open pull request") and fix.endswith(whole))
        for name in set(re.findall(r"\$ROOT/([\w./-]*\w)", fix)):  # Every file the prompts name is one the script knows.
            self.assertIn(Path(name).name, Path(mac_builder.__file__).read_text(), name)
        minutes, readings = build["timeout-minutes"], []
        self.assertGreaterEqual(minutes * 60 - mac_builder.RUN, 15 * 60)
        with tempfile.TemporaryDirectory() as folder, mock.patch("sys.stdin", io.StringIO('{"token": "t", "url": "u"}')), \
                mock.patch.multiple(mac_builder, SAVE=Path(folder), OUT=Path(folder) / "out", vitals=lambda: [1],
                                    ship=lambda name, *_: readings.append(name), time=mock.Mock(wraps=mac_builder.time, sleep=lambda _: None)):
            mac_builder.watch()
        self.assertGreaterEqual(len(set(readings)), minutes)

    def test_readings_leave_as_one_whole_artifact(self):
        claims = base64.urlsafe_b64encode(json.dumps({"scp": "Actions.Results:run-1:job-2"}).encode()).decode().rstrip("=")
        sent, answers = [], [b'{"signed_upload_url": "https://blob.example/x"}', b"", b"{}"]

        def urlopen(request, timeout):
            sent.append(request)
            return io.BytesIO(answers[len(sent) - 1])
        with mock.patch("urllib.request.urlopen", urlopen):
            mac_builder.ship("minute-003", {"vitals.tsv": "load 487"}, f"a.{claims}.c", "https://results.example/")
        made, blob, final = sent
        self.assertEqual(zipfile.ZipFile(io.BytesIO(blob.data)).read("vitals.tsv"), b"load 487")
        self.assertIsNone(blob.get_header("Authorization"))
        self.assertEqual(json.loads(final.data), {
            "size": str(len(blob.data)), "workflow_run_backend_id": "run-1", "workflow_job_run_backend_id": "job-2", "name": "minute-003"})


if __name__ == "__main__":
    unittest.main()
