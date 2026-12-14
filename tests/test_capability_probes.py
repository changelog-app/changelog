import contextlib
import io
import os
import unittest
from unittest.mock import patch

from scripts.factory import capability_probes as probes


class CapabilityTests(unittest.TestCase):
    def test_only_model_discovery_can_prove_access(self):
        with patch.dict(os.environ, COPILOT_GITHUB_TOKEN="synthetic"), \
                patch.object(probes.http.client, "HTTPSConnection") as connect:
            response = connect.return_value.getresponse.return_value
            for status, data, expected in ((200, b'{"data":[{"id":"model"}]}', "healthy"),
                                           (200, b'{"data":[]}', "failed"), (302, b"", "failed")):
                response.status, response.read.return_value = status, data
                self.assertEqual(probes.copilot(), expected)
                connect.assert_called_with("api.githubcopilot.com", timeout=15)
                self.assertEqual(connect.return_value.request.call_args.args, ("GET", "/models"))
                self.assertEqual(connect.return_value.request.call_args.kwargs["headers"]["Authorization"],
                                 "Bearer synthetic")

    def test_service_diagnostic_never_reaches_stdout(self):
        with patch.object(probes, "copilot", side_effect=ValueError("private diagnostic")), \
                contextlib.redirect_stdout(io.StringIO()) as output:
            probes.main(["copilot"])
            self.assertEqual(output.getvalue(), "status=failed\n")
