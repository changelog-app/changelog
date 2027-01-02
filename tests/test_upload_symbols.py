"""scripts/upload-symbols.sh: only with a token, quiet about the organization, honest about a failure."""

import gzip
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
ORG = "synthetic-organization"
TOKEN = "sntrys_synthetic"
CURL = """#!/bin/bash
echo curl >> "$CALLS"
while [[ "$1" != -o ]]; do shift; done
cp "$TOOL" "$2"
"""
SHASUM = """#!/bin/sh
cat > "$CALLS.sum"
exit "${SUM_EXIT:-0}"
"""
TOOL = """#!/bin/sh
echo "sentry $*" >> "$CALLS"
echo "Uploading to $SENTRY_ORG with $SENTRY_AUTH_TOKEN"
exit "${TOOL_EXIT:-0}"
"""


class UploadSymbolsTests(unittest.TestCase):
    def run_script(self, symbols=True, **extra):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "bin").mkdir()
            for name, body in (("curl", CURL), ("shasum", SHASUM)):
                (root / "bin" / name).write_text(body)
                (root / "bin" / name).chmod(0o755)
            (root / "tool.gz").write_bytes(gzip.compress(TOOL.encode()))
            if symbols:
                (root / "symbols/Changelog.app.dSYM").mkdir(parents=True)
            env = os.environ | {
                "PATH": f"{root / 'bin'}:{os.environ['PATH']}", "RUNNER_TEMP": directory, "CALLS": str(root / "calls"),
                "TOOL": str(root / "tool.gz"), "SENTRY_AUTH_TOKEN": TOKEN, "SENTRY_ORG": ORG,
            } | extra
            result = subprocess.run(["bash", str(ROOT / "scripts/upload-symbols.sh")], env=env, capture_output=True, text=True)
            output = result.stdout + result.stderr
            self.assertNotIn(ORG, output)
            self.assertNotIn(TOKEN, output)
            calls = (root / "calls").read_text().splitlines() if (root / "calls").exists() else []
            self.assertFalse(set(os.listdir(root)) & {"sentry", "sentry.gz", "symbols.log"})
            return result.returncode, output, calls

    def test_uploads_the_symbols_of_this_build(self):
        status, output, calls = self.run_script()
        self.assertEqual(status, 0, output)
        self.assertEqual(calls[0], "curl")
        self.assertRegex(calls[1], r"^sentry debug-file upload \S+/symbols --type dsym --no-wait$")

    def test_without_a_token_nothing_is_fetched(self):
        for name in ("SENTRY_AUTH_TOKEN", "SENTRY_ORG"):
            with self.subTest(name=name):
                status, _, calls = self.run_script(**{name: ""})
                self.assertEqual((status, calls), (0, []))

    def test_an_unexpected_tool_never_runs(self):
        status, _, calls = self.run_script(SUM_EXIT="1")
        self.assertNotEqual(status, 0)
        self.assertEqual(calls, ["curl"])

    def test_a_failure_says_so(self):
        status, output, _ = self.run_script(TOOL_EXIT="4")
        self.assertNotEqual(status, 0)
        self.assertIn("exit 4", output)
        status, output, calls = self.run_script(symbols=False)
        self.assertNotEqual(status, 0)
        self.assertEqual(calls, [])


if __name__ == "__main__":
    unittest.main()
