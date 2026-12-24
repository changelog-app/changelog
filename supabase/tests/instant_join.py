"""Local Supabase upgrade and two-session tests, starting at 20261219030000."""

import json
import os
import subprocess
import sys
import time
import unittest
from urllib.parse import unquote, urlsplit
from uuid import uuid4

PSQL = ["psql", "-XqAt", "-v", "ON_ERROR_STOP=1", "-v", "VERBOSITY=verbose"]


def sql(query):
    return subprocess.check_output(PSQL, input=query, text=True, timeout=15).strip()


def signed_in(user):
    return f"""set role authenticated;
        set request.jwt.claims = '{{"sub":"{user}","role":"authenticated"}}';"""


class InstantJoinTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.owner, cls.guest, cls.first, cls.second = uuid4(), uuid4(), uuid4(), uuid4()
        cls.nonce = uuid4()
        users = f"'{cls.owner}', '{cls.guest}', '{cls.first}', '{cls.second}'"
        cls.addClassCleanup(sql, f"delete from auth.users where id in ({users})")
        cls.log = sql(f"""
            insert into auth.users(id) select unnest(array[{users}]::uuid[]);
            insert into auth.identities(user_id, provider_id, provider, identity_data)
                select id, id::text, 'apple', jsonb_build_object('sub', id)
                from auth.users where id in ({users});
            {signed_in(cls.owner)}
            select create_log('Owner', gen_random_uuid(), true);
        """)
        code = cls.invite()
        cls.before = sql(f"""
            {signed_in(cls.guest)}
            select accept_invite('{code}', 'Guest', '{cls.nonce}', true) as joined \\gset
            select membership_status('{cls.log}', true), join_id
                from membership_for_caregiver('{cls.nonce}', true);
        """)
        # Push work already waiting: an unplanned job, an open timer channel, a recent push.
        cls.phone, cls.tablet, cls.timer = uuid4(), uuid4(), uuid4()
        sql(f"""
            insert into devices(id, log_id, user_id, apns_token, widget_token, last_bg_push_at) values
                ('{cls.phone}', '{cls.log}', '{cls.owner}', 'a1', 'b1', now() - interval '5 minutes'),
                ('{cls.tablet}', '{cls.log}', '{cls.owner}', 'a2', 'b2', now() - interval '5 minutes');
            insert into push_jobs(event_id, log_id, source_event_id) values ('{cls.timer}', '{cls.log}', '{cls.timer}');
            insert into la_sessions(log_id, start_id, channel_id, state, started_at_ms)
                values ('{cls.log}', '{cls.timer}', 'synthetic-channel', 'open', 1);
        """)
        subprocess.run(UPGRADE, check=True)
        cls.upgraded = sql(f"""
            select bool_and(bg_dirty and widget_dirty and previous_bg_push_at = last_bg_push_at) from devices
                where id in ('{cls.phone}', '{cls.tablet}');
            select planned from push_jobs where event_id = '{cls.timer}';
            select state from la_sessions where start_id = '{cls.timer}';
            select count(*) from push_private.retired_channels where channel_id = 'synthetic-channel';
        """)

    @classmethod
    def invite(cls):
        return sql(f"{signed_in(cls.owner)} select create_invite('{cls.log}', true)->>'code';")

    def test_pending_member_activated_by_upgrade(self):
        status, join_id = self.before.split("|")
        self.assertEqual(status, "pending")
        after = sql(f"""
            {signed_in(self.guest)}
            select membership_status('{self.log}', true), join_id
                from membership_for_caregiver('{self.nonce}', true) where log_id = '{self.log}';
        """)
        self.assertEqual(after, f"active|{join_id}")

    def test_concurrent_redemption(self):
        code = self.invite()
        # Hold the winner's transaction open until PostgreSQL confirms the other RPC is blocked.
        with subprocess.Popen(PSQL, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as winner:
            winner.stdin.write(f"begin; {signed_in(self.first)}\n"
                               f"select pg_backend_pid(), accept_invite('{code}', 'First', gen_random_uuid(), true);\n")
            winner.stdin.flush()
            pid, joined = winner.stdout.readline().strip().split("|")
            self.assertEqual(joined, self.log)
            query = f"""set application_name = '{self.second}';
                {signed_in(self.second)}
                select accept_invite('{code}', 'Second', gen_random_uuid(), true);"""
            with subprocess.Popen(PSQL + ["-c", query], stderr=subprocess.PIPE, text=True) as loser:
                try:
                    deadline = time.monotonic() + 10
                    blocked = f"""select exists (select from pg_stat_activity
                        where application_name = '{self.second}' and {int(pid)} = any(pg_blocking_pids(pid)))"""
                    while sql(blocked) != "t":
                        if loser.poll() is not None or time.monotonic() >= deadline:
                            self.fail("Second redemption did not wait for the first")
                        time.sleep(0.05)
                finally:
                    winner.communicate("commit;\n", timeout=10)
                self.assertEqual(winner.returncode, 0)
                _, error = loser.communicate(timeout=10)
                self.assertNotEqual(loser.returncode, 0)
                self.assertIn("22023: Invalid invite", error)
        self.assertEqual(sql(f"""select consumed_by from invites
            where code_hash = sha256(convert_to('{code}', 'UTF8'))"""), str(self.first))
        self.assertEqual(sql(f"{signed_in(self.first)} select membership_status('{self.log}', true)"), "active")
        self.assertEqual(sql(f"{signed_in(self.second)} select membership_status('{self.log}', true)"), "removed")

    def test_upgrade_marks_devices_and_ends_timers(self):
        self.assertEqual(self.upgraded.split(), ["t", "t", "ended", "1"])

    def race(self, first, second):
        """Commit `first` only once PostgreSQL confirms that `second` waits for it."""
        name = uuid4()
        with subprocess.Popen(PSQL, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as leader:
            leader.stdin.write(f"begin; {first}\nselect 'held', pg_backend_pid();\n")
            leader.stdin.flush()
            pid = next(line for line in leader.stdout if line.startswith("held|")).strip().split("|")[1]
            with subprocess.Popen(PSQL + ["-c", f"set application_name = '{name}'; {second}"]) as follower:
                try:
                    deadline = time.monotonic() + 10
                    while sql(f"""select exists (select from pg_stat_activity where application_name = '{name}'
                            and {int(pid)} = any(pg_blocking_pids(pid)))""") != "t":
                        if follower.poll() is not None or time.monotonic() >= deadline:
                            self.fail("The second session did not wait for the first")
                        time.sleep(0.05)
                finally:
                    leader.communicate("commit;\n", timeout=10)
                self.assertEqual(follower.wait(timeout=10), 0)

    def entry(self, user):
        return f"""{signed_in(user)}
            insert into events(log_id, line) select '{self.log}', jsonb_build_object('v', 2, 'id', gen_random_uuid(),
                'by', caregiver_id, 'at', 1, 'hlc', '[1,0]'::jsonb, 'type', 'bottle')::text
                from members where log_id = '{self.log}' and user_id = '{user}'; reset role;"""

    def rested(self):
        sql(f"""update devices set bg_dirty = true, widget_dirty = false, last_bg_push_at = null,
            previous_bg_push_at = null where log_id = '{self.log}'""")

    def marked(self):
        return sql(f"""select count(*) from devices where bg_dirty and id in ('{self.phone}', '{self.tablet}')""")

    def test_entry_stored_during_a_sweep_is_not_lost(self):
        self.rested()
        self.race("select push_dirty();", self.entry(self.owner))
        self.assertEqual(self.marked(), "2")

    def test_entry_still_uploading_survives_other_pushes(self):
        # Both entries begin before either push. The slower one commits after the other was announced.
        self.rested()
        self.race(self.entry(self.owner), self.entry(self.owner))
        sql("select push_dirty();")
        self.assertEqual(self.marked(), "0")
        with subprocess.Popen(PSQL, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as slow:
            slow.stdin.write(f"begin; {self.entry(self.owner)}\nselect 'held';\n")
            slow.stdin.flush()
            next(line for line in slow.stdout if line.startswith("held"))
            self.assertEqual(sql("select count(*) from push_dirty();"), "0")
            slow.communicate("commit;\n", timeout=10)
        self.assertEqual(self.marked(), "2")


if __name__ == "__main__":
    db = urlsplit(json.load(sys.stdin)["DB_URL"])
    if db.hostname not in {"127.0.0.1", "localhost", "::1"}:
        sys.exit("Expected local Supabase")
    os.environ.update(PGHOST=db.hostname, PGPORT=str(db.port), PGUSER=db.username,
                      PGPASSWORD=unquote(db.password), PGDATABASE=db.path.lstrip("/"))
    UPGRADE = sys.argv[1:]
    unittest.main(argv=sys.argv[:1])
