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

BASE, NEW = {"001_first.sql", "002_second.sql"}, "003_third.sql"
BEFORE = """keys
public.logs|["id"]
rows
public.logs|[{"id": 1, "name": "a"}]
"""
AFTER = """ran
public.logs update ran
rows
public.logs|[{"id": 1, "name": "b"}]
"""


class KeptDataTests(unittest.TestCase):
    def check(self, listed, new=NEW, after=AFTER):
        """Exit code, what it printed, and the CLI calls, with the database's replies made up."""
        shown = io.StringIO()
        with (tempfile.TemporaryDirectory() as temp, contextlib.redirect_stdout(shown),
              mock.patch.object(kept_data, "HERE", Path(temp)),
              mock.patch.object(kept_data, "names", {"base": BASE, "HEAD": BASE | ({new} if new else set())}.get),
              mock.patch.object(kept_data, "psql", side_effect=[BEFORE, after]),
              mock.patch.object(subprocess, "run") as cli):
            Path(temp, "intended_changes.txt").write_text("# comment\n001_first.sql public.logs lost\n" + listed)
            try:
                code = 0 if kept_data.check_migrations("", "base", ["cli"]) else None
            except SystemExit as stop:
                code = stop.code
        return code, shown.getvalue(), [call.args[0] for call in cli.call_args_list]

    def test_a_change_needs_its_line(self):
        code, shown, cli = self.check("003_third.sql public.logs update ran\n")
        self.assertEqual(code, 1)
        self.assertEqual(shown, "Not listed in intended_changes.txt: 003_third.sql public.logs.name changed\n")
        self.assertEqual(cli, [["cli", "db", "reset", "--no-seed", "--version", "002"], ["cli", "migration", "up"]])

    def test_a_line_needs_its_change(self):
        unchanged = AFTER.replace("public.logs update ran\n", "").replace('"b"', '"a"')
        self.assertEqual(self.check("003_third.sql public.logs lost\n", after=unchanged)[:2],
                         (1, "Listed in intended_changes.txt but didn't happen: public.logs lost\n"))
        self.assertEqual(self.check("", after=unchanged)[0], 0)

    def test_listed_changes_pass(self):
        listed = "003_third.sql public.logs update ran\n003_third.sql public.logs.name changed\n"
        self.assertEqual(self.check(listed)[0], 0)

    def test_a_migration_sorts_after_the_base(self):
        code, _, cli = self.check("", new="0015_between.sql")
        self.assertIn("0015_between.sql sorts before 002_second.sql", code)
        self.assertEqual(cli, [])

    def test_every_table_needs_a_row_before_the_migrations_too(self):
        with mock.patch(f"{__name__}.BEFORE", BEFORE + "public.notes|[]\n"):
            code, _, cli = self.check("")
        self.assertIn("no row for public.notes.", code)
        self.assertEqual(len(cli), 1)

    def test_nothing_new_leaves_the_database_alone(self):
        self.assertEqual(self.check("", new=None), (None, "No new migration.\n", []))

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
