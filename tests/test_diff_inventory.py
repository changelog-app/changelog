import importlib.util
import pathlib
import unittest


PATH = pathlib.Path(__file__).resolve().parents[1] / "scripts/factory/diff_inventory.py"
SPEC = importlib.util.spec_from_file_location("diff_inventory", PATH)
inventory = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(inventory)


class DiffInventoryTests(unittest.TestCase):
    def test_control_plane_paths_are_classified(self):
        for path in (
            ".github/workflows/ci.yml", "scripts/factory/privacy.py", "scripts/repo-settings/verify.sh",
            "scripts/example.py", "scripts/nested/example.py",
            "tests/factory_fixtures.py", "tests/test_planner.py", "tests/test_assignment_isolation.py",
            "tests/test_new_factory_guard.py",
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


if __name__ == "__main__":
    unittest.main()
