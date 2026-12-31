"""Two sessions at once on an encrypted log, as signed-in clients."""

import json
import re
from types import SimpleNamespace
from uuid import uuid4

from sessions import SWITCH, Sessions, signed_in, sql

# The rights the switch gives. Nobody has them before, so these tests take them back.
RIGHTS = re.findall(r"^grant [^;]+;", SWITCH.read_text(), re.MULTILINE)


def box(size):
    return f"decode('01' || repeat('ab', {size - 1}), 'hex')"


class EncryptedRaces(Sessions):
    @classmethod
    def setUpClass(cls):
        for right in RIGHTS:
            taken = re.sub(r"^grant", "revoke", re.sub(r" to (\w+);$", r" from \1;", right))
            cls.addClassCleanup(sql, taken)
            sql(right)

    def family(self, *more):
        """Owner and guest in one log. `more` accounts aren't in it."""
        home = SimpleNamespace(**{name: uuid4() for name in ("owner", "guest", "log", "phone", *more)})
        people = [getattr(home, name) for name in ("owner", "guest", *more)]
        users = ", ".join(f"('{person}'::uuid)" for person in people)
        self.addCleanup(sql, f"delete from auth.users where id in (select * from (values {users}) u)")
        sql(f"""insert into auth.users(id) values {users};
            insert into auth.identities(user_id, provider_id, provider, identity_data)
                select id, id::text, 'apple', jsonb_build_object('sub', id) from (values {users}) u(id);""")
        sql(self.call(home.owner, self.start(home.log)))
        self.assertEqual(self.ask(home.guest, self.join(self.code(home)))["log_id"], str(home.log))
        return home

    def call(self, user, function):
        return f"{signed_in(user)} select {function}; reset role;"

    def ask(self, user, function):
        """Fails if it waits for anyone."""
        return json.loads(sql(f"set lock_timeout = '20ms'; {self.call(user, function)}"))

    def said(self, late):
        """What a call that had to wait answered in the end."""
        answer, error = late.communicate(timeout=10)
        return json.loads(answer) if not error else error.splitlines()[0]

    def ended(self, late, refusal=None):
        """A call that had to wait was refused with this, or went through."""
        error = late.communicate(timeout=10)[1]
        if refusal:
            self.assertIn(refusal, error)
        else:
            self.assertEqual((late.returncode, error), (0, ""))

    def code(self, home):
        return self.ask(home.owner, f"create_invite('{home.log}', false)")["code"]

    def start(self, log, nonce=None):
        return f"start_log('{log}', sha256('key'), {box(285)}, '{nonce or uuid4()}')"

    def join(self, code, nonce=None):
        return f"join_log('{code}', {box(285)}, '{nonce or uuid4()}')"

    def add(self, home, upload, seen=None, widget=True):
        seen = f"'{seen}'" if seen else "null"
        return f"add_upload('{home.log}', '{upload}', {box(2077)}, {seen}, {box(8221) if widget else 'null'})"

    def offer(self, home, through):
        return f"put_widget_box('{home.log}', '{through}', {box(8221)})"

    def remove(self, home):
        return f"{signed_in(home.owner)} delete from members where log_id = '{home.log}' and user_id = '{home.guest}'; reset role;"

    def uploads(self, home):
        return sql(f"select id from uploads where log_id = '{home.log}' order by created_at").split()

    def covered(self, home):
        return sql(f"select through from widget_boxes where log_id = '{home.log}'")

    def caregivers(self, account):
        """The ID the account keeps, then the one in each of its logs."""
        return sql(f"""select caregiver_id from membership_private.caregivers where user_id = '{account}';
            select caregiver_id from members where user_id = '{account}'""").split()

    def test_two_phones_of_one_account_save_at_once(self):
        """The order they were stored in, and no widget box that misses one."""
        home, first, one, other = self.family(), uuid4(), uuid4(), uuid4()
        self.ask(home.owner, self.add(home, first))
        with self.held(self.call(home.owner, self.add(home, one, first))) as session:
            late = self.blocked(self.call(home.owner, self.add(home, other, first)))
        self.assertEqual(json.loads(session.said)["widget_box"], "taken")
        self.assertEqual(self.said(late), {"log_id": str(home.log), "id": str(other), "upload": "stored", "widget_box": "not_taken"})
        self.assertEqual(self.uploads(home), [str(first), str(one), str(other)])
        self.assertEqual(self.covered(home), str(one))
        self.assertEqual(self.ask(home.owner, self.offer(home, other))["widget_box"], "taken")

    def test_the_same_upload_twice_at_once(self):
        home, upload = self.family(), uuid4()
        with self.held(self.call(home.owner, self.add(home, upload))):
            late = self.blocked(self.call(home.owner, self.add(home, upload)))
        self.assertEqual(self.said(late)["upload"], "there")
        self.assertEqual(self.uploads(home), [str(upload)])

    def test_logs_do_not_wait_for_each_other(self):
        home, other = self.family(), self.family()
        with self.held(self.call(home.owner, self.add(home, uuid4()))):
            self.assertEqual(self.ask(other.owner, self.add(other, uuid4()))["upload"], "stored")

    def test_a_widget_box_and_an_upload_at_once(self):
        home, first, second, third = self.family(), uuid4(), uuid4(), uuid4()
        self.ask(home.owner, self.add(home, first, widget=False))
        with self.held(self.call(home.guest, self.add(home, second, first, widget=False))):
            late = self.blocked(self.call(home.owner, self.offer(home, first)))
        self.assertEqual(self.said(late)["widget_box"], "behind")
        with self.held(self.call(home.owner, self.offer(home, second))):
            late = self.blocked(self.call(home.guest, self.add(home, third, first)))
        self.assertEqual(self.said(late)["widget_box"], "not_taken")
        self.assertEqual(self.covered(home), str(second))

    def test_two_widget_boxes_at_once(self):
        home, upload = self.family(), uuid4()
        self.ask(home.owner, self.add(home, upload, widget=False))
        with self.held(self.call(home.owner, self.offer(home, upload))):
            late = self.blocked(self.call(home.guest, self.offer(home, upload)))
        self.assertEqual(self.said(late)["widget_box"], "covered")

    def test_removal_and_upload(self):
        """Whichever comes first. After a removal nothing of theirs is stored."""
        for call in ("add", "offer"):
            home, first, upload = self.family(), uuid4(), uuid4()
            self.ask(home.owner, self.add(home, first, widget=False))
            work = self.call(home.guest, getattr(self, call)(home, upload if call == "add" else first))
            with self.subTest(call, first="removal"):
                with self.held(self.remove(home)):
                    late = self.blocked(work)
                    self.assertEqual(self.ask(home.owner, self.add(home, uuid4()))["upload"], "stored", "others don't wait")
                self.assertIn("42501: Active membership required", self.said(late))
                self.assertNotIn(str(upload), self.uploads(home))
            self.ask(home.guest, self.join(self.code(home)))
            with self.subTest(call, first=call):
                work = self.call(home.guest, getattr(self, call)(home, upload if call == "add" else self.uploads(home)[-1]))
                with self.held(work):
                    late = self.blocked(self.remove(home))
                self.ended(late)
                self.assertEqual(self.ask(home.guest, f"log_status('{home.log}')")["status"], "removed")

    def test_deletion_and_anything_else(self):
        """Whichever comes first, nothing of the log is left."""
        calls = {
            "upload": (lambda home: self.add(home, uuid4()), "42501: Active membership required"),
            "widget box": (lambda home: self.offer(home, home.first), "42501: Active membership required"),
            "join": (lambda home: self.join(home.code), "22023: Invalid invite"),
        }
        for label, (function, refusal) in calls.items():
            for first in ("deletion", label):
                with self.subTest(label, first=first):
                    home = self.family()
                    home.first, home.code = uuid4(), self.code(home)
                    self.ask(home.owner, self.add(home, home.first, widget=False))
                    work, deletion = self.call(home.guest, function(home)), f"""{signed_in(home.owner)}
                        delete from logs where id = '{home.log}'; reset role;"""
                    with self.held(deletion if first == "deletion" else work):
                        late = self.blocked(work if first == "deletion" else deletion)
                    self.ended(late, refusal if first == "deletion" else None)
                    self.assertEqual(sql(f"""select count(*) from logs where id = '{home.log}';
                        select count(*) from members where log_id = '{home.log}'; select count(*) from uploads where log_id = '{home.log}';
                        select count(*) from widget_boxes where log_id = '{home.log}'"""), "0\n0\n0\n0")

    def test_an_upload_never_waits_for_a_phone_that_registers(self):
        home = self.family()
        own = sql(f"select caregiver_id from members where log_id = '{home.log}' and user_id = '{home.owner}'")
        with self.held(self.call(home.owner, f"register_push_device('{home.phone}', '{home.log}', 'aa', '{own}')")):
            for person in (home.owner, home.guest):
                self.assertEqual(self.ask(person, self.add(home, uuid4()))["upload"], "stored")

    def test_one_code_for_two(self):
        home = self.family("third", "fourth")
        code = self.code(home)
        with self.held(self.call(home.third, self.join(code))):
            late = self.blocked(self.call(home.fourth, self.join(code)))
        self.assertIn("22023: Invalid invite", self.said(late))
        self.assertEqual(self.ask(home.fourth, f"log_status('{home.log}')")["status"], "removed")
        self.assertEqual(self.caregivers(home.fourth), [])

    def test_one_account_starts_and_joins_at_once(self):
        """Neither has an ID yet. Both logs get the same one."""
        home, own = self.family("third"), uuid4()
        with self.held(self.call(home.third, self.start(own))):
            late = self.blocked(self.call(home.third, self.join(self.code(home))))
        self.assertEqual(self.said(late)["log_id"], str(home.log))
        ids = self.caregivers(home.third)
        self.assertEqual((len(ids), len(set(ids))), (3, 1))

    def test_two_phones_come_back_at_once(self):
        """Removed and invited again: one new ID, not one per phone."""
        home = self.family()
        before = self.caregivers(home.guest)
        sql(self.remove(home))
        codes = [self.code(home), self.code(home)]
        with self.held(self.call(home.guest, self.join(codes[0]))):
            late = self.blocked(self.call(home.guest, self.join(codes[1])))
        kept, member = self.caregivers(home.guest)
        self.assertEqual(self.said(late)["caregiver_id"], member)
        self.assertEqual(kept, member)
        self.assertNotIn(kept, before)

    def test_a_member_scans_a_code_while_being_removed(self):
        """The removal also ends open codes. Neither blocks the other for good."""
        for first in ("removal", "join"):
            with self.subTest(first=first):
                home = self.family()
                scan = self.call(home.guest, self.join(self.code(home)))
                with self.held(self.remove(home) if first == "removal" else scan):
                    late = self.blocked(scan if first == "removal" else self.remove(home))
                self.ended(late, "22023: Invalid invite" if first == "removal" else None)
                self.assertEqual(self.ask(home.guest, f"log_status('{home.log}')")["status"], "removed")

    def test_the_same_start_twice_at_once(self):
        home, log, nonce = self.family("third"), uuid4(), uuid4()
        with self.held(self.call(home.third, self.start(log, nonce))) as session:
            late = self.blocked(self.call(home.third, self.start(log, nonce)))
        self.assertEqual(self.said(late), json.loads(session.said))
