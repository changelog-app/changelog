import contextlib
import io
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from scripts.factory import privacy, privacy_scan as scan, retro
from tests.test_assignment_isolation import WORKFLOWS, load_workflow

REPO = "example/factory"
BEFORE, AFTER = "a" * 40, "b" * 40


class PushedRangeTests(unittest.TestCase):
    def test_scans_added_lines_paths_and_messages_but_not_removed_text(self):
        with tempfile.TemporaryDirectory() as directory:
            def git(*args):
                return subprocess.check_output(["git", "-C", directory, *args], text=True).strip()

            def commit(message):
                git("add", "-A")
                git("-c", "user.name=T", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false",
                    "-c", "core.hooksPath=/dev/null", "commit", "-qm", message)
                return git("rev-parse", "HEAD")

            git("init", "-q")
            Path(directory, "old.txt").write_text("removedterm\n")
            before = commit("base")
            Path(directory, "old.txt").write_text("kept\n")
            Path(directory, "addedpath.md").write_text("addedline\n")
            after = commit("messageterm")
            with patch.object(scan, "git", lambda *args: git(*args)):
                text = scan.pushed_text(before, after)
                for word in ("addedline", "addedpath.md", "messageterm", "kept"):
                    self.assertIn(word, text)
                self.assertNotIn("removedterm", text)
                for bad in (("0" * 40, after), ("main", after)):
                    self.assertRaises(ValueError, scan.pushed_text, *bad)

    def test_pushed_commits_need_noreply_author_and_committer(self):
        with tempfile.TemporaryDirectory() as directory:
            def git(*args, **env):
                return subprocess.check_output(["git", "-C", directory, *args], text=True,
                                               env=os.environ | env).strip()

            def commit(author, committer):
                Path(directory, "f.txt").write_text(author + committer)
                git("add", "-A")
                git("-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", "commit", "-qm", "x",
                    GIT_AUTHOR_NAME="a", GIT_AUTHOR_EMAIL=author, GIT_COMMITTER_NAME="c", GIT_COMMITTER_EMAIL=committer)
                return git("rev-parse", "HEAD")

            git("init", "-q")
            base = commit("1+bot@users.noreply.github.com", "noreply@github.com")
            good = commit("2+Dev@Users.NoReply.GitHub.com", "noreply@github.com")
            with patch.object(scan, "git", lambda *args: git(*args)):
                self.assertTrue(scan.identities_public(base, good))
                for author, committer in (("dev@example.invalid", "noreply@github.com"),
                                          ("3+dev@users.noreply.github.com", "ci@example.invalid")):
                    with self.subTest(author=author, committer=committer):
                        self.assertFalse(scan.identities_public(good, commit(author, committer)))

    def test_ci_fails_pr_commits_with_a_private_address_naming_only_the_sha(self):
        # #347: merge 8d21e8d carried a laptop's global address into main.
        with tempfile.TemporaryDirectory() as directory:
            def git(*args, **env):
                return subprocess.check_output(["git", "-C", directory, *args], text=True,
                                               env=os.environ | env).strip()

            def commit(author, committer):
                Path(directory, "f.txt").write_text(author + committer)
                git("add", "-A")
                git("-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", "commit", "-qm", "x",
                    GIT_AUTHOR_NAME="a", GIT_AUTHOR_EMAIL=author, GIT_COMMITTER_NAME="c", GIT_COMMITTER_EMAIL=committer)
                return git("rev-parse", "HEAD")

            git("init", "-q")
            base = commit("1+bot@users.noreply.github.com", "noreply@github.com")
            good = commit("2+dev@users.noreply.github.com", "noreply@github.com")
            bad = commit("2+dev@users.noreply.github.com", "laptop@example.invalid")
            def run(after):
                printed = io.StringIO()
                with patch.dict(os.environ, {"BEFORE": base, "AFTER": after}), \
                        patch.object(scan, "git", lambda *args: git(*args)), contextlib.redirect_stdout(printed):
                    try:
                        scan.main(["identities"])
                        return 0, printed.getvalue()
                    except SystemExit as stop:
                        return stop.code, printed.getvalue()
            self.assertEqual(run(good), (0, "commit identities public\n"))
            code, out = run(bad)
            self.assertEqual(code, 1)
            self.assertIn(bad, out)
            self.assertNotIn(good, out)
            self.assertNotIn("example.invalid", out)
        step = next(s for s in load_workflow(WORKFLOWS / "ci.yml")["jobs"]["ci-core"]["steps"]
                    if s.get("name") == "Check commit identities")
        self.assertEqual(step["run"], "python3 -m scripts.factory.privacy_scan identities")
        self.assertIn("pull_request", step["if"])
        self.assertIn("merge_group", step["if"])

    def test_identity_failure_alone_reports_a_hit(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "out"
            env = {"BEFORE": BEFORE, "AFTER": AFTER, "FACTORY_PRIVACY_DENYLIST": "secretterm", "GITHUB_OUTPUT": str(output)}
            with patch.dict(os.environ, env), patch.object(scan, "pushed_text", return_value="routine"), \
                    patch.object(scan, "identities_public", return_value=False), contextlib.redirect_stdout(io.StringIO()):
                scan.main(["scan"])
            self.assertEqual(output.read_text(), "hit=true\n")

    def test_only_denylist_terms_hit_not_routine_emails_or_ids(self):
        routine = "Co-authored-by: Bot <1+bot@users.noreply.example.com>\ncomment 7681966839"
        self.assertFalse(privacy.denylisted(routine, "privateword"))
        self.assertTrue(privacy.denylisted(routine + "\nPrivate-Word", "private word"))
        self.assertRaises(ValueError, privacy.denylisted, routine, "\n")

    def test_scan_reports_only_a_boolean(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "out"
            env = {"BEFORE": BEFORE, "AFTER": AFTER, "FACTORY_PRIVACY_DENYLIST": "secretterm", "GITHUB_OUTPUT": str(output)}
            with patch.dict(os.environ, env), patch.object(scan, "pushed_text", return_value="has secretterm"), \
                    contextlib.redirect_stdout(io.StringIO()) as printed:
                scan.main(["scan"])
            self.assertEqual(output.read_text(), "hit=true\n")
            self.assertNotIn("secretterm", printed.getvalue())


class RevertTests(unittest.TestCase):
    def test_revert_restores_previous_tree_once_and_halts_it(self):
        calls, prs = [], []

        def app(method, path, payload=None):
            calls.append((method, path.removeprefix(f"repos/{REPO}/"), payload))
            if path.endswith("per_page=1"):
                return prs
            if path.endswith(f"git/commits/{BEFORE}"):
                return {"tree": {"sha": "t" * 40}}
            if path.endswith("git/commits"):
                return {"sha": "c" * 40}
            if path.endswith("/pulls"):
                prs.append({"number": 31})
                return {"number": 31}
            return None

        with patch.object(scan, "app", app), patch.object(scan, "card") as card:
            self.assertEqual(scan.revert(REPO, BEFORE, AFTER), 31)
            self.assertEqual(scan.revert(REPO, BEFORE, AFTER), 31)
        writes = [(m, p, b) for m, p, b in calls if m == "POST"]
        self.assertEqual(writes[0], ("POST", "git/commits", {"message": f"Revert {AFTER[:12]}: privacy check failed",
                                                              "tree": "t" * 40, "parents": [AFTER]}))
        self.assertEqual([p for _, p, _ in writes].count("pulls"), 1)
        self.assertEqual(writes[-1], ("POST", "issues/31/labels", {"labels": ["factory:halt", "factory:privacy",
                                                                              "needs:decision"]}))
        card.assert_called_with(REPO, f"privacy:{AFTER}", "privacy check failed",
                                "Opened this PR to restore the previous tree.", on=31)

    def test_status_row_says_privacy_check_failed_without_detail(self):
        item = {"number": 31, "head": {"sha": AFTER}, "base": {"sha": BEFORE}, "draft": False, "auto_merge": None,
                "labels": [{"name": "factory:halt"}, {"name": "factory:privacy"}], "updated_at": "2026-12-14T00:00:00Z"}
        self.assertEqual(retro.notes(item, True, set()), ["Halted", "Privacy check failed"])


class WiringTests(unittest.TestCase):
    def test_every_push_scans_in_its_own_group_and_skips_the_sweep(self):
        from tests.test_assignment_isolation import WORKFLOWS, load_workflow

        workflow = load_workflow(WORKFLOWS / "factory-controller.yml")
        self.assertEqual(workflow["true"]["push"], {"branches": ["main"]})
        self.assertIn("github.event_name == 'push' && format('factory-privacy-{0}', github.sha)",
                      workflow["concurrency"]["group"])
        jobs = workflow["jobs"]
        self.assertIn("github.event_name != 'push'", jobs["wake"]["if"])
        self.assertEqual(jobs["privacy"]["environment"], "factory")
        self.assertEqual(jobs["privacy-revert"]["environment"], "factory-write")
        self.assertIn("needs.privacy.outputs.hit == 'true'", jobs["privacy-revert"]["if"])
