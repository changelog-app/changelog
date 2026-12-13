import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import ANY, patch

from scripts.factory import smoke, smoke_recovery as recovery, trusted_checks, watchdog
from scripts.factory.smoke_identity import LABELS, WRITER, WRITER_ID


REPO = "example/factory"
SHA = "a" * 40
URL = f"https://github.com/{REPO}/actions/runs/99/job/100"
WRITER_USER = {"login": WRITER, "id": WRITER_ID, "type": "Bot"}


class RecoveryTests(unittest.TestCase):
    def setUp(self):
        self.original = {
            "number": 17, "merged": True, "merge_commit_sha": SHA, "state": "closed", "labels": [],
            "base": {"ref": "main", "repo": {"full_name": REPO}}, "head": {"ref": "feature"},
            "title": "Synthetic workflow change", "body": "",
        }
        self.bugs, self.pulls, self.labels = [], [], set()
        self.api = self.mock(patch.object(recovery, "api", side_effect=self.route))
        self.branch = self.mock(patch.object(recovery, "prepare_branch", return_value=True))
        self.message = self.mock(patch.object(recovery, "git", return_value="Merge change"))
        self.detect = self.mock(patch.object(smoke, "original_pr", return_value=17))
        self.mock(patch.dict(os.environ, GH_TOKEN="test-writer", ISSUE_TOKEN="test-issues"))

    def mock(self, context):
        result = context.start()
        self.addCleanup(context.stop)
        return result

    def route(self, repo, path, *, data=None, method=None, pages=False, issue=False):
        self.assertEqual(repo, REPO)
        if path.startswith(("issues", "labels")):
            self.assertTrue(issue)
        else:
            self.assertFalse(issue)
        if path == "pulls/17":
            return self.original
        if path.startswith("issues?state=all") and pages:
            return self.bugs
        if path == "pulls?state=all&head=example:fix/smoke-revert-17&per_page=100" and pages:
            return self.pulls
        if path == "issues":
            row = dict(data, user={"id": 41898282}, number=18, labels=[{"name": "bug"}])
            self.bugs.append(row)
            return row
        if path == "issues/18":
            if data:
                self.assertEqual(method, "PATCH")
                self.bugs[0].update(data)
            return self.bugs[0]
        if path == "pulls":
            self.assertEqual((data["base"], data["head"]), ("main", "fix/smoke-revert-17"))
            row = dict(data, user=WRITER_USER, labels=[], number=19, state="open", draft=False,
                       head={"ref": data["head"], "repo": {"full_name": REPO}},
                       base={"ref": data["base"], "repo": {"full_name": REPO}})
            self.pulls.append(row)
            return row
        if path == "pulls/19":
            return self.pulls[0]
        if path == "labels?per_page=100" and pages:
            return [{"name": name} for name in self.labels]
        if path == "labels":
            self.labels.add(data["name"])
            return data
        if path == "issues/19/labels":
            self.assertLessEqual(set(data["labels"]), self.labels)
            self.pulls[0]["labels"] = [{"name": name} for name in data["labels"]]
            return self.pulls[0]["labels"]
        self.fail(f"unexpected API call: {path}")

    def recover(self):
        recovery.recover(REPO, "17", SHA, URL, "factory-tick.yml")

    def test_creates_one_checked_pr_and_incident_even_after_closure(self):
        self.recover()
        self.recover()
        self.pulls[0]["state"] = "closed"
        self.recover()
        self.assertEqual((len(self.bugs), len(self.pulls)), (1, 1))
        self.branch.assert_called_once_with(REPO, "fix/smoke-revert-17", SHA, can_push=ANY)
        self.assertEqual(recovery.label_names(self.pulls[0]), LABELS)
        for expected in [URL, "#17", "factory-tick.yml", "#19"]:
            self.assertIn(expected, self.bugs[0]["body"])

    def test_conflict_keeps_one_bug_with_link(self):
        self.branch.return_value = False
        self.recover()
        self.recover()
        self.assertEqual((len(self.bugs), self.pulls), (1, []))
        self.assertIn(URL, self.bugs[0]["body"])
        self.assertEqual(self.bugs[0]["body"].count("conflicts"), 1)

    def test_create_response_lost_and_branch_renamed_does_not_authorize_another_pr(self):
        def lost(*args, **kwargs):
            if args[1] == "pulls" and kwargs.get("data"):
                raise RuntimeError("response lost")
            return self.route(*args, **kwargs)

        self.api.side_effect = lost
        with self.assertRaisesRegex(RuntimeError, "response lost"):
            self.recover()
        self.recover()
        self.branch.assert_called_once()
        self.assertEqual(len(self.bugs), 1)

    def test_rejects_halts_and_wrong_merge_identity(self):
        for change in ({"labels": [{"name": "factory:halt"}]}, {"merged": False}, {"merge_commit_sha": "b" * 40},
                       {"base": {"ref": "next", "repo": {"full_name": REPO}}}):
            with self.subTest(change=change), patch.dict(self.original, change):
                self.recover()
        self.branch.assert_not_called()
        self.assertFalse(any(c.kwargs.get("data") for c in self.api.call_args_list))

    def test_revert_metadata_files_one_incident_but_never_a_revert(self):
        for change in ({"labels": [{"name": "factory:revert"}]}, {"title": 'Revert "synthetic"'},
                       {"head": {"ref": "fix/smoke-revert-99"}}, {"body": recovery.marker(8, SHA)},
                       {"body": "Reverts example/factory#8"}):
            with self.subTest(change=change), patch.dict(self.original, change):
                self.recover()
        self.message.return_value = "Merge synthetic\n\nThis reverts commit " + SHA
        self.recover()
        self.message.return_value = "Normal merge"
        self.bugs.append({"user": {"id": 41898282}, "body":
                          "<!-- factory-smoke-bug:v1:10 -->\n" + recovery.reverted(17)})
        self.recover()
        self.branch.assert_not_called()
        self.assertEqual(len(self.bugs), 2)
        self.assertIn("itself a revert", self.bugs[0]["body"])
        self.assertIn(URL, self.bugs[0]["body"])

    def test_nonfactory_or_mismatched_sha_never_writes(self):
        for value in (None, 42):
            self.detect.return_value = value
            self.recover()
        self.api.assert_not_called()
        self.branch.assert_not_called()

    def test_only_exact_writer_reverts_can_enter_normal_queue_and_trusted_checks(self):
        self.recover()
        pr = self.pulls[0]
        pr["head"]["sha"] = SHA
        run = {"head_sha": SHA, "event": "pull_request", "path": ".github/workflows/ci.yml",
               "head_repository": {"full_name": REPO}}
        for allowed, change in [(True, {}), (False, {"labels": []}), (False, {"user": WRITER_USER | {"id": 5}}),
                                (False, {"head": pr["head"] | {"ref": "fix/another"}})]:
            live = pr | change
            self.assertEqual(watchdog.update_candidate(live, REPO, set(), require_armed=False), allowed)
            with patch.object(trusted_checks, "REPO", REPO), patch.dict(os.environ, FACTORY_ALLOWED_AUTHORS="[]"), \
                    patch.object(trusted_checks, "api", side_effect=[[live], live]):
                self.assertEqual(trusted_checks.candidate(run) is not None, allowed)
        self.assertFalse(watchdog.update_candidate(pr | {"draft": True}, REPO, set(), require_armed=False))
        self.assertFalse(watchdog.update_candidate(pr, REPO, set(), require_armed=True))


class GitRecoveryTests(unittest.TestCase):
    def test_reverses_only_merge_on_new_branch_and_can_resume_after_push(self):
        root = Path.cwd()
        with tempfile.TemporaryDirectory() as fixture:
            folder = Path(fixture)
            def git(*args):
                return subprocess.check_output(["git", *args], cwd=folder, text=True, stderr=subprocess.PIPE).strip()

            git("init", "--initial-branch=main")
            git("config", "user.name", "Synthetic")
            git("config", "user.email", "synthetic@example.invalid")
            (folder / "base").write_text("unchanged")
            git("add", "base")
            git("commit", "-m", "base")
            git("switch", "-c", "change")
            (folder / "target").write_text("reverse")
            git("add", "target")
            git("commit", "-m", "change")
            git("switch", "main")
            git("merge", "--no-ff", "change", "-m", "merge")
            merge = git("rev-parse", "HEAD")
            (folder / "later").write_text("preserve")
            git("add", "later")
            git("commit", "-m", "later")
            main = git("rev-parse", "main")
            git("init", "--bare", "origin.git")
            git("remote", "add", "origin", str(folder / "origin.git"))
            git("push", "origin", "main")
            original_command = recovery.command

            def run(args, **kwargs):
                if args[:2] == ["gh", "auth"]:
                    return
                if args[1:3] == ["remote", "get-url"]:
                    return subprocess.CompletedProcess(args, 0, stdout=f"https://github.com/{REPO}")
                return original_command(args, **kwargs)

            with patch.object(recovery, "command", side_effect=run):
                os.chdir(folder)
                try:
                    for _ in range(2):
                        git("reset", "--hard", main)
                        self.assertTrue(recovery.prepare_branch(REPO, "fix/smoke-revert-17", merge, can_push=lambda: True))
                finally:
                    os.chdir(root)
            branch = "refs/heads/fix/smoke-revert-17"
            self.assertEqual(git("--git-dir=origin.git", "rev-parse", "main"), main)
            self.assertEqual(git("--git-dir=origin.git", "ls-tree", "--name-only", branch), "base\nlater")
