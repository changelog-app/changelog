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
        self.branch = self.mock(patch.object(recovery, "prepare_branch", return_value=SHA))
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
            return [p for p in self.pulls if p["head"]["ref"] == "fix/smoke-revert-17"]
        if path == "pulls?state=all&sort=created&direction=asc&per_page=100" and pages:
            return [self.original, *self.pulls]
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
                       head={"ref": data["head"], "sha": SHA, "repo": {"full_name": REPO}},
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

    def test_incident_only_uses_one_issue_write_then_writer_revalidates(self):
        env = dict(GH_REPO=REPO, ORIGINAL_PR="17", MERGE_SHA=SHA, FAILURE_URL=URL, FAILED_WORKFLOW="factory-tick.yml")
        with patch.dict(os.environ, env | {"GH_TOKEN": "test-read"}):
            recovery.main(["incident"])
            recovery.main(["incident"])
        self.branch.assert_not_called()
        writes = [c.args[1] for c in self.api.call_args_list if c.kwargs.get("data")]
        self.assertEqual(writes, ["issues"])
        self.assertIn("Smoke could not verify merge #17", self.bugs[0]["body"])
        self.detect.return_value = None
        self.recover()
        self.branch.assert_not_called()
        self.detect.return_value = 17
        with patch.dict(os.environ, env):
            recovery.main([])
        self.assertEqual((len(self.bugs), len(self.pulls)), (1, 1))

    def test_never_labels_changed_recovery_head(self):
        def changed(*args, **kwargs):
            row = self.route(*args, **kwargs)
            if args[1] == "pulls/19":
                row["head"]["sha"] = "b" * 40
            return row

        self.api.side_effect = changed
        for _ in range(2):
            with self.assertRaisesRegex(ValueError, "head changed"):
                self.recover()
        self.assertFalse(self.labels)

    def test_creates_one_checked_pr_and_incident_even_after_closure(self):
        self.recover()
        self.recover()
        self.pulls[0]["state"] = "closed"
        self.recover()
        self.assertEqual((len(self.bugs), len(self.pulls)), (1, 1))
        self.branch.assert_called_once_with(REPO, "fix/smoke-revert-17", SHA, can_push=ANY, expected=None)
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
            row = self.route(*args, **kwargs)
            if args[1] == "pulls" and kwargs.get("data"):
                row["head"]["ref"] = "renamed"
                row["state"] = "closed"
                raise RuntimeError("response lost")
            return row

        self.api.side_effect = lost
        with self.assertRaisesRegex(RuntimeError, "response lost"):
            self.recover()
        self.recover()
        self.branch.assert_called_once()
        self.assertEqual((len(self.bugs), len(self.pulls)), (1, 1))

    def test_interruption_before_post_resumes_after_complete_negative_inventory(self):
        def interrupted(*args, **kwargs):
            if args[1] == "pulls" and kwargs.get("data"):
                raise RuntimeError("interrupted before POST")
            return self.route(*args, **kwargs)

        self.api.side_effect = interrupted
        with self.assertRaisesRegex(RuntimeError, "interrupted"):
            self.recover()

        def inventory(*args, **kwargs):
            if args[1].startswith("pulls?state=all&sort=created"):
                self.assertTrue(kwargs["pages"])
                return rows
            return self.route(*args, **kwargs)

        self.api.side_effect = inventory
        for rows in ([], [self.original, self.original],
                     [self.original, {"number": 20, "user": None}],
                     [self.original, {"number": 20, "user": WRITER_USER}]):
            self.recover()
        self.branch.assert_called_once()
        self.assertFalse(self.pulls)
        rows = [self.original, {"number": 20, "user": {"id": 123}}]
        self.recover()
        self.branch.assert_called_with(REPO, "fix/smoke-revert-17", SHA, can_push=ANY, expected=SHA)
        self.recover()
        self.assertEqual((len(self.bugs), len(self.pulls)), (1, 1))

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
    def setUp(self):
        fixture = tempfile.TemporaryDirectory()
        self.addCleanup(fixture.cleanup)
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(fixture.name)
        self.git("init", "--initial-branch=main")
        self.git("config", "user.name", "Synthetic")
        self.git("config", "user.email", "synthetic@example.invalid")
        Path("base").write_text("unchanged")
        self.git("add", "base")
        self.git("commit", "-m", "base")
        self.git("switch", "-c", "change")
        Path("target").write_text("reverse")
        self.git("add", "target")
        self.git("commit", "-m", "change")
        self.git("switch", "main")
        self.git("merge", "--no-ff", "change", "-m", "merge")
        self.merge = self.git("rev-parse", "HEAD")
        Path("later").write_text("preserve")
        self.git("add", "later")
        self.git("commit", "-m", "later")
        self.main = self.git("rev-parse", "main")
        self.git("init", "--bare", "origin.git")
        self.git("remote", "add", "origin", str(Path.cwd() / "origin.git"))
        self.git("push", "origin", "main")
        original_command = recovery.command

        def run(args, **kwargs):
            if args[:2] == ["gh", "auth"]:
                return
            if args[1:3] == ["remote", "get-url"]:
                return subprocess.CompletedProcess(args, 0, stdout=f"https://github.com/{REPO}")
            return original_command(args, **kwargs)

        mock = patch.object(recovery, "command", side_effect=run)
        mock.start()
        self.addCleanup(mock.stop)

    def git(self, *args):
        return subprocess.check_output(["git", *args], text=True, stderr=subprocess.PIPE).strip()

    def prepare(self, n, expected=None):
        self.git("reset", "--hard", "main")
        return recovery.prepare_branch(REPO, f"fix/smoke-revert-{n}", self.merge, can_push=lambda: True, expected=expected)

    def test_resume_replays_on_original_main_parent_even_after_conflicting_advance(self):
        head = self.prepare(17)
        branch = "refs/heads/fix/smoke-revert-17"
        self.assertEqual(self.git("--git-dir=origin.git", "rev-parse", "main"), self.main)
        self.assertEqual(self.git("--git-dir=origin.git", "ls-tree", "--name-only", branch), "base\nlater")
        self.git("reset", "--hard", "main")
        self.git("switch", "main")
        Path("target").write_text("newer change")
        self.git("commit", "-am", "change target after merge")
        self.git("push", "origin", "main")
        self.assertEqual(self.prepare(17, expected=head), head)
        with self.assertRaisesRegex(ValueError, "reserved recovery head changed"):
            self.prepare(17, expected=self.main)
        with self.assertRaisesRegex(ValueError, "reserved recovery branch missing"):
            self.prepare(18, expected=head)
        self.assertFalse(self.prepare(18))
        self.assertEqual(self.git("ls-remote", "--refs", "origin", "refs/heads/fix/smoke-revert-18"), "")

    def test_rejects_unrelated_content_or_non_main_parent_without_rewriting_branch(self):
        valid = self.prepare(17)
        tree = self.git("rev-parse", valid + "^{tree}")
        unrelated = self.git("commit-tree", tree, "-p", self.main, "-m", "not on main")
        cases = [(self.git("rev-parse", "main^{tree}"), self.main, "unexpected recovery branch"),
                 (tree, unrelated, "unexpected recovery parent")]
        for n, (bad_tree, parent, error) in enumerate(cases, start=18):
            head = self.git("commit-tree", bad_tree, "-p", parent, "-m", "synthetic")
            branch = f"refs/heads/fix/smoke-revert-{n}"
            self.git("push", "origin", f"{head}:{branch}")
            with self.assertRaisesRegex(ValueError, error):
                self.prepare(n)
            self.assertEqual(self.git("--git-dir=origin.git", "rev-parse", branch), head)
