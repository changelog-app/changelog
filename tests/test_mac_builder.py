import base64
import contextlib
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest import mock
import zipfile

from scripts import mac_builder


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
                mac_builder.save("the-key")
                self.assertIn("+let new = 1", (out / "change.patch").read_text())
                self.assertIn("saved", json.loads((out / "state.json").read_text()))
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
                    root / "shots/3.png", root / "pictures/failure-screen.png"])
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

    def test_push_needs_allowed_files_and_two_clean_scans(self):
        def pushed(*names, privacy="false", gitleaks=0):
            with tempfile.TemporaryDirectory() as folder:
                root = Path(folder)
                remote, work = root / "hub/owner/repo", root / "work"
                (root / "bin").mkdir()
                for name, line in (("python3", f'echo "hit={privacy}" >> "$GITHUB_OUTPUT"'), ("gitleaks", f"exit {gitleaks}")):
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
                    (work / name).write_text("new\n")
                git("-C", work, "add", "-Af")
                (root / "change.patch").write_text(git("-C", work, "diff", "--cached", "--binary") + "\n")
                env = {"BASE": git("-C", work, "rev-parse", "HEAD"), "ISSUE": "722", "RESULT": folder, "GH_REPO": "owner/repo",
                       "GITHUB_RUN_ID": "9", "PATH": f"{root / 'bin'}:{os.environ['PATH']}", "GIT_CONFIG_COUNT": "1",
                       "GIT_CONFIG_KEY_0": f"url.{root}/hub/.insteadOf", "GIT_CONFIG_VALUE_0": "https://github.com/"}
                with mock.patch.dict("os.environ", env), contextlib.redirect_stdout(io.StringIO()):
                    try:
                        mac_builder.push()
                    except (SystemExit, subprocess.CalledProcessError):
                        pass
                return "mac-builder/722-9" in git(f"--git-dir={remote}", "branch", "--list")
        self.assertTrue(pushed("App/Größe.swift", "docs/a b.md"))
        for name in (".github/workflows/ci.yml", ".github/workflows/ä.yml", "App/.gitattributes", ".gitleaks.toml",
                     "scripts/factory/x.py", "scripts/factory/ä.py"):
            self.assertFalse(pushed("App/A.swift", name), name)
        self.assertFalse(pushed())
        self.assertFalse(pushed("App/A.swift", privacy="true"))
        self.assertFalse(pushed("App/A.swift", gitleaks=1))

    def test_brief_refuses_other_commits_runs_and_authors(self):
        def brief(compare="behind", path=".github/workflows/mac-builder.yml", branch="main", author=mac_builder.OWNER, held=None):
            answers = {
                "compare": {"status": compare}, "actions": {"path": path, "head_branch": branch},
                "issues/722": {"user": {"id": author}, "title": "Idea", "body": None},
                "comments": [[comment(mac_builder.BOT, "Factory plan (v1)\nplan", "2026-12-01T00:00:00Z")]]}

            def read(*args):
                return json.dumps(next(answers[key] for key in ("comments", "compare", "actions", "issues/722") if key in args[-1]))
            env = {"GH_REPO": "o/r", "ISSUE": "722", "BASE": "a" * 40, "UNTIL": "", "RESUME": "5", "ALLOWED_AUTHORS": '["me"]'}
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
        with self.assertRaisesRegex(SystemExit, "Not started, #722 waits: #7 changes App/A.swift too"):
            brief(held="#7 changes App/A.swift too")

    def test_a_second_run_continues_the_newest_save_of_the_same_idea(self):
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(mac_builder, "ROOT", Path(folder)), \
                mock.patch.object(mac_builder, "STATE", Path(folder) / "state.json"):
            old = Path(folder) / "resume"
            with self.assertRaises(SystemExit):
                mac_builder.newest_save(old)
            for name, saved in (("minute-040", 10), ("mac-builder-2", 30), ("minute-050", 20)):
                (old / name).mkdir(parents=True)
                (old / name / "state.json").write_text(json.dumps({"issue": "722", "base": "a", "saved": saved}))
            mac_builder.update(issue="722", base="a")
            self.assertEqual(mac_builder.newest_save(old).name, "mac-builder-2")
            for other in ({"issue": "691", "base": "a"}, {"issue": "722", "base": "b"}):
                mac_builder.update(**other)
                with self.assertRaises(SystemExit):
                    mac_builder.newest_save(old)

    def test_agent_stops_at_a_found_key_and_at_the_credit_limit(self):
        def run(script):
            with tempfile.TemporaryDirectory() as folder:
                root = Path(folder)
                for name in ("app", "save", "bin"):
                    (root / name).mkdir()
                (root / "prompt.md").write_text("go")
                (root / "bin/copilot").write_text(f'#!/bin/bash\necho $$ >> "{root}/pids"\n{script.replace("ROOT", folder)}\n')
                (root / "bin/copilot").chmod(0o755)
                env = {"PATH": f"{root / 'bin'}:{os.environ['PATH']}", "COPILOT_GITHUB_TOKEN": "the-key"}
                with mock.patch.multiple(mac_builder, ROOT=root, APP=root / "app", SAVE=root / "save", OUT=root / "out",
                                         STATE=root / "state.json", SAVE_EVERY=0.5), \
                        mock.patch.object(mac_builder, "patch", return_value=b""), mock.patch.dict("os.environ", env), \
                        contextlib.redirect_stdout(io.StringIO()):
                    mac_builder.update(started=mac_builder.time.time(), session="s")
                    with contextlib.suppress(SystemExit):
                        mac_builder.slice_()
                    return mac_builder.load()["finished"], (root / "pids").read_text().split(), (root / "out").exists()
        finished, (pid,), sent = run('echo the-key > "ROOT/save/a.log"; exec sleep 60')
        self.assertEqual((finished, sent), ("key", False))
        with self.assertRaises(ProcessLookupError):
            os.kill(int(pid), 0)
        finished, pids, sent = run('echo \'{"totalNanoAiu": 3000000000000}\' > "ROOT/usage.json"')
        self.assertEqual((finished, len(pids), sent), ("credits", 1, True))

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
