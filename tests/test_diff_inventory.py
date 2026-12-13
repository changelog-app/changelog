import importlib.util
import json
import pathlib
import subprocess
import tempfile
import unittest


PATH = pathlib.Path(__file__).resolve().parents[1] / "scripts/factory/diff_inventory.py"
SPEC = importlib.util.spec_from_file_location("diff_inventory", PATH)
inventory = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(inventory)


class DiffInventoryTests(unittest.TestCase):
    def test_control_plane_paths_are_classified(self):
        for path in (
            ".github/workflows/ci.yml", "scripts/factory/privacy.py", "scripts/repo-settings/apply.sh",
            "scripts/example.py", "scripts/nested/example.py",
            "tests/factory_fixtures.py", "tests/test_planner.py", "tests/test_assignment_isolation.py",
            "tests/test_decision_reactions.py",
            "tests/test_ci_concurrency.py", "tests/test_watchdog.py", "tests/test_watchdog_nudge.py",
            "tests/test_auto_merge_workflow.py",
            "tests/test_metrics.py", "tests/test_retro.py",
            "tests/test_runner_recovery.py", "tests/test_session_recovery.py", "tests/test_major_session.py",
            "tests/test_tick.py", "tests/test_tick_workflow.py",
            "tests/test_sweep_transport.py",
        ):
            with self.subTest(path=path):
                result = inventory.classify([("D", path)])
                self.assertTrue(result["control_plane"])
                self.assertTrue(result["sensitive"])

    def test_existing_tests_are_protected_but_new_tests_are_not(self):
        path = "Packages/Core/Tests/CoreTests.swift"
        self.assertFalse(inventory.classify([("A", path)])["sensitive"])
        self.assertTrue(inventory.classify([("M", path)])["sensitive"])
        self.assertTrue(inventory.classify([("D", path), ("A", "old-test.swift")])["sensitive"])

    def test_boundary_changes_require_a_non_deleted_architecture_update(self):
        code = ("M", "Packages/Core/Sources/Core/Example.swift")
        self.assertTrue(inventory.classify([code])["sensitive"])
        self.assertTrue(inventory.classify([code, ("D", "docs/ARCHITECTURE.md")])["architecture_update_required"])
        self.assertTrue(inventory.classify([code, ("A", "docs/decisions/notes.txt")])["architecture_update_required"])
        self.assertFalse(inventory.classify([code, ("M", "docs/ARCHITECTURE.md")])["architecture_update_required"])
        self.assertFalse(inventory.classify([code, ("A", "docs/decisions/0011-example.md")])["architecture_update_required"])

    def test_routine_app_change_is_not_sensitive(self):
        for path in ("App/ChangelogApp.swift", "App/PrivacySettingsView.swift", "App/FactoryView.swift"):
            with self.subTest(path=path):
                self.assertEqual(
                    inventory.classify([("M", path)]),
                    {"control_plane": False, "sensitive": False, "architecture_update_required": False},
                )

    def test_project_changes_are_sensitive_without_requiring_architecture_update(self):
        self.assertEqual(
            inventory.classify([("M", "project.yml")]),
            {"control_plane": False, "sensitive": True, "architecture_update_required": False},
        )

    def test_factory_configuration_and_privacy_manifests_remain_protected(self):
        self.assertTrue(inventory.classify([("M", "config/factory/settings.yml")])["control_plane"])
        self.assertTrue(inventory.classify([("M", "App/PrivacyInfo.xcprivacy")])["sensitive"])

    def test_swift_shadow_runs_for_build_inputs_and_unknown_paths(self):
        for path in (
            "Example.swift", "docs/example.swift", "App/Assets/image.png",
            "Packages/Core/Resources/example.json", "Package.swift",
            "vendor/Package.resolved", "project.yml", ".github/workflows/xcodegen.yml",
            "vendor/Release.xcconfig", ".swift-version", ".tool-versions",
            ".github/codeql/config.yml", ".github/workflows/codeql-config.yml",
            ".github/workflows/codeql-swift-shadow.yml", ".github/workflows/ci-ios.yml",
            "scripts/build-swift.sh", "unknown.txt",
        ):
            with self.subTest(path=path):
                self.assertTrue(inventory.swift_shadow_needed([("M", path)]))

    def test_swift_shadow_skips_only_known_non_inputs(self):
        changes = [
            ("A", "scripts/factory/planner.py"),
            ("M", "scripts/factory/workflow-invariants.rb"),
            ("D", ".github/workflows/factory-assign.yml"),
            ("M", "docs/ARCHITECTURE.md"),
            ("M", "docs/decisions/0006-xcodegen.md"),
        ]
        self.assertFalse(inventory.swift_shadow_needed(changes))
        self.assertTrue(inventory.swift_shadow_needed(changes + [("D", "Example.swift")]))
        self.assertTrue(inventory.swift_shadow_needed([("T", "docs/ARCHITECTURE.md")]))

    def test_git_diff_includes_rename_source(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)

            def git(*args):
                return subprocess.check_output(["git", "-C", directory, *args]).decode().strip()

            def commit(message):
                git(
                    "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                    "-c", "commit.gpgsign=false", "commit", "-qm", message,
                    "-m", "Co-authored-by: copilot-swe-agent[bot] <198982749+Copilot@users.noreply.github.com>",
                )

            git("init", "-q")
            source = root / "tests" / "example_test.py"
            source.parent.mkdir()
            source.write_text("synthetic\n")
            git("add", ".")
            commit("base")
            base = git("rev-parse", "HEAD")
            source.rename(root / "ordinary.py")
            git("add", "-A")
            commit("head")
            head = git("rev-parse", "HEAD")
            result = subprocess.check_output(
                ["python3", str(PATH), base, head], cwd=directory
            )
            self.assertTrue(json.loads(result)["sensitive"])


if __name__ == "__main__":
    unittest.main()
