"""Upgrades, two-session tests and kept_data.py on local Supabase that starts at 20261219030000. Arguments: how to upgrade.

supabase status -o json | python3 supabase/tests/instant_join.py supabase migration up
"""

import sys
import unittest

import encrypted_races
import kept_data
import readable_races
import switch_upgrade
from sessions import connect


def run(*modules):
    tests = unittest.TestSuite(map(unittest.defaultTestLoader.loadTestsFromModule, modules))
    if not unittest.TextTestRunner().run(tests).wasSuccessful():
        sys.exit(1)


if __name__ == "__main__":
    connect()
    # Readable logs first: they are there before the upgrade, and their setup runs it. Without the switch, they still work.
    readable_races.UPGRADE = switch_upgrade.UPGRADE = sys.argv[1:]
    with switch_upgrade.without_the_switch():
        run(readable_races)
    run(switch_upgrade)
    run(encrypted_races)
    kept_data.run(sys.argv[1:2])
