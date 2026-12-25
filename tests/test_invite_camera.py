import plistlib
import unittest
from pathlib import Path


class InviteCameraTests(unittest.TestCase):
    def test_camera_purpose_describes_joining(self):
        path = Path(__file__).resolve().parents[1] / "App/Info.plist"
        with path.open("rb") as source:
            purpose = plistlib.load(source)["NSCameraUsageDescription"]
        self.assertIn("to join their log", purpose)
        self.assertNotIn("ask to join", purpose)
