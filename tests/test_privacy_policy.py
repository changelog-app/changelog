import re
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
ADDRESS = re.compile(r"https://github\.com/changelog-app/changelog/blob/main/(docs/PRIVACY\S*?)[\"`]")


class PrivacyPolicyTests(unittest.TestCase):
    def test_every_link_opens_the_policy(self):
        """Installed apps and App Store Connect keep the address: a moved file breaks both, and nothing else would say so."""
        for source in ("App/SettingsView.swift", "docs/OWNER-SETUP.md"):
            paths = set(ADDRESS.findall((ROOT / source).read_text()))
            self.assertEqual(paths, {"docs/PRIVACY.md"}, source)
        self.assertTrue((ROOT / "docs/PRIVACY.md").read_text().startswith("# Changelog privacy policy\n"))


if __name__ == "__main__":
    unittest.main()
