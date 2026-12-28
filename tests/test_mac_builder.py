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

    def test_the_iphone_job_really_tests_on_older_starting_commits(self):
        ran = []

        def sh(*command, env=None, **_):
            if command[0] == "bash":
                ran.append((command[2], env["CAPTURE_QUICK_LOG"]))
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder) / "pilot"
            root.mkdir()
            with (mock.patch.multiple(mac_builder, ROOT=root, SAVE=root / "save", STATE=root / "state.json", sh=sh,
                                      phone=lambda: "phone", tree=lambda: "code"),
                  mock.patch.dict(os.environ, {"CAPTURE_QUICK_LOG": "false"})):
                mac_builder.update(builds=0)
                mac_builder.iphone("test", "Timeline")
        self.assertEqual(ran, [("test", "true"), ("extract", "true"), ("failures", "true")])

    def test_the_round_covers_the_ideas_own_areas_only(self):
        def areas(plan, *changed):
            with tempfile.TemporaryDirectory() as folder, mock.patch.multiple(
                    mac_builder, ROOT=Path(folder), APP=Path(__file__).resolve().parents[1], sh=mock.Mock(),
                    read=lambda *_, **__: "".join(f"{path}\0" for path in changed)):
                (Path(folder) / "plan.md").write_text(plan)
                return mac_builder.touched()[0]
        helper, screen = "QuickLogUITests/SyntheticJournal.swift", "App/HuckleberryImportSheet.swift"
        self.assertEqual(areas("Add to `scripts/screenshot-sets/timeline.json`.", screen, helper), "Timeline")
        self.assertEqual(areas("Picture: timeline-light-1", screen, helper), "Timeline")
        self.assertEqual(areas("No area named.", screen, helper), "Huckleberry")
        self.assertEqual(areas("No area named.", "AppTests/A.swift", helper), "none")

    def test_only_the_code_that_passed_round_and_lint_counts_as_done(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "vitals.tsv").write_text("01:00:00\t111\t900\t0\ta\tb\tsent\n")
            env = {"GITHUB_OUTPUT": str(root / "output"), "GITHUB_STEP_SUMMARY": str(root / "summary")}

            def result(now):
                (root / "output").write_text("")
                with mock.patch.object(mac_builder, "tree", return_value=now):
                    mac_builder.finish()
                return (root / "output").read_text().strip()
            with mock.patch.multiple(mac_builder, ROOT=root, SAVE=root, STATE=root / "state.json"), \
                    mock.patch.object(mac_builder, "tree", return_value="new"), mock.patch.dict("os.environ", env), \
                    mock.patch.object(mac_builder, "patch", return_value=b"diff") as patch, contextlib.redirect_stdout(io.StringIO()):
                for passed in ({}, {"round": "new"}, {"lint": "new"}, {"round": "old", "lint": "new"}, {"round": "new", "lint": "old"}):
                    mac_builder.update(started=0, builds=1, passed=passed)
                    with self.assertRaises(SystemExit):
                        mac_builder.done()
                self.assertEqual(result("new"), "done=false")
                mac_builder.update(passed={"round": "new", "lint": "new"})
                patch.return_value = b""
                with self.assertRaises(SystemExit):
                    mac_builder.done()
                patch.return_value = b"diff"
                mac_builder.done()
                self.assertEqual(result("new"), "done=true")
                self.assertEqual(result("edited after done"), "done=false")
                mac_builder.stuck("no way")
                self.assertEqual(result("new"), "done=false")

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
                                         STATE=root / "state.json", JOB=root / "job.json", SAVE_EVERY=0.5), \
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
