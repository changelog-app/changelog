"""psql sessions on local Supabase, for tests with two at once."""

from contextlib import contextmanager
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from urllib.parse import unquote, urlsplit
from uuid import uuid4

PSQL = ["psql", "-XqAt", "-v", "ON_ERROR_STOP=1", "-v", "VERBOSITY=verbose"]
SWITCH = Path(__file__).parents[1] / "migrations" / "20270103000000_encrypted_switch.sql"


def sql(query):
    return subprocess.check_output(PSQL, input=query, text=True, timeout=15).strip()


def connect():
    """Point psql at the local stack whose `supabase status -o json` is on stdin."""
    db = urlsplit(json.load(sys.stdin)["DB_URL"])
    if db.hostname not in {"127.0.0.1", "localhost", "::1"}:
        sys.exit("Expected local Supabase")
    os.environ.update(PGHOST=db.hostname, PGPORT=str(db.port), PGUSER=db.username,
                      PGPASSWORD=unquote(db.password), PGDATABASE=db.path.lstrip("/"))


def signed_in(user):
    return f"""set role authenticated;
        set request.jwt.claims = '{{"sub":"{user}","role":"authenticated"}}';"""


@contextmanager
def without_the_switch():
    """`migration up` has no target. So its file isn't there yet, as it wasn't on the server."""
    with tempfile.TemporaryDirectory() as aside:
        kept = Path(aside, SWITCH.name)
        shutil.move(SWITCH, kept)
        try:
            yield
        finally:
            shutil.move(kept, SWITCH)


class Sessions(unittest.TestCase):
    @contextmanager
    def held(self, work):
        """Another session did `work` and hasn't committed yet. `said`: what it answered."""
        with subprocess.Popen(PSQL, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as session:
            session.stdin.write(f"begin; {work}\nselect 'held';\n")
            session.stdin.flush()
            said = []
            for line in session.stdout:
                if line.startswith("held"):
                    break
                said.append(line.strip())
            else:
                self.fail("work failed")
            session.said = "\n".join(said)
            try:
                yield session
            finally:
                session.communicate("commit;\n", timeout=10)
        self.assertEqual(session.returncode, 0)

    def blocked(self, query, file=None, then=""):
        """Starts a call and returns once it waits for the session held open."""
        name = uuid4()
        steps = ["-c", f"set application_name = '{name}'; {query}", *(["-f", str(file), "-c", then] if file else [])]
        late = subprocess.Popen(PSQL + steps, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        deadline = time.monotonic() + 10
        while sql(f"select count(*) from pg_stat_activity where application_name = '{name}' "
                  "and cardinality(pg_blocking_pids(pid)) > 0") != "1":
            self.assertLess(time.monotonic(), deadline, "The call did not wait")
            time.sleep(0.05)
        return late
