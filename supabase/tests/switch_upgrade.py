"""The switch to encrypted logs on a database where people share readable ones.

instant_join.py runs this in CI, between the upgrade before the switch and the one that brings it.
"""

from contextlib import contextmanager
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from old_build import Phone
from sessions import PSQL, SWITCH, Sessions, signed_in, sql

UPGRADE = []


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


class SwitchUpgrade(Sessions):
    def test_the_switch(self):
        """Every row, right and answer, in a transaction that is taken back. Then for real."""
        checks = Path(__file__).parent / "switch_upgrade.psql"
        said = subprocess.run([*PSQL, "-f", str(checks)], capture_output=True, text=True, timeout=60)
        self.assertEqual(said.returncode, 0, said.stderr)
        wrong = [line for line in said.stdout.splitlines() if line.startswith(("not ok", "# "))]
        self.assertEqual(wrong, [])
        self.assertIn("ok 1 ", said.stdout)

        owner, guest = Phone("Robin"), Phone("Sage")
        self.addCleanup(sql, f"delete from auth.users where id in ('{owner.user}', '{guest.user}')")
        owner.start()
        guest.join(owner)
        owner.save()
        rows = "select count(*), sum(octet_length(line)) from events"
        before = sql(rows)
        self.assertEqual(owner.asks()["membership_status"], "active")

        subprocess.run(UPGRADE, check=True, timeout=120)
        self.assertEqual(sql("select to_regprocedure('membership_private.closed()') is null"), "f")

        # An old build sends its recorded requests: no log, no membership, and nothing it could send an entry to.
        for phone in (owner, guest):
            self.assertEqual(phone.asks(), {"membership_for_caregiver": "", "membership_status": "removed",
                                            "members": "", "newest": "", "birth_details": ""})
            for name, refused in phone.writes().items():
                with self.subTest(name):
                    self.assertIn("42501", refused)
        self.assertEqual(sql(rows), before)

        # A new build asks the new functions, which are open now.
        self.assertEqual(sql(f"{signed_in(owner.user)} select my_logs();"), "[]")


if __name__ == "__main__":
    unittest.main()
