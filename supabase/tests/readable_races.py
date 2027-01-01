"""Two sessions at once on a readable log, before the switch, and the upgrade up to it from
20261219030000. The switch itself runs here only in transactions that are taken back."""

import json
import subprocess
import time
from types import SimpleNamespace
from uuid import uuid4

from sessions import PSQL, SWITCH, Sessions, signed_in, sql, without_the_switch

UPGRADE = []


class ReadableRaces(Sessions):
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
            {cls.entry(cls, cls, cls.owner) * 2}
        """)
        with without_the_switch():
            subprocess.run(UPGRADE, check=True)
        cls.upgraded = sql(f"""
            select bool_and(bg_dirty and widget_dirty and previous_bg_push_at = last_bg_push_at) from devices
                where id in ('{cls.phone}', '{cls.tablet}');
            select planned from push_jobs where event_id = '{cls.timer}';
            select state from la_sessions where start_id = '{cls.timer}';
            select count(*) from push_private.retired_channels where channel_id = 'synthetic-channel';
        """)
        cls.stored = sql(f"""
            select rows, bytes = (select sum(octet_length(line)) from events where created_by = user_id)
                from membership_private.stored where user_id = '{cls.owner}';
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

    def test_upgrade_counts_what_is_stored_already(self):
        self.assertEqual(self.stored, "2|t")

    def family(self):
        """Owner with a phone and a tablet, guest with a phone, one shared log. All pushes rested."""
        home = SimpleNamespace(**{name: uuid4() for name in ("owner", "guest", "log", "phone", "tablet", "partner")})
        self.addCleanup(sql, f"delete from auth.users where id in ('{home.owner}', '{home.guest}')")
        sql(f"""
            insert into auth.users(id) values ('{home.owner}'), ('{home.guest}');
            insert into logs(id, owner_id, practice) values ('{home.log}', '{home.owner}', true);
            insert into members(log_id, user_id, caregiver_id, display_name, role, status) values
                ('{home.log}', '{home.owner}', gen_random_uuid(), 'A', 'owner', 'active'),
                ('{home.log}', '{home.guest}', gen_random_uuid(), 'B', 'member', 'active');
            insert into devices(id, log_id, user_id, apns_token) values ('{home.phone}', '{home.log}', '{home.owner}', 'a1'),
                ('{home.tablet}', '{home.log}', '{home.owner}', 'a2'), ('{home.partner}', '{home.log}', '{home.guest}', 'a3');
        """)
        return home

    def entry(self, home, user):
        return f"""{signed_in(user)}
            insert into events(log_id, line) select '{home.log}', jsonb_build_object('v', 2, 'id', gen_random_uuid(),
                'by', caregiver_id, 'at', 1, 'hlc', '[1,0]'::jsonb, 'type', 'bottle')::text
                from members where log_id = '{home.log}' and user_id = '{user}'; reset role;"""

    def upload(self, home, user=None):
        """Fails if it waits for anyone."""
        sql(f"set lock_timeout = '20ms'; {self.entry(home, user or home.owner)}")

    def swept(self, home):
        """Devices the sweep reaches, by name."""
        names = {str(value): name for name, value in vars(home).items()}
        found = sql(f"""select push_dirty(); select 'to', device_id from push_deliveries
            join push_jobs using (event_id) where log_id = '{home.log}' and push_jobs.created_at = (
                select max(created_at) from push_jobs where log_id = '{home.log}');""")
        return sorted(names[line[3:]] for line in found.splitlines() if line.startswith("to|"))

    def waiting(self, home):
        return int(sql(f"select count(*) from push_private.marks where log_id = '{home.log}' and taken_by is null"))

    def test_a_late_commit_never_lands_behind_a_row_already_read(self):
        home, other = self.family(), self.family()
        with self.held(self.entry(home, home.owner)):
            late = self.blocked(self.entry(home, home.guest))
            self.upload(other)
            self.assertEqual(self.swept(home), [], "a sweep doesn't wait for an upload")
        self.assertEqual(late.communicate(timeout=10)[1], "")
        self.assertEqual(sql(f"""select created_by = '{home.guest}' from events
            where log_id = '{home.log}' order by created_at"""), "f\nt")
        self.assertEqual(self.waiting(home), 2)

    def test_removal_while_an_upload_waits(self):
        home = self.family()
        with self.held(self.entry(home, home.owner)):
            late = self.blocked(self.entry(home, home.guest))
            sql(f"delete from members where log_id = '{home.log}' and user_id = '{home.guest}'")
        self.assertIn("Active caregiver required", late.communicate(timeout=10)[1])

    def test_an_entry_stored_during_a_sweep_waits_for_the_next(self):
        home = self.family()
        self.upload(home)
        self.assertEqual(self.swept(home), ["partner", "phone", "tablet"])
        sql(f"update devices set last_bg_push_at = null where log_id = '{home.log}'")
        with self.held("select push_dirty();"):
            self.upload(home)
        self.assertEqual(self.waiting(home), 1, "an entry stored during a sweep is for the next one")

    def test_upload_while_a_device_registers(self):
        home = self.family()
        caregiver = sql(f"select caregiver_id from members where user_id = '{home.owner}'")
        with self.held(f"""{signed_in(home.owner)}
                select register_push_device('{home.tablet}', '{home.log}', 'b2', '{caregiver}'); reset role;"""):
            self.upload(home)
            self.upload(home, home.guest)
            self.assertEqual(self.swept(home), [], "a busy device defers the log, not part of it")
            self.assertEqual(self.waiting(home), 2)
        self.assertEqual(self.swept(home), ["partner", "phone", "tablet"])
        self.assertEqual(self.waiting(home), 0)

    def test_upload_while_a_member_is_removed(self):
        home = self.family()
        with self.held(f"""{signed_in(home.owner)}
                delete from members where log_id = '{home.log}' and user_id = '{home.guest}'; reset role;"""):
            self.upload(home)
        self.assertEqual(self.swept(home), ["phone", "tablet"])

    def test_removal_while_a_phone_returns(self):
        """Whichever comes first, a removed member's new phone stays out."""
        for first in ("removal", "return"):
            with self.subTest(first=first):
                home, nonce = self.family(), uuid4()
                sql(f"""insert into auth.identities(user_id, provider_id, provider, identity_data)
                    values ('{home.guest}', '{home.guest}', 'apple', jsonb_build_object('sub', '{home.guest}'))""")
                remove = f"""{signed_in(home.owner)}
                    delete from members where log_id = '{home.log}' and user_id = '{home.guest}'; reset role;"""
                back = f"{signed_in(home.guest)} select return_to_log('{home.log}', '{nonce}', true); reset role;"
                with self.held(remove if first == "removal" else back):
                    late = self.blocked(back if first == "removal" else remove)
                error = late.communicate(timeout=10)[1]
                if first == "removal":
                    self.assertIn("22023: No access to this log", error)
                else:
                    self.assertEqual(error, "")
                self.assertEqual(sql(f"""
                    select count(*) from membership_private.device_recovery where log_id = '{home.log}';
                    {signed_in(home.guest)}
                    select count(*) from membership_for_caregiver('{nonce}', true);
                    select membership_status('{home.log}', true);""").split(), ["0", "0", "removed"])

    def test_upload_while_an_account_is_erased(self):
        home = self.family()
        with self.held(f"delete from auth.users where id = '{home.guest}';"):
            self.upload(home)
        self.assertEqual(self.swept(home), ["phone", "tablet"])

    def content(self, feeds, **more):
        """Times and what a widget shows, as the app sends them."""
        shown = {"since_ms": 1, "day_ms": 1, "feeds": feeds, "bottle_ml": 0, "wet": 0, "dirty": 0, "marks": [],
                 "feed": {"at_ms": feeds, "kind": "bottle"}}
        return json.dumps({"content": shown, **more})

    def save(self, home, user, entry, seen, feeds):
        """One request with an entry and the content after it."""
        return f"""{signed_in(user)}
            select add_events('{home.log}', array[jsonb_build_object('v', 2, 'id', '{entry}', 'by', caregiver_id, 'at', 1,
                'hlc', '[1,0]'::jsonb, 'type', 'bottle')::text], '{seen}', '{self.content(feeds)}', 1, 0)
                from members where log_id = '{home.log}' and user_id = '{user}'; reset role;"""

    def shown(self, home):
        """Entries in the log, the last feed, and the content's count if it covers the log."""
        return sql(f"""select (select count(*) from events where log_id = s.log_id), last_feed_at_ms,
            case when content_through = (select max(created_at) from events where log_id = s.log_id)
                then content->>'feeds' end from summary s where log_id = '{home.log}'""")

    def test_a_summary_waits_for_a_save_in_flight(self):
        first, second = uuid4(), uuid4()

        def publish(home, fields):
            return f"{signed_in(home.guest)} select put_summary('{home.log}', '{fields}', 9, 0);"

        old = lambda feed: json.dumps({"last_feed_at_ms": feed})
        behind = self.content(1, through=str(first))
        cases = {
            "content that is behind": (True, lambda home: self.save(home, home.owner, second, first, 2), behind, "2|2|2"),
            "times for the log's first entry": (False, lambda home: self.save(home, home.owner, first, first, 2), old(1), "1|2|2"),
            "content an older build just cleared": (True, lambda home: self.entry(home, home.owner)
                + f"{signed_in(home.owner)} select put_summary('{home.log}', '{old(2)}', 2, 0); reset role;", behind, "2|2|"),
        }
        for label, (started, work, fields, expected) in cases.items():
            with self.subTest(label):
                home = self.family()
                if started:
                    sql(self.save(home, home.owner, first, first, 1))
                with self.held(work(home)):
                    late = self.blocked(publish(home, fields))
                self.assertEqual(late.communicate(timeout=10)[1], "")
                self.assertEqual(self.shown(home), expected)

    def test_two_phones_save_at_once(self):
        home, first, one, other = self.family(), uuid4(), uuid4(), uuid4()
        sql(self.save(home, home.owner, first, first, 1))
        with self.held(self.save(home, home.owner, one, first, 2)):
            late = self.blocked(self.save(home, home.guest, other, first, 2))
        self.assertEqual(late.communicate(timeout=10)[1], "")
        self.assertEqual(self.shown(home), "3|2|", "both entries, and no content that misses one")

    def test_log_deletion_survives_calls_in_flight(self):
        calls = {
            "save": ("add_events('{log}', array['{line}'], null, '{{}}', 1, 0)", "events_log_id_fkey"),
            "summary": ("put_summary('{log}', '{{\"last_feed_at_ms\":2}}', 2, 0)", "Active member required"),
            "push token": ("register_push_device('{partner}', '{log}', 'a4', '{caregiver}')", "Active membership required"),
            "timer token": ("register_timer_token('{partner}', '{log}', '{caregiver}', 'a4')", "Active membership required"),
            "timer update": ("update_timer_token('{partner}', '{log}', '{caregiver}', 'a4')", "Active membership required"),
        }
        for label, (call, refusal) in calls.items():
            with self.subTest(label):
                self.delete_log_during(call, refusal)

    def delete_log_during(self, call, refusal):
        home = self.family()
        home.caregiver = sql(f"select caregiver_id from members where user_id = '{home.guest}'")
        home.line = json.dumps({"v": 2, "id": str(uuid4()), "by": home.caregiver, "at": 1, "hlc": [1, 0], "type": "bottle"})
        sql(f"insert into summary(log_id, last_feed_at_ms, hlc_w, hlc_c) values ('{home.log}', 1, 1, 0)")
        # A cascade holds the log before it reaches the rows below it. Stop it there.
        with self.held(f"select from logs where id = '{home.log}' for update;") as deletion:
            late = self.blocked(f"{signed_in(home.guest)} select {call.format(**vars(home))};")
            deletion.stdin.write(f"delete from logs where id = '{home.log}';\nselect 'deleted';\n")
            deletion.stdin.flush()
            self.assertTrue(any(line.startswith("deleted") for line in deletion.stdout), "The deletion failed")
        self.assertIn(refusal, late.communicate(timeout=10)[1])
        self.assertEqual(sql(f"select count(*) from logs where id = '{home.log}'"), "0")

    def test_the_switch_waits_for_what_is_on_its_way(self):
        """Its transaction is taken back. What it would have left behind is looked at inside."""
        home = self.family()
        sql(f"update logs set practice = false where id = '{home.log}'")
        calls = {
            "entry": (self.entry(home, home.guest), "select count(*) from events where log_id = '{log}'", "1"),
            "removal": (f"{signed_in(home.owner)} delete from members where user_id = '{home.guest}'; reset role;",
                        "select count(*) from members where log_id = '{log}' and status = 'pending'", "1"),
            "new log": (f"insert into logs(owner_id) values ('{home.owner}');",
                        "select count(*) from logs where owner_id = '{owner}' and ended_at is not null", "2"),
        }
        for label, (work, look, expected) in calls.items():
            with self.subTest(label):
                with self.held(work):
                    late = self.blocked("begin", file=SWITCH, then=look.format(**vars(home)) + "; rollback;")
                self.assertEqual(late.communicate(timeout=10), (expected + "\n", ""))

    def test_the_switch_and_a_request_never_block_each_other_for_good(self):
        """A request that already holds a table goes first. One that comes later waits for all of the switch."""
        lock, rest = SWITCH.read_text().split("\n\n-- 1. End", 1)
        home = self.family()
        sql(f"""update logs set practice = false where id = '{home.log}';
            insert into auth.identities(user_id, provider_id, provider, identity_data)
                values ('{home.guest}', '{home.guest}', 'apple', '{{}}');""")
        guest = sql(f"select caregiver_id from members where user_id = '{home.guest}'")
        with self.held("select from members limit 1; select from events limit 1;") as request:
            late = self.blocked("begin", file=SWITCH, then="rollback;")
            request.stdin.write(f"select from logs for share; delete from members where user_id = '{home.owner}' and false;"
                                "insert into summary select * from summary where false; select 'through';\n")
            request.stdin.flush()
            self.assertTrue(any(line.startswith("through") for line in request.stdout), "The request didn't get through")
        self.assertEqual(late.communicate(timeout=30)[1], "")
        calls = {
            "entry": self.entry(home, home.guest),
            "code": f"{signed_in(home.owner)} select create_invite('{home.log}', false);",
            "phone": f"{signed_in(home.guest)} select register_push_device('{home.partner}', '{home.log}', 'a4', '{guest}');",
            "return": f"{signed_in(home.guest)} select return_to_log('{home.log}', gen_random_uuid(), false);",
            "removal": f"{signed_in(home.owner)} delete from members where user_id = '{home.guest}';",
        }
        for label, call in calls.items():
            with self.subTest(label):
                with self.held(lock) as switch:
                    late = self.blocked(call)
                    switch.stdin.write(f"-- 1. End{rest}\nrollback; begin;\n")
                self.assertEqual(late.communicate(timeout=10)[1], "")
