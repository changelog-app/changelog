import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from scripts import supabase_redact
from tests.test_assignment_isolation import WORKFLOWS, load_workflow

ENV = {"SUPABASE_ACCESS_TOKEN": "sbp_fcsynthetictoken0000", "SUPABASE_DB_PASSWORD": "p@ss/w0rd synthetic",
       "SUPABASE_PROJECT_ID": "abcdefghijklmnopqrst"}


class SupabaseRedactTests(unittest.TestCase):
    def test_deploy_step_is_quiet_on_success_and_prints_a_redacted_tail_on_failure(self):
        steps = load_workflow(WORKFLOWS / "supabase-deploy.yml")["jobs"]["deploy"]["steps"]
        run = next(step for step in steps if step.get("name") == "Apply migrations and deploy functions")["run"]
        leak = ("connect postgresql://postgres.abcdefghijklmnopqrst:p%40ss%2Fw0rd%20synthetic@db.example:5432 "
                "token sbp_fcsynthetictoken0000 key sb_secret_otherkey123 jwt eyJhbGciOiJI.eyJyb2xl.c2ln")
        for fail, code in [("never", 0), ("db", 1)]:
            with self.subTest(fail=fail), tempfile.TemporaryDirectory() as temp:
                cli = Path(temp, "supabase-cli", "supabase")
                cli.parent.mkdir()
                cli.write_text(f'#!/bin/sh\necho "$1 ok"\necho "{leak}" >&2\n[ "$1" != {fail} ]\n')
                cli.chmod(0o755)
                result = subprocess.run(["bash", "-e", "-c", run], cwd=WORKFLOWS.parent.parent, capture_output=True,
                                        text=True, env=os.environ | ENV | {"RUNNER_TEMP": temp})
                self.assertEqual(result.returncode, code)
                self.assertEqual(result.stdout.splitlines()[:2], ["::add-mask::abcdefghijklmnopqrst",
                                                                "::add-mask::p%40ss%2Fw0rd%20synthetic"])
                shown = "\n".join(line for line in result.stdout.splitlines() if not line.startswith("::add-mask::"))
                for secret in [*ENV.values(), "p%40ss%2Fw0rd%20synthetic", "sb_secret_otherkey123", "eyJhbGciOiJI"]:
                    self.assertNotIn(secret, shown)
                self.assertFalse(Path(temp, "supabase-cli.log").exists())
                if code:
                    self.assertNotIn("link ok", shown)
                    self.assertIn("::error::Applying migrations failed.", shown)
                    self.assertIn("connect postgresql://***@db.example:5432 token *** key *** jwt ***", shown)
                    self.assertNotIn("Deploying functions", shown)
                else:
                    self.assertEqual(shown.splitlines(), ["Linking project", "Applying migrations",
                                                          "Deploying functions"])

    def test_failed_migration_shows_only_code_and_statement(self):
        failed = """Applying migration 20270101000000_later.sql...
NOTICE (00000): synthetic notice
ERROR: synthetic message (SQLSTATE 23514)
Synthetic detail
At statement: 3
select 'synthetic statement'
"""
        for text, expected in ((failed, "SQLSTATE 23514, statement 3\n"),
                               (failed.split("ERROR")[0] + "connection lost\n", "SQLSTATE unknown, statement unknown\n"),
                               ("".join(f"line {n}\n" for n in range(30)), "".join(f"line {n}\n" for n in range(10, 30)))):
            with self.subTest(expected=expected):
                shown = subprocess.run([sys.executable, "-I", supabase_redact.__file__, "--failed-step"], input=text,
                                       capture_output=True, text=True, check=True, env=os.environ | ENV)
                self.assertEqual(shown.stdout, expected)

    def test_mask_covers_raw_and_url_encoded_values(self):
        self.assertIn("p%40ss%2Fw0rd%20synthetic", supabase_redact.values(ENV))
        self.assertEqual(supabase_redact.redact("ok db.abcdefghijklmnopqrst.supabase.co\n",
                                                supabase_redact.values(ENV)), "ok db.***.supabase.co\n")


if __name__ == "__main__":
    unittest.main()
