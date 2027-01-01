"""What the last build with readable logs asks the server.

Recorded from that build's own requests, as its test SharedLogRequestsTests kept them until #938: the functions and
tables with the names of their arguments. Here they run as the database sees them, without the HTTP part.
"""

import json
import subprocess
from uuid import uuid4

from sessions import PSQL, signed_in, sql


class Phone:
    def __init__(self, name):
        self.name, self.user, self.nonce = name, uuid4(), uuid4()
        self.log = self.caregiver = None
        sql(f"""insert into auth.users(id) values ('{self.user}');
            insert into auth.identities(user_id, provider_id, provider, identity_data)
                values ('{self.user}', '{self.user}', 'apple', jsonb_build_object('sub', '{self.user}'));""")

    def ask(self, query):
        return sql(f"{signed_in(self.user)} {query}")

    def find(self):
        found = self.ask(f"select log_id, join_id from membership_for_caregiver(caregiver_id => '{self.nonce}', practice => false);")
        self.log, self.caregiver = found.split("|")

    def start(self):
        self.ask(f"select create_log(caregiver_id => '{self.nonce}', display_name => '{self.name}', practice => false);")
        self.find()

    def join(self, owner):
        code = owner.ask(f"select create_invite(log_id => '{owner.log}', practice => false)->>'code';")
        self.ask(f"select accept_invite('{code}', '{self.name}', '{self.nonce}', false);")
        self.find()

    def asks(self):
        """Before every pass. Without a membership it stops here."""
        return {
            "membership_for_caregiver": self.ask(
                f"select * from membership_for_caregiver(caregiver_id => '{self.nonce}', practice => false);"),
            "membership_status": self.ask(f"select membership_status(log_id => '{self.log}', practice => false);"),
            "members": self.ask(f"""select caregiver_id from members join logs on logs.id = log_id where caregiver_id = '{self.caregiver}'
                and log_id = '{self.log}' and not logs.practice and status = 'active' and user_id = '{self.user}';"""),
            "newest": self.ask(f"""select id, line, log_id, created_at from events where log_id = '{self.log}'
                order by created_at desc nulls last, id desc nulls last limit 1;"""),
            "birth_details": self.ask(f"select * from birth_details where log_id = '{self.log}';"),
        }

    def entry(self):
        line = json.dumps({"at": 1, "by": self.caregiver, "diaper": "wet", "hlc": [1, 0], "id": str(uuid4()),
                           "type": "diaper", "v": 2})
        return (f"select add_events(log_id => '{self.log}', lines => array['{line}'], seen => null, "
                """fields => '{"last_diaper_at_ms":1}', hlc_w => 1, hlc_c => 0);""")

    def save(self):
        self.ask(self.entry())

    def writes(self):
        """What it would send if it didn't ask first."""
        calls = {
            "add_events": self.entry(),
            "put_summary": f"""select put_summary(log_id => '{self.log}', fields => '{{"last_diaper_at_ms":1}}', hlc_w => 1, hlc_c => 1);""",
            "put_birth_details": f"select put_birth_details('{self.log}', '{{}}');",
            "create_log": f"select create_log(caregiver_id => '{uuid4()}', display_name => '{self.name}', practice => false);",
            "log_roster": f"select log_roster(log_id => '{self.log}', practice => false);",
            "accept_invite": f"select accept_invite('{'A' * 32}', '{self.name}', '{uuid4()}', false);",
        }
        return {name: subprocess.run(PSQL, input=f"{signed_in(self.user)} {call}", text=True, capture_output=True,
                                     timeout=15).stderr for name, call in calls.items()}
