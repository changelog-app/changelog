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
code
"""
SAME = "ran\n" + BEFORE[BEFORE.index("rows"):]
RENAMED = SAME.replace("ran\n", "ran\npublic.logs update ran\n").replace('"a"', '"b"')


class KeptDataTests(unittest.TestCase):
    def check(self, listed, after, before=BEFORE):
        """Exit code, what it printed, and the CLI calls. `after`: the database's reply after each new migration."""
        shown = io.StringIO()
        with (tempfile.TemporaryDirectory() as temp, contextlib.redirect_stdout(shown),
              mock.patch.object(kept_data, "HERE", Path(temp)), mock.patch.object(kept_data, "MIGRATIONS", temp),
              mock.patch.object(kept_data, "names", {"base": {"001_a.sql", "003_b.sql"},
                                                     "HEAD": {"001_a.sql", "003_b.sql", *after}}.get),
              mock.patch.object(kept_data, "psql", side_effect=[
                  "", *(reply for name in sorted(after) for reply in (before, "", after[name]))]),
              mock.patch.object(subprocess, "run") as cli):
            Path(temp, "intended_changes.txt").write_text("# comment\n\n  \n001_a.sql public.logs lost\n" + listed)
            for name in after:
                Path(temp, name).write_text("select 1;")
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

    def test_what_nothing_can_watch_is_read_from_the_text(self):
        for migration, expected in (
                ("delete from vault.secrets;", {"vault.secrets delete in the text"}),
                ("TRUNCATE TABLE auth.sessions CASCADE;", {"auth.sessions truncate in the text"}),
                ("delete /* why */ from -- note\n only \"storage\".\"objects\";",
                 {"storage.objects delete in the text"}),
                ("drop table if exists realtime.messages; update auth.users set id = id;",
                 {"realtime.messages drop in the text", "auth.users update in the text"}),
                ("truncate public.t, auth.sessions;", {"auth.sessions truncate in the text"}),
                ("drop table public.t, only vault.x cascade;", {"vault.x drop in the text"}),
                ("drop policy p on storage.objects; alter policy p on storage.objects using (true);",
                 {"storage.objects drop in the text", "storage.objects alter in the text"}),
                ("select '--'; delete from vault.secrets;", {"vault.secrets delete in the text"}),
                ("select cron.schedule('x', '0 0 * * *', 'truncate auth.sessions');",
                 {"auth.sessions truncate in the text"}),
                ("set search_path = vault; delete from secrets;", {"search_path vault in the text"}),
                ("set local search_path to '$user', public, \"auth\";", {"search_path auth in the text"}),
                ("select set_config('search_path', 'storage', true);", {"search_path storage in the text"}),
                ("create function f() returns uuid set search_path = '' as $$ select auth.uid(), 1 $$;", set()),
                ("do $a$ begin if now() > '2027-01-01' then DELETE\n FROM events; end if; end $a$;",
                 {"code: delete from events"}),
                ("do $$ begin perform from t for update; execute format('drop table %I', 'x'); end $$;",
                 {"code: drop table %i"}),
                ("-- delete from auth.users\nselect auth.uid(); create table t(id uuid references auth.users);", set()),
                ("alter table t drop constraint c, add foreign key (u) references auth.users;", set()),
                ("insert into t select id from auth.users on conflict do nothing;", set()),
                ("create function f() returns int set search_path = '' as 'delete from t' language sql;", set()),
                ("delete from cron.job_run_details; delete from public.events;", set())):
            with self.subTest(migration=migration):
                self.assertEqual(set(kept_data.written(migration)), expected)

    def test_what_code_could_write_is_read_from_its_text(self):
        before = (["select sweep()"], {"sweep": {"begin perform old(); delete from t; end"}, "old": {"select 1"}})
        jobs, functions = before
        sweep = {"code: delete from t"}
        for migration, after, expected in (
                ("select 1;", before, set()),
                ("select 1;", (jobs, {**functions, "old": {"select 2"}}), sweep),
                ("select 1;", (jobs, {**functions, "other": {"delete from u"}}), set()),
                ("select 1;", (["select sweep(), 1"], functions), sweep),
                ("select 1;", ([*jobs, "truncate u"], functions), {"code: truncate u"}),
                ("select 1;", ([*jobs, "delete from cron.job_run_details"], functions), set()),
                ("select cron.schedule('again', 'select sweep()');", before, set()),
                ("select sweep();", before, sweep),
                ("do $$ begin perform sweep(); end $$;", before, sweep),
                ("create function f() returns void as $$ begin delete from u; end $$;"
                 "grant execute on function f() to a; create trigger t after insert on u execute function f();",
                 before, set()),
                ("create function x.f(a int) returns void set search_path = '' as $$ begin update u set a = 1; end $$;"
                 " with y as (select x.f(1)) select 1; drop function x.f(int);", before, {"code: update u"}),
                ("do $$ begin insert into t values (1) on conflict do update set a = 1; end $$;", before,
                 {"code: insert into t"})):
            with self.subTest(migration=migration, after=after):
                self.assertEqual(set(kept_data.written(migration, before, after)), expected)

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
