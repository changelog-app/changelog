"""What the last build with readable logs asks the server, and what it hears once the switch ran.

Its own requests, with the names of their arguments: as its test SharedLogRequestsTests recorded them until #938, and the
ones for its phones, widgets and the log list. Here they run as the database sees them, without the HTTP part.

That build's own code (ca4a0bb2) ran once against the answers below, 2026-12-31: a pass or a push asks `membership_status`,
ends sharing and keeps every entry. No request held an entry or a birth date, and a new code sent none at all.
"""

import json
import subprocess
from uuid import uuid4

from sessions import PSQL, signed_in, sql

FIELDS = """'{"last_diaper_at_ms":1}'"""


class Phone:
    def __init__(self, name, account=None):
        """`account`: another phone of the same one."""
        self.name, self.nonce, self.device, self.widget_key = name, uuid4(), uuid4(), uuid4()
        self.user = account.user if account else uuid4()
        self.log = self.caregiver = None
        if not account:
            sql(f"""insert into auth.users(id) values ('{self.user}');
                insert into auth.identities(user_id, provider_id, provider, identity_data)
                    values ('{self.user}', '{self.user}', 'apple', jsonb_build_object('sub', '{self.user}'));""")

    def ask(self, query):
        return sql(f"{signed_in(self.user)} {query};")

    def hears(self, query):
        return tries(f"{signed_in(self.user)} {query};")

    def found(self):
        self.log, self.caregiver = self.ask(self.questions()["membership_for_caregiver"]).split("|")
        self.ask(self.changes()["register_push_device"])
        self.ask(self.changes()["register_widget_key"])
        return self

    def start(self):
        self.ask(self.changes()["create_log"])
        return self.found()

    def code(self):
        return json.loads(self.ask(self.changes()["create_invite"]))["code"]

    def join(self, code):
        self.ask(f"""select accept_invite(code => '{code}', display_name => '{self.name}', caregiver_id => '{self.nonce}',
            practice => false)""")
        return self.found()

    def come_back(self, log):
        self.log = log
        self.ask(self.changes()["return_to_log"])
        return self.found()

    def line(self):
        return json.dumps({"at": 1, "by": str(self.caregiver), "diaper": "wet", "hlc": [1, 0], "id": str(uuid4()),
                           "type": "diaper", "v": 2})

    def questions(self):
        """Before every pass, also one a push started. Without a membership the pass ends here."""
        log, scope = f"log_id = '{self.log}'", f"log_id => '{self.log}', practice => false"
        events = "select id, line, log_id, created_at from events where"
        return {
            "membership_for_caregiver":
                f"select * from membership_for_caregiver(caregiver_id => '{self.nonce}', practice => false)",
            "membership_status": f"select membership_status({scope})",
            "account_logs": "select account_logs(practice => false)->'logs'",
            "members": f"""select caregiver_id from members join logs on logs.id = log_id where {log} and not logs.practice
                and caregiver_id = '{self.caregiver}' and status = 'active' and user_id = '{self.user}'""",
            "newest": f"{events} {log} order by created_at desc nulls last, id desc nulls last limit 1",
            "page": f"{events} {log} and created_at <= now() order by created_at, id limit 500",
            "birth_details": f"select * from birth_details where {log}",
            "ended logs": f"""select id, practice, ended_at from logs
                where owner_id = '{self.user}' and (ended_at is not null or practice)""",
        }

    def changes(self):
        """What it could still send: by itself if it didn't ask first, or because someone taps."""
        log, scope = f"log_id => '{self.log}'", f"log_id => '{self.log}', practice => false"
        phone = f"id = '{self.device}' and user_id = '{self.user}' and log_id = '{self.log}'"
        change = json.dumps({"sex": {"id": str(uuid4()), "value": "female", "wall": 1, "counter": 0, "seen": []}})
        return {
            "add_events": f"""select add_events({log}, lines => array['{self.line()}'], seen => null, fields => {FIELDS},
                hlc_w => 1, hlc_c => 0)""",
            "events": f"""insert into events(log_id, line) values ('{self.log}', '{self.line()}')
                on conflict (log_id, id) do nothing""",
            "put_summary": f"select put_summary({log}, fields => {FIELDS}, hlc_w => 9, hlc_c => 1)",
            "put_birth_details": f"select put_birth_details({log}, changes => '{change}')",
            "create_log": f"""select create_log(caregiver_id => '{self.nonce}', display_name => '{self.name}',
                practice => false)""",
            "create_invite": f"select create_invite({scope})",
            "return_to_log": f"select return_to_log({scope}, device_nonce => '{self.nonce}')",
            "log_roster": f"select log_roster({scope})",
            "members_on_several_devices": f"select members_on_several_devices({scope})",
            "register_push_device": f"select register_push_device('{self.device}', '{self.log}', 'aa', '{self.caregiver}')",
            "register_widget_key": f"select register_widget_key('{self.device}', sha256('{self.widget_key}'))",
            "widget token": f"update devices set widget_token = 'bb' where {phone} returning id",
            "end_sharing": f"select end_sharing({scope})",
            "leave or remove": f"""delete from members where log_id = '{self.log}' and role = 'member' and status = 'active'
                returning user_id, display_name, caregiver_id""",
            "delete log": f"delete from logs where id = '{self.log}' and owner_id = '{self.user}' returning id",
        }

    def scans(self, code):
        name = f"display_name => '{self.name}', caregiver_id => '{uuid4()}', practice => false"
        return {"invite_member_name": f"select invite_member_name(code => '{code}', practice => false)",
                "accept_invite": f"select accept_invite(code => '{code}', {name})"}


def answer(done):
    """What a request said, or the code of its refusal."""
    return done.stderr.split(":")[1].strip() if done.returncode else done.stdout.strip()


def tries(query):
    return answer(subprocess.run(PSQL, input=query, text=True, capture_output=True, timeout=15))


# It says "Sharing ended. Entries stay on this iPhone." because of "removed".
NOTHING = {"membership_for_caregiver": "", "membership_status": "removed", "account_logs": "[]", "members": "",
           "newest": "", "page": "", "birth_details": "", "ended logs": ""}
# After create_log: "Couldn't set up sharing. Your entries are safe on this iPhone."
REFUSED = {"add_events": "42501", "events": "42501", "put_summary": "42501", "put_birth_details": "42501",
           "create_log": "42501", "create_invite": "22023", "return_to_log": "22023", "log_roster": "42501",
           "members_on_several_devices": "42501", "register_push_device": "42501", "register_widget_key": "42501",
           "widget token": "42501", "end_sharing": "42501", "leave or remove": "", "delete log": ""}
# "Couldn't check sharing. Try refreshing."
NO_ENTRY = {"invite_member_name": "42501", "accept_invite": "42501"}
# Already running when the switch came, these answer as of their start: who is in the log, no entry. Or they touch this
# phone's own row, which nothing reads anymore.
AS_BEFORE = ("membership_for_caregiver", "membership_status", "account_logs", "log_roster",
             "members_on_several_devices", "register_widget_key", "widget token")
