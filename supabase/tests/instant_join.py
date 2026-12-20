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
        subprocess.run(UPGRADE, check=True)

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


if __name__ == "__main__":
    db = urlsplit(json.load(sys.stdin)["DB_URL"])
    if db.hostname not in {"127.0.0.1", "localhost", "::1"}:
        sys.exit("Expected local Supabase")
    os.environ.update(PGHOST=db.hostname, PGPORT=str(db.port), PGUSER=db.username,
                      PGPASSWORD=unquote(db.password), PGDATABASE=db.path.lstrip("/"))
    UPGRADE = sys.argv[1:]
    unittest.main(argv=sys.argv[:1])
