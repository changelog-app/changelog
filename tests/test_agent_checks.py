import os
from pathlib import Path
import secrets
import shutil
import string
import subprocess
import tempfile
import unittest

from tests.test_assignment_isolation import load_workflow


ROOT = Path(__file__).resolve().parents[1]


class AgentChecksTests(unittest.TestCase):
    def test_missing_origin_main_requests_explicit_range(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            subprocess.run(["git", "init", "--quiet", root], check=True)
            (root / "scripts").mkdir()
            check = root / "scripts/check.sh"
            shutil.copy(ROOT / "scripts/check.sh", check)
            result = subprocess.run(["bash", check], cwd=root, capture_output=True, text=True)
            self.assertEqual(result.returncode, 2)
            self.assertIn("scripts/check.sh BASE HEAD", result.stderr)

    @unittest.skipUnless(shutil.which("gitleaks"), "gitleaks not installed")
    def test_ci_secret_scan_covers_tested_history_not_other_branches(self):
        # #338: a flagged fixture on one PR branch failed ci-core on every PR and merge group.
        step = next(s["run"] for s in load_workflow(ROOT / ".github/workflows/ci.yml")["jobs"]["ci-core"]["steps"]
                    if s.get("name") == "Scan secrets and workflows")
        scan = next(line.strip() for line in step.splitlines() if line.strip().startswith("gitleaks git"))
        with tempfile.TemporaryDirectory() as directory:
            def git(*args):
                subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@users.noreply.github.com", *args],
                               cwd=directory, check=True, capture_output=True)
            git("init", "--quiet", "-b", "main")
            Path(directory, "app.py").write_text("VALUE = 1\n")
            git("add", "."), git("commit", "--quiet", "-m", "clean")
            git("checkout", "--quiet", "-b", "other")
            # Pattern rule, not entropy: a random hex `api_key` missed gitleaks 9 of 120 times (merge group
            # 49921739209). Built at runtime, so the repository holds no token literal.
            token = "ghp_" + "".join(secrets.choice(string.ascii_letters + string.digits) for _ in range(36))
            Path(directory, "app.py").write_text(f'token = "{token}"\n')
            git("commit", "--quiet", "-am", "flagged")
            def scanned(ref):
                git("checkout", "--quiet", ref)
                return subprocess.run(["bash", "-c", scan], cwd=directory, capture_output=True).returncode
            self.assertEqual(scanned("main"), 0)
            self.assertNotEqual(scanned("other"), 0)

    def run_checks(self, failure=""):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "scripts").mkdir()
            workflows = root / ".github/workflows"
            workflows.mkdir(parents=True)
            shutil.copy(ROOT / "scripts/check.sh", root / "scripts/check.sh")
            lock = workflows / "factory-planner.lock.yml"
            lock.write_text("original\n")
            (workflows / "ci.yml").write_text("name: CI\n")
            tools = root / "bin"
            tools.mkdir()
            mock = tools / "mock"
            mock.write_text(
                "#!/bin/bash\n"
                "name=${0##*/}\n"
                "echo \"$name $*\" >> \"$LOG\"\n"
                "if [[ \"$FAILURE\" == \"$name\" ]]; then exit 1; fi\n"
                "case \"$name\" in\n"
                "  swiftc) echo '{\"paths\":{\"runtimeLibraryPaths\":[\"/usr/lib/swift/linux\"]}}' ;;\n"
                "  gh-aw) if [[ \"$FAILURE\" == drift ]]; then echo changed > .github/workflows/factory-planner.lock.yml; fi ;;\n"
                "  swiftlint) if [[ \"$*\" == *BoundaryCanary.swift* ]]; then echo core_framework_boundary; exit 1; fi ;;\n"
                "esac\n"
            )
            mock.chmod(0o755)
            (root / "scripts/check-migrations.sh").symlink_to(mock)
            for name in ("swiftc", "gitleaks", "actionlint", "zizmor", "gh-aw", "swift", "python3", "ruby", "swiftlint", "deno"):
                (tools / name).symlink_to(mock)
            env = os.environ | {"PATH": f"{tools}:{os.environ['PATH']}", "LOG": str(root / "log"),
                                "FAILURE": failure}
            result = subprocess.run(["bash", "scripts/check.sh", "base", "head"], cwd=root, env=env, capture_output=True, text=True)
            return result.returncode, (root / "log").read_text(), lock.read_text()

    def test_runs_required_checks(self):
        status, log, lock = self.run_checks()
        self.assertEqual(status, 0)
        for command in ("gitleaks git", "gitleaks dir", "actionlint", "zizmor", "gh-aw compile",
                        "check-migrations.sh base head", "deno check", "deno test", "swift build",
                        "swift test", "swift format lint", "swiftlint lint --strict"):
            self.assertIn(command, log)
        self.assertEqual(lock, "original\n")

    def test_fails_fast_and_restores_lock_on_drift(self):
        status, log, _ = self.run_checks("gitleaks")
        self.assertNotEqual(status, 0)
        self.assertNotIn("swift test", log)
        status, log, lock = self.run_checks("drift")
        self.assertNotEqual(status, 0)
        self.assertNotIn("swift test", log)
        self.assertEqual(lock, "original\n")


if __name__ == "__main__":
    unittest.main()
