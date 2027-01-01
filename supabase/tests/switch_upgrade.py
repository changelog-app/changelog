"""The switch to encrypted logs on a database where people share readable ones.

instant_join.py runs this in CI, between the upgrade up to the switch and the tests that need it.
"""

from contextlib import contextmanager
from pathlib import Path
import subprocess
import time
import unittest

from old_build import AS_BEFORE, NO_ENTRY, NOTHING, REFUSED, Phone, answer, tries
from sessions import PSQL, SWITCH, Sessions, signed_in, sql

UPGRADE = []
VERSION = SWITCH.name.split("_")[0]
# What it does to rights and functions, up to its last statement, and whether it is on record.
SWITCHED = f"""select has_function_privilege('authenticated', 'create_log(text,uuid,boolean)', 'execute'),
    to_regprocedure('membership_private.closed()') is not null,
    has_function_privilege('authenticated', 'my_logs()', 'execute'),
    exists (select from pg_publication_rel where prrelid = 'public.uploads'::regclass),
    exists (select from supabase_migrations.schema_migrations where version = '{VERSION}')"""
BEFORE, AFTER = "t|f|f|f|f", "f|t|t|t|t"
# All a readable log holds.
ROWS = """select e from events e order by id; select s from summary s order by log_id;
    select b from birth_details b order by log_id; select id, owner_id from logs order by 1;
    select log_id, user_id, caregiver_id, display_name, role from members order by 1, 2;
    select id, consumed_by from invites order by 1; select count(*) from membership_private.device_recovery"""


class SwitchUpgrade(Sessions):
    def test_the_switch(self):
        """One test: it can't be undone. First in a transaction that is taken back, then the way a deploy does it."""
        self.look_at_every_row_right_and_answer()
        owner, guest, earlier, newcomer = (Phone(name) for name in ("Robin", "Sage", "Kim", "Noor"))
        for phone in (owner, guest, earlier, newcomer):
            self.addCleanup(sql, f"delete from auth.users where id = '{phone.user}'")
        owner.start()
        tablet = Phone("Robin", account=owner).come_back(owner.log)
        guest.join(owner.code())
        earlier.start().ask(earlier.changes()["end_sharing"])
        for phone in (owner, guest):
            phone.ask(phone.changes()["add_events"])
        owner.ask(owner.changes()["put_birth_details"])
        code, rows = owner.code(), sql(ROWS)
        phones = {"owner": owner, "second phone": tablet, "guest": guest, "log ended before": earlier}

        with self.stopped_at_its_end() as (upgrade, session):
            self.assertEqual(sql(SWITCHED), BEFORE, "others see none of it yet")
            for table in ("logs", "members", "events", "summary", "birth_details"):
                self.assertEqual(tries(f"set lock_timeout = '50ms'; select count(*) from {table}"), "55P03", "and wait")
            sql(f"select pg_cancel_backend({session})")
            self.assertNotEqual(upgrade.wait(timeout=60), 0, "the upgrade says that it failed")
        self.assertEqual(sql(SWITCHED), BEFORE, "an error in its last statement leaves none of it behind")
        self.assertEqual(sql(ROWS), rows)
        self.assertEqual(owner.hears(owner.questions()["membership_status"]), "owner", "people go on sharing")
        guest.ask(guest.changes()["add_events"])
        rows = sql(ROWS)
        calls = {name: {**phone.questions(), **phone.changes()} for name, phone in phones.items()}
        expected = {name: {**NOTHING, **REFUSED} for name in phones}
        expected["guest"]["create_invite"] = "42501"  # It was the owner's alone before, too.

        as_before = {(name, call): phones[name].hears(calls[name][call])
                     for name in ("owner", "guest") for call in AS_BEFORE}
        with self.stopped_at_its_end() as (upgrade, _):
            late = {(name, call): self.blocked(f"{signed_in(phones[name].user)} {query};")
                    for name in ("owner", "guest") for call, query in calls[name].items()}
            scans = {call: self.blocked(f"{signed_in(newcomer.user)} {query};")
                     for call, query in newcomer.scans(code).items()}
        self.assertEqual(upgrade.wait(timeout=60), 0, upgrade.stdout.read())
        self.assertEqual(sql(SWITCHED), AFTER)

        # What was on its way
        # End sharing by the owner hears when it ended, as after a lost answer.
        as_before["owner", "end_sharing"] = sql(f"select ended_at from logs where id = '{owner.log}'")
        for (name, call), request in late.items():
            with self.subTest(late=name, call=call):
                self.assertEqual(self.answered(request), as_before.get((name, call), expected[name][call]))
        self.assertEqual({call: self.answered(request) for call, request in scans.items()},
                         {"invite_member_name": "", "accept_invite": "22023"})
        # What comes later
        for name, phone in phones.items():
            self.assertEqual({call: phone.hears(query) for call, query in calls[name].items()}, expected[name], name)
            self.assertEqual(sql(f"set role service_role; select * from read_widget(sha256('{phone.widget_key}'))"), "",
                             "nothing for its widget")
        self.assertEqual({call: newcomer.hears(query) for call, query in newcomer.scans(code).items()}, NO_ENTRY)
        self.assertEqual(sql(ROWS), rows, "nothing readable was added, changed or deleted")
        sql("select push_dirty()")
        self.assertEqual(sql("select count(*) from push_deliveries"), "0", "an entry from just before wakes nobody")

        # A new build asks the new functions, which are open now.
        for phone in phones.values():
            self.assertEqual(phone.hears("select my_logs()"), "[]")
            self.assertEqual(sql(f"""select caregiver_id from membership_private.caregivers
                where user_id = '{phone.user}'"""), phone.caregiver)
        self.delete_account(owner)
        self.assertEqual(sql(ROWS).count(str(owner.log)), 0, "Delete account takes the readable log")
        self.assertIn(str(earlier.log), sql(ROWS), "not one of someone else")

    def look_at_every_row_right_and_answer(self):
        checks = Path(__file__).parent / "switch_upgrade.psql"
        said = subprocess.run([*PSQL, "-f", str(checks)], capture_output=True, text=True, timeout=60)
        self.assertEqual(said.returncode, 0, said.stderr)
        self.assertEqual([line for line in said.stdout.splitlines() if line.startswith(("not ok", "# "))], [])
        self.assertIn("ok 1 ", said.stdout)

    def answered(self, request):
        request.stdout, request.stderr = request.communicate(timeout=10)
        return answer(request)

    @contextmanager
    def stopped_at_its_end(self):
        """The upgrade before its last statement, which has to wait for `uploads`. Goes on after the block."""
        with self.held("lock table uploads in access exclusive mode;"):
            upgrade = subprocess.Popen(UPGRADE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            self.addCleanup(upgrade.stdout.close)
            deadline = time.monotonic() + 60
            waiting = "select pid from pg_locks where relation = 'public.uploads'::regclass and not granted"
            while not (session := sql(waiting)):
                self.assertIsNone(upgrade.poll(), "The upgrade didn't wait")
                self.assertLess(time.monotonic(), deadline, "The upgrade didn't get there")
                time.sleep(0.05)
            yield upgrade, session

    def delete_account(self, phone):
        """As the function does it."""
        sql(f"""set role service_role; delete from logs where owner_id = '{phone.user}';
            delete from members where user_id = '{phone.user}'; reset role; delete from auth.users where id = '{phone.user}'""")


if __name__ == "__main__":
    unittest.main()
