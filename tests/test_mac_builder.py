import base64
import contextlib
import io
import itertools
import json
import os
from pathlib import Path
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock
import zipfile

from scripts import mac_builder
from tests.test_assignment_isolation import WORKFLOWS, load_workflow


TITLE, TEXT = "feat(widget): one diaper button", "## Change\n\nOne button (Mixed) & no menu, `AppStorage` keeps it."


def comment(user, body, created, updated=None):
    return {"user": {"id": user}, "body": body, "created_at": created, "updated_at": updated or created}


class MacBuilderTests(unittest.TestCase):
    def test_brief_takes_the_newest_plan_and_owner_decisions_of_that_time_only(self):
        bot, owner = mac_builder.BOT, mac_builder.OWNER
        comments = [
            comment(bot, "Factory plan (v1)\nold", "2026-12-01T00:00:00Z"),
            comment(owner, "went into the new plan", "2026-12-01T12:00:00Z"),
            comment(bot, "Factory plan (v1)\nnew", "2026-12-02T00:00:00Z"),
            comment(7, "Factory plan (v1)\nfake", "2026-12-03T00:00:00Z"),
            comment(7, "do this instead", "2026-12-03T00:00:00Z"),
            comment(owner, "/replan", "2026-12-03T00:00:00Z"),
            comment(owner, "keep it small", "2026-12-03T00:00:00Z"),
            comment(owner, "edited later", "2026-12-03T00:00:00Z", "2026-12-09T00:00:00Z"),
            comment(owner, "it shipped like this", "2026-12-08T00:00:00Z"),
        ]
        self.assertEqual(mac_builder.plan_and_decisions(comments, "2026-12-05T00:00:00Z"), ("Factory plan (v1)\nnew", ["keep it small"]))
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
            for path in ("QuickLogUITests", "scripts"):
                (app / path).mkdir(parents=True)
            (app / "scripts/ci_paths.py").write_text("def draws(paths):\n    return paths == ['Widgets/A.swift']\n")
            (root / "look.swift").touch()

            def proven(command, *names, count=1, changed="App/A.swift"):
                ran.clear()
                mac_builder.update(passed={}, phone="phone")
                with contextlib.suppress(SystemExit), contextlib.redirect_stdout(io.StringIO()), mock.patch.multiple(
                        mac_builder, ROOT=root, APP=app, SAVE=root, sh=sh, tree=lambda: "now", changed=lambda: [changed],
                        read=lambda *_: json.dumps({"passedTests": count})):
                    command(*names)
                return list(mac_builder.load()["passed"])
            with mock.patch.multiple(mac_builder, ROOT=root, STATE=root / "state.json"):
                for names in ([], ["Timeline"], ["A", "A/testB"]):
                    self.assertEqual((proven(mac_builder.ui, *names), ran), ([], []))
                self.assertEqual(proven(mac_builder.ui, "A/testB", count=0), [])
                self.assertEqual(proven(mac_builder.ui, "A/testB"), ["ui"])
                self.assertLess(ran.index("build-for-testing"), ran.index("test-without-building"))
                self.assertIn("-only-testing:QuickLogUITests/A/testB", ran)
                self.assertEqual((given["TEST_RUNNER_FRESH_QUICK_LOG_SIMULATOR"], given["TEST_RUNNER_WIDGET_FACES"]), ("1", "1"))
                self.assertEqual([path for path in ran if str(path).endswith(".png")], [
                    root / "shots/1.png", root / "pictures/timeline-light-1.png",
                    root / "shots/3.png", root / "pictures/failure-screen.png",
                    root / "tour/light-redacted.png", root / "pictures/light-redacted.png"])
                self.assertEqual(proven(mac_builder.unit), ["unit"])
                self.assertIn("-skip-testing:CoreAppTests/WidgetFaceLayoutTests", ran)
                proven(mac_builder.unit, changed="Widgets/A.swift")
                self.assertNotIn("-skip-testing:CoreAppTests/WidgetFaceLayoutTests", ran)
                (app / "scripts/ci_paths.py").write_text("")  # An older starting commit.
                self.assertEqual(proven(mac_builder.unit), ["unit"])
                self.assertNotIn("-skip-testing:CoreAppTests/WidgetFaceLayoutTests", ran)
                self.assertEqual(proven(mac_builder.look), [])
                self.assertIn("BuilderLook.swift", ran)
                self.assertEqual(list((app / "QuickLogUITests").iterdir()), [])
                (app / mac_builder.SCRATCH).write_text("the app's own")
                proven(mac_builder.look)
                self.assertEqual((ran, (app / mac_builder.SCRATCH).read_text()), ([], "the app's own"))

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
            with mock.patch.multiple(mac_builder, ROOT=root, SAVE=root, OUT=root, STATE=root / "state.json"), \
                    mock.patch.object(mac_builder, "tree", return_value="new"), mock.patch.dict("os.environ", env), \
                    mock.patch.object(mac_builder, "changed") as changed, contextlib.redirect_stdout(io.StringIO()):
                proof = {"unit": "new", "ui": "new", "lint": "new"}
                for passed, paths in (({}, ["App/A.swift"]), (proof | {"unit": "old"}, ["App/A.swift"]),
                                      (proof | {"lint": "old"}, ["docs/a.md"]), (proof | {"ui": "old"}, ["App/A.swift"]),
                                      (proof | {"ui": "old"}, ["Widgets/A.swift"]), (proof, [])):
                    mac_builder.update(started=0, passed=passed)
                    changed.return_value = paths
                    with self.assertRaises(SystemExit):
                        mac_builder.done()
                self.assertEqual(result("new"), "done=false")
                changed.return_value = ["App/A.swift"]
                mac_builder.update(issue="722")
                with self.assertRaisesRegex(SystemExit, "pull-request.md"):  # Not written yet.
                    mac_builder.done()
                self.assertEqual(result("new"), "done=false")
                (root / "pull-request.md").write_text(f"{TITLE}\n\n{TEXT}\n")
                mac_builder.done()
                self.assertEqual(result("new"), "done=true")
                self.assertEqual(result("edited after done"), "done=false")
                mac_builder.update(passed=proof | {"ui": "old"})
                changed.return_value = ["Packages/Core/Sources/Core/A.swift"]
                mac_builder.done()
                mac_builder.stuck("no way")
                self.assertEqual(result("new"), "done=false")
            self.assertIn("what I tried", (root / "summary").read_text())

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
            root, script = Path(folder) / "pilot", Path(folder) / "tools/mac_builder.py"
            script.parent.mkdir()  # The installed copy: `prepare` empties the checkout it runs from.
            script.write_text(Path(mac_builder.__file__).read_text().replace('Path("/opt/mac-builder")', f'Path("{script.parent}")'))
            for path in (root / "app/QuickLogUITests", Path(folder) / "bin"):
                path.mkdir(parents=True)
            (root / "state.json").write_text(json.dumps({"started": mac_builder.time.time(), "phone": "phone"}))
            for name, line in (("xcodegen", f'ls QuickLogUITests >> "{root}/order"; echo in >> "{root}/order"; sleep "${{SLOW:-1}}"; echo out >> "{root}/order"'),
                               ("xcrun", ""), ("xcodebuild", f'if mkdir "{root}/once" 2>/dev/null; then exit 65; fi')):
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
            (root / "look.swift").touch()
            scratch = root / "app" / mac_builder.SCRATCH
            text = script.read_text()
            script.write_text(text.replace("signal.alarm(LIMIT)", "signal.alarm(2)"))
            for name, stays in (("look", False), ("build", True)):
                if stays:
                    scratch.write_text("the app's own")
                late = subprocess.run([mac_builder.sys.executable, "-I", script, name], env=env | {"SLOW": "30"}, capture_output=True, timeout=20)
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
                        mock.patch.object(mac_builder, "tree", return_value="now"), mock.patch.dict(os.environ, {"PATH": folder}), \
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
        def pushed(*names, privacy="no such text", gitleaks="no such text", text=TEXT, content="new", runs=1, fixed=False):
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
                (root / "pull-request.md").write_text(f"{TITLE}\n\n{text}\n")
                (root / "state.json").write_text('{"ended": 1798455723.4}')
                env = {"BASE": git("-C", work, "rev-parse", "HEAD"), "ISSUE": "722", "RESULT": folder, "GH_REPO": "owner/repo",
                       "GITHUB_RUN_ID": "9", "GITHUB_OUTPUT": str(root / "output"), "FACTORY_PRIVACY_DENYLIST": privacy, "PATH": f"{root / 'bin'}:{os.environ['PATH']}", "GIT_CONFIG_COUNT": "1",
                       "GIT_CONFIG_KEY_0": f"url.{root}/hub/.insteadOf", "GIT_CONFIG_VALUE_0": "https://github.com/"}
                with mock.patch.dict("os.environ", env), contextlib.redirect_stdout(io.StringIO()):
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
                branch = git(f"--git-dir={remote}", "for-each-ref", "--format=%(contents)", "refs/heads/mac-builder/722-9")
                seen["files"] = branch and git(f"--git-dir={remote}", "ls-tree", "-rz", "--name-only", "mac-builder/722-9").split("\0")[:-1]
                self.assertEqual("output" in seen, bool(branch) and not fixed)
                return branch
        seen = {}
        self.assertEqual(pushed("App/Größe.swift", "docs/a b.md"), f"{TITLE}\n\nRefs #722")
        # Both scans read the text too, and it never lands in the repository.
        self.assertIn("One button (Mixed) & no menu, `AppStorage` keeps it.", seen["words"])
        self.assertEqual((seen["gitleaks"], len(seen["gitleaks"].split())), (seen["privacy"], 1))
        self.assertEqual(seen["files"], ["App/Größe.swift", "docs/a b.md"])
        # The runner drops an output with a masked value in it, like base64 of the last three letters of a name on the denylist.
        self.assertRegex(seen["output"], r"\Apull=[0-9a-f]{2}(?: [0-9a-f]{2})+\n\Z")
        pull = json.loads(bytes.fromhex(seen["output"].removeprefix("pull=")))
        body = pull.pop("body")
        self.assertEqual(pull, {"title": TITLE, "head": "mac-builder/722-9", "base": "main"})
        self.assertTrue(body.startswith(f"Fixes #722\n\n```\n{TEXT}\n```\n\nBuilt by the Mac builder"))
        self.assertIn("(https://github.com/owner/repo/actions/runs/9)", body)
        self.assertFalse(pushed("App/A.swift", text="Like #7"))
        for name in (".github/workflows/ci.yml", ".github/workflows/ä.yml", "App/.gitattributes", ".gitleaks.toml",
                     "scripts/factory/x.py", "scripts/factory/ä.py"):
            self.assertFalse(pushed("App/A.swift", name), name)
        self.assertFalse(pushed())
        self.assertTrue(pushed("App/A.swift", runs=2))
        self.assertEqual(pushed("App/A.swift", runs=2, fixed=True), "a fix")  # Never over newer commits.
        # Each scan can stop each part, wherever the word stands: as a diff, a line with `++` in front passed for a file's name.
        for scan in ("privacy", "gitleaks"):
            self.assertFalse(pushed("App/A.swift", content="secret", **{scan: "secret"}), scan)
            for text in ("One secret", "++secret", "--- secret", "`secret`"):
                self.assertFalse(pushed("App/A.swift", text=text, **{scan: "secret"}), (scan, text))
            self.assertFalse(pushed("App/A.swift", **{scan: "diaper button"}), scan)  # The title.
        # Also what the sent text breaks in two.
        for scan in ("privacy", "gitleaks"):
            self.assertFalse(pushed("App/A.swift", text=f"{'word ' * 15}two words", **{scan: "two words"}), scan)

    def test_one_pull_request_per_build_and_none_for_a_replay_or_a_stopped_idea(self):
        pull = {"title": TITLE, "body": TEXT, "head": "mac-builder/722-9", "base": "main"}
        made = {"number": 8, "html_url": "https://github.com/o/r/pull/8"}

        def opened(state="open", labels=(), until="", found=()):
            posts = []

            def read(*args):
                self.assertIn("state=all&head=o:mac-builder/722-9" if "pulls" in args[-1] else "issues/722", args[-1])
                return json.dumps(list(found) if "pulls" in args[-1] else {"state": state, "labels": [{"name": name} for name in labels]})

            def sh(*args, input, env, **_):
                posts.append((args[2:5], json.loads(input), env["GH_TOKEN"]))
                return SimpleNamespace(stdout=json.dumps(made).encode())
            with tempfile.TemporaryDirectory() as folder:
                env = {"ISSUE": "722", "UNTIL": until, "GH_REPO": "o/r", "GH_TOKEN": "reads", "APP_TOKEN": "writes",
                       "GITHUB_STEP_SUMMARY": f"{folder}/summary", "PULL": json.dumps(pull).encode().hex(" ")}
                with mock.patch.multiple(mac_builder, read=read, sh=sh), mock.patch.dict("os.environ", env), \
                        contextlib.redirect_stdout(io.StringIO()):
                    mac_builder.open_pull()
                return posts, Path(folder, "summary").read_text()
        posts, said = opened(labels=["factory:parked"])  # Ideas for the builder carry it, so nothing else takes them.
        self.assertEqual(posts, [(("--method", "POST", "repos/o/r/pulls"), pull, "writes")])
        self.assertIn("[Pull request #8](https://github.com/o/r/pull/8)", said)
        for state in ("open", "closed"):  # Started again, also after its merge.
            posts, said = opened(found=[made], state=state)
            self.assertEqual((posts, "[Pull request #8]" in said), ([], True))
        for change in ({"state": "closed"}, {"until": "2026-12-26T18:49:54Z"}, {"labels": ["factory:halt"]}, {"labels": ["factory:rejected"]}):
            posts, said = opened(**change)
            self.assertEqual((posts, "No pull request" in said, "mac-builder/722-9" in said), ([], True, True))

    def test_brief_refuses_other_commits_runs_and_authors(self):
        def brief(compare="behind", path=".github/workflows/mac-builder.yml", branch="main", author=mac_builder.OWNER, held=None,
                  refs=(), pulls=()):
            answers = {
                "git/matching-refs/heads/mac-builder/722-9": refs, "pulls?state=all&head=o:mac-builder/722-9": pulls,
                "compare": {"status": compare}, "actions": {"path": path, "head_branch": branch},
                "issues/722": {"user": {"id": author}, "title": "Idea", "body": None},
                "comments": [[comment(mac_builder.BOT, "Factory plan (v1)\nplan", "2026-12-01T00:00:00Z")]]}

            def read(*args):
                return json.dumps(next(answers[key] for key in ("comments", "compare", "actions", "issues/722", *answers) if key in args[-1]))
            env = {"GH_REPO": "o/r", "ISSUE": "722", "BASE": "a" * 40, "UNTIL": "", "RESUME": "5", "GITHUB_RUN_ID": "9", "ALLOWED_AUTHORS": '["me"]'}
            with tempfile.TemporaryDirectory() as folder, mock.patch.object(mac_builder, "ROOT", Path(folder)), \
                    mock.patch.object(mac_builder, "read", read), mock.patch.dict("os.environ", env), \
                    mock.patch("scripts.factory.assignment.builder_held", return_value=held) as check, \
                    contextlib.redirect_stdout(io.StringIO()):
                mac_builder.brief()
                check.assert_called_once_with("o/r", 722, frozenset(["me"]))
                return (Path(folder) / "brief.md").read_text()
        self.assertIn("plan", brief())
        for wrong in ({"compare": "diverged"}, {"compare": "ahead"}, {"path": ".github/workflows/ci.yml"},
                      {"branch": "fix/other"}, {"author": 7}):
            with self.assertRaises(SystemExit):
                brief(**wrong)
        # The whole run started again: a second build would meet the first one's branch, or pass for its merged pull request.
        refs = [{"ref": "refs/heads/mac-builder/722-9"}]
        for made, why in (({"refs": refs}, "is on the branch mac-builder/722-9, without a pull request"),
                          ({"pulls": [{"number": 8, "state": "closed"}]}, "already made pull request #8"),
                          ({"pulls": [{"number": 8, "state": "open"}], "refs": refs}, "already made pull request #8")):
            with self.assertRaisesRegex(SystemExit, why):
                brief(**made)
        with self.assertRaisesRegex(SystemExit, "Not started, #722 waits: #7 changes App/A.swift too"):
            brief(held="#7 changes App/A.swift too")

    def test_a_second_run_continues_the_newest_save_of_the_same_idea(self):
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(mac_builder, "ROOT", Path(folder)), \
                mock.patch.object(mac_builder, "STATE", Path(folder) / "state.json"):
            old = Path(folder) / "resume"
            with self.assertRaises(SystemExit):
                mac_builder.newest_save(old)
            for name, saved in (("minute-040", 10), ("mac-builder", 30), ("minute-050", 20)):
                (old / name).mkdir(parents=True)
                (old / name / "state.json").write_text(json.dumps({"issue": "722", "base": "a", "saved": saved}))
            mac_builder.update(issue="722", base="a")
            self.assertEqual(mac_builder.newest_save(old).name, "mac-builder")
            for other in ({"issue": "691", "base": "a"}, {"issue": "722", "base": "b"}):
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
        turns = 'sleep 0.4; [ $(wc -l < "ROOT/pids") -lt 4 ] || echo \'{"totalNanoAiu": 3000000000000}\' > "ROOT/usage.json"'
        run = self.agent(turns, every=0.5)  # Turns shorter than the time between two saves.
        self.assertEqual((run.finished, len(run.prompts)), ("credits", 4))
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
        build, push, opens = load_workflow(WORKFLOWS / "mac-builder.yml")["jobs"].values()
        steps = build["steps"] + push["steps"] + opens["steps"]
        commands = [step["run"].split()[-1] for step in steps if "mac_builder.py" in step.get("run", "")]
        self.assertEqual(commands, ["brief", "prepare", "agent", "finish", "push", "open"])
        self.assertLessEqual({*commands, "watch"}, set(mac_builder.NOW))
        (sent,), (taken,) = ([step for step in job["steps"] if step.get("uses", "").startswith(f"actions/{kind}-artifact@")]
                             for job, kind in ((build, "upload"), (push, "download")))
        self.assertEqual((sent["if"], sent["with"]["name"]), ("always()", taken["with"]["name"]))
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
