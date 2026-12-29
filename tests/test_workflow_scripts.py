from pathlib import Path
import re
import subprocess
import sys
import unittest

ROOT = Path(__file__).parents[1]
CALL = re.compile(r"python3?((?: -\w+)*) \S*?(scripts/[\w./-]+\.py)\b")
# Python puts a script's own folder on sys.path, and no folder under `-I`. The run name is never `__main__`: load only.
LOAD = """import os, runpy, sys
if not sys.flags.isolated:
    sys.path[0] = os.path.dirname(sys.argv[1])
runpy.run_path(sys.argv[1])"""


class WorkflowScriptTests(unittest.TestCase):
    def test_every_script_a_workflow_runs_by_path_loads_as_called(self):
        # #838 (2026-12-29): tests import canary.py from its package; the planner runs it by path. Its relative import
        # failed every retry.
        callers = [*ROOT.glob(".github/workflows/*.yml"), *ROOT.glob("scripts/**/*.sh")]
        calls = {(tuple(flags.split()), script) for path in callers for flags, script in CALL.findall(path.read_text())}
        self.assertIn((("-I",), "scripts/factory/canary.py"), calls)
        for flags, script in sorted(calls):
            with self.subTest(script=script, flags=flags):
                loaded = subprocess.run([sys.executable, *flags, "-c", LOAD, script], cwd=ROOT, stdin=subprocess.DEVNULL,
                                        capture_output=True, text=True, timeout=60)
                self.assertEqual(loaded.returncode, 0, loaded.stderr)


if __name__ == "__main__":
    unittest.main()
