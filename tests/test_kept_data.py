import contextlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "supabase/tests"))
import kept_data  # noqa: E402

BEFORE = """keys
public.logs|["id"]
rows
public.logs|[{"id": 1, "name": "a"}]
objects
["public.logs", " trigger t", "O create trigger t"]
"""
SAME = "ran\n" + BEFORE[BEFORE.index("rows"):]
RENAMED = SAME.replace("ran\n", "ran\npublic.logs update ran\n").replace('"a"', '"b"')


class KeptDataTests(unittest.TestCase):
    def check(self, listed, after, before=BEFORE, migration="select 1;"):
        """Exit code, what it printed, and the CLI calls. `after`: the database's reply after each new migration."""
        shown = io.StringIO()
        with (tempfile.TemporaryDirectory() as temp, contextlib.redirect_stdout(shown),
              mock.patch.object(kept_data, "HERE", Path(temp)), mock.patch.object(kept_data, "MIGRATIONS", temp),
              mock.patch.object(kept_data, "names", {"base": {"001_a.sql", "003_b.sql"},
                                                     "HEAD": {"001_a.sql", "003_b.sql", *after}}.get),
              mock.patch.object(kept_data, "psql", side_effect=[
                  "", *(reply for name in sorted(after) for reply in (before, "", after[name]))]) as self.psql,
              mock.patch.object(subprocess, "run") as cli):
            Path(temp, "intended_changes.txt").write_text("# comment\n#\n\n  \n001_a.sql public.logs lost\n" + listed)
            for name in after:
                Path(temp, name).write_text(migration)
            try:
                code = 0 if kept_data.check_migrations("", "base", ["cli"]) else None
            except SystemExit as stop:
                code = stop.code
        return code, shown.getvalue(), [call.args[0] for call in cli.call_args_list]

    def test_a_change_needs_its_line(self):
        code, shown, cli = self.check("004_c.sql public.logs update ran\n", {"004_c.sql": RENAMED})
        self.assertEqual(code, 1)
        self.assertEqual(shown, "Not listed in intended_changes.txt: 004_c.sql public.logs.name changed\n")
        self.assertEqual(cli, [["cli", "db", "reset", "--no-seed", "--version", "003"]])

    def test_a_line_needs_its_change(self):
        self.assertEqual(self.check("004_c.sql public.logs lost\n", {"004_c.sql": SAME})[:2],
                         (1, "Listed in intended_changes.txt but didn't happen: 004_c.sql public.logs lost\n"))
        self.assertEqual(self.check("", {"004_c.sql": SAME})[0], 0)

    def test_each_migration_needs_its_own_lines(self):
        first = "004_c.sql public.logs update ran\n004_c.sql public.logs.name changed\n"
        both = {"004_c.sql": RENAMED, "005_d.sql": RENAMED}
        code, shown, _ = self.check(first, both)
        self.assertEqual(code, 1)
        self.assertEqual(shown, "004_c.sql: existing data kept, except "
                                "public.logs update ran, public.logs.name changed.\n"
                                "Not listed in intended_changes.txt: 005_d.sql public.logs update ran\n"
                                "Not listed in intended_changes.txt: 005_d.sql public.logs.name changed\n")
        self.assertEqual(self.check(first + first.replace("004_c", "005_d"), both)[0], 0)

    def test_lines_about_the_text_belong_to_the_other_check(self):
        self.assertEqual(self.check("004_c.sql text: drop table x\n", {"004_c.sql": SAME})[:2],
                         (0, "004_c.sql: existing data kept.\n"))

    def test_a_migration_runs_in_one_transaction_like_in_the_cli(self):
        for migration, one in (("select 1;", True), ("-- vacuum it, create an index concurrently\nselect 1;", True),
                               ("select 'concurrently';", True), ("select 1; VACUUM public.logs;", False),
                               ("create unique index\n  concurrently a on b(c);", False),
                               ("alter table a detach partition b concurrently;", False)):
            with self.subTest(migration=migration):
                self.check("", {"004_c.sql": SAME}, migration=migration)
                self.assertEqual(self.psql.call_args_list[2],
                                 mock.call(migration, *["--single-transaction"] * one))

    def test_a_migration_sorts_after_the_base(self):
        code, _, cli = self.check("", {"002_between.sql": SAME})
        self.assertIn("002_between.sql sorts before 003_b.sql", code)
        self.assertEqual(cli, [])

    def test_every_table_needs_a_row_before_the_migrations_too(self):
        code, _, cli = self.check("", {"004_c.sql": SAME}, before=BEFORE.replace("objects", "public.notes|[]\nobjects"))
        self.assertIn("no row for public.notes.", code)
        self.assertEqual(len(cli), 1)

    def test_nothing_new_leaves_the_database_alone(self):
        self.assertEqual(self.check("", {}), (None, "No new migration.\n", []))

    def test_base_comes_from_the_event(self):
        for event, expected in (({"pull_request": {"base": {"sha": "a1"}}, "before": "b2"}, "a1"),
                                ({"merge_group": {"base_sha": "c3"}}, "c3"), ({"before": "b2"}, "b2"),
                                ({"before": "0" * 40}, None), ({"inputs": {}}, None)):
            with self.subTest(event=event), tempfile.TemporaryDirectory() as temp:
                path = Path(temp, "event.json")
                path.write_text(json.dumps(event))
                with mock.patch.dict(os.environ, GITHUB_EVENT_PATH=str(path)):
                    self.assertEqual(kept_data.base(), expected)


if __name__ == "__main__":
    unittest.main()
