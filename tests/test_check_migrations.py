import subprocess
import tempfile
import unittest
from pathlib import Path

from tests.test_assignment_isolation import WORKFLOWS, load_workflow


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts/check-migrations.sh"
ZERO = "0" * 40


class CheckMigrationsTests(unittest.TestCase):
    def setUp(self):
        fixture = tempfile.TemporaryDirectory()
        self.addCleanup(fixture.cleanup)
        self.repo = Path(fixture.name)
        self.git("init", "--quiet")
        self.git("config", "user.name", "Test")
        self.git("config", "user.email", "test@example.invalid")
        self.migrations = self.repo / "supabase/migrations"
        self.migrations.mkdir(parents=True)
        self.first = self.migrations / "001_first.sql"
        self.first.write_text("create table first (id int);\n")
        self.base = self.commit()

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.repo, text=True).strip()

    def commit(self):
        self.git("add", "-A")
        self.git("commit", "--quiet", "-m", "fixture")
        return self.git("rev-parse", "HEAD")

    def check(self, base, head, *, passes):
        result = subprocess.run([SCRIPT, base, head], cwd=self.repo, capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, passes, result.stderr)

    def test_scans_added_blobs_across_push_not_worktree_or_only_last_commit(self):
        path = self.migrations / "002 suspicious\nname.sql"
        path.write_text("alter table first DrOp column id;\n")
        bad = self.commit()
        path.write_text("alter table first add column note text;\n")
        self.check(self.base, bad, passes=False)
        self.git("restore", ".")
        (self.repo / "elsewhere.sql").write_text("drop table t;\n")
        head = self.commit()
        self.check(bad, head, passes=True)
        self.check(self.base, head, passes=False)
        self.check(ZERO, head, passes=False)

    def test_additive_migrations_and_empty_push_base(self):
        (self.migrations / "002_child.sql").write_text(
            "create table child (rename_count int references first(id) on delete cascade);\n"
        )
        head = self.commit()
        self.check(self.base, head, passes=True)
        self.check(ZERO, head, passes=True)

    def test_pr_workflows_keep_migrations_added_to_main_after_branching(self):
        self.git("branch", "feature")
        (self.migrations / "002_main.sql").write_text("select 2;\n")
        tip = self.commit()
        self.git("checkout", "--quiet", "feature")
        (self.migrations / "003_feature.sql").write_text("select 3;\n")
        feature = self.commit()
        self.git("merge", "--quiet", "--no-edit", tip)
        refs = {"github.event.pull_request.base.sha": tip, "github.event.pull_request.head.sha": feature,
                "github.sha": self.git("rev-parse", "HEAD")}

        def resolve(expression):
            keys = expression.removeprefix("${{").removesuffix("}}").split("||")
            return next(refs[k.strip()] for k in keys if k.strip() in refs)

        for workflow, job in (("ci", "ci-core"), ("copilot-setup-steps", "copilot-setup-steps")):
            with self.subTest(workflow=workflow):
                steps = load_workflow(WORKFLOWS / f"{workflow}.yml")["jobs"][job]["steps"]
                env = next(step["env"] for step in steps if "BASE_SHA" in step.get("env", {}))
                self.check(resolve(env["BASE_SHA"]), resolve(env["HEAD_SHA"]), passes=True)

    def test_local_default_refuses_uncommitted_migrations(self):
        self.git("update-ref", "refs/remotes/origin/main", self.base)
        local = self.repo / "scripts/check.sh"
        local.parent.mkdir()
        local.write_bytes((ROOT / "scripts/check.sh").read_bytes())
        for state in ("unstaged", "untracked", "staged"):
            with self.subTest(state=state):
                self.git("reset", "--hard", self.base)
                path = (self.migrations / "002_new.sql") if state == "untracked" else self.first
                path.write_text("select 2;\n")
                if state == "staged":
                    self.git("add", path)
                result = subprocess.run(["bash", local], cwd=self.repo, capture_output=True, text=True)
                self.assertEqual(result.returncode, 2)
                self.assertIn("Migration changes are uncommitted", result.stderr)
                if state == "untracked":
                    path.unlink()

    def test_existing_paths_are_immutable(self):
        for operation in ("edit", "rename", "delete"):
            with self.subTest(operation=operation):
                self.git("reset", "--hard", self.base)
                if operation == "edit":
                    self.first.write_text("select 1;\n")
                elif operation == "rename":
                    self.first.rename(self.migrations / "002_renamed.sql")
                else:
                    self.first.unlink()
                self.check(self.base, self.commit(), passes=False)

    def test_destructive_keywords_and_symlinks(self):
        path = self.migrations / "002_next.sql"
        for sql in ("TRUNCATE first;", "ALTER TABLE first ReNaMe TO another;",
                    "DELETE -- explanatory note\n FrOm first;", "DELETE -- note\rFROM first;",
                    "DELETE/*note /*nested*/ more*/FROM first;"):
            with self.subTest(sql=sql):
                path.write_text(sql)
                self.check(self.base, self.commit(), passes=False)
        path.unlink()
        path.symlink_to("../external.sql")
        self.check(self.base, self.commit(), passes=False)

    def test_unavailable_range_fails_closed(self):
        self.check("1" * 40, self.base, passes=False)
