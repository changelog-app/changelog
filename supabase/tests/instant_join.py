"""Upgrade, two-session tests and kept_data.py on local Supabase that starts at 20261219030000. Arguments: how to upgrade.

supabase status -o json | python3 supabase/tests/instant_join.py supabase migration up
"""

import sys
import unittest

import encrypted_races
import kept_data
import readable_races
from sessions import connect

if __name__ == "__main__":
    connect()
    # Readable logs first: they are there before the upgrade, and their setup runs it.
    readable_races.UPGRADE = sys.argv[1:]
    tests = unittest.TestSuite(map(unittest.defaultTestLoader.loadTestsFromModule, (readable_races, encrypted_races)))
    if not unittest.TextTestRunner().run(tests).wasSuccessful():
        sys.exit(1)
    kept_data.run(sys.argv[1:2])
