import io
import json
import os
import subprocess
import unittest
from unittest.mock import mock_open, patch

from scripts.factory import decisions, retro, sweep_transport as sweep, watchdog


def reply(status, body=b"", headers=b"", stderr=b""):
    return subprocess.CompletedProcess([], int(status >= 400),
                                       b"HTTP/2 " + str(status).encode() + b"\r\n" + headers + b"\r\n" + body, stderr)


class SweepTransportTests(unittest.TestCase):
    def test_reporting_budget_boundary_and_unavailable_read(self):
        for remaining, allowed in ((199, False), (200, True), (201, True), (None, False), (1001, False)):
            with self.subTest(remaining=remaining):
                body = json.dumps({"resources": {"core": {"limit": 1000, "remaining": remaining}}})
                with patch.object(sweep.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, body)):
                    self.assertIs(sweep.reporting_budget(), allowed)
        with patch.object(sweep.subprocess, "run", side_effect=subprocess.TimeoutExpired([], 30)):
            self.assertFalse(sweep.reporting_budget())

    def setUp(self):
        self.meter = sweep.Transport()
        self.enterContext(patch.object(watchdog, "transport", self.meter))
        self.sleep = self.enterContext(patch.object(sweep.time, "sleep"))
        self.files = self.enterContext(patch.object(sweep.tempfile, "TemporaryFile", side_effect=lambda **_: io.BytesIO()))

    def replies(self, responses):
        responses = iter(responses)

        def gh(command, **kwargs):
            response = next(responses)
            if "--include" in command:
                kwargs["stdout"].write(response.stdout)
            return response
        return patch.object(sweep.subprocess, "run", side_effect=gh)

    def test_paginated_sweep_counts_attempts_not_commands_and_separates_opaque_operations(self):
        path = "repos/owner/repo/issues?state=open"
        link = b'Link: <https://api.github.com/repositories/123/issues?state=open&after=abc>; rel="next"\r\n'
        responses = [reply(200, b"[1]", link), reply(429, headers=b"Retry-After: 4\r\n"), reply(200, b"[2]"),
                     reply(200, b"{}"), subprocess.CompletedProcess([], 0, "yes", "")]
        with patch.dict(os.environ, {"GH_DEBUG": "api", "GITHUB_OUTPUT": "outputs"}), \
             self.replies(responses) as gh, \
             patch("builtins.open", mock_open()) as output:
            self.assertEqual(decisions.api(path, paginate=True), [1, 2])
            self.assertEqual(retro.api("repos/owner/repo/issues/1"), {})
            self.assertEqual(watchdog.run("issue", "view", "1"), "yes")
            self.meter.output()
        output().write.assert_called_once_with("api_calls=4\ngh_operations=1\n")
        self.sleep.assert_called_once_with(4)
        self.assertEqual(self.files.call_count, 4)
        routes = [c.args[0][-1] for c in gh.call_args_list[:3]]
        self.assertEqual(routes, [path, path + "&after=abc", path + "&after=abc"])
        for call in gh.call_args_list:
            self.assertNotIn("--paginate", call.args[0])
            self.assertNotIn("GH_DEBUG", call.kwargs["env"])

    def test_retry_after_exceeding_remaining_budget_blocks_later_read_and_write(self):
        responses = [reply(503, headers=b"Retry-After: 150\r\n"), reply(200, b"{}"),
                     reply(503, headers=b"Retry-After: 151\r\n")]
        with self.replies(responses) as gh:
            self.assertEqual(retro.api("repos/owner/repo/a"), {})
            with self.assertRaises(watchdog.GitHubOperationError):
                retro.api("repos/owner/repo/b")
            with self.assertRaises(watchdog.GitHubOperationError):
                decisions.api("repos/owner/repo/c")
            with self.assertRaises(RuntimeError):
                watchdog.write("repos/owner/repo/d", "-f", "body=synthetic")
            self.assertEqual(gh.call_count, 3)
        self.sleep.assert_called_once_with(150)

    def test_mutation_with_ambiguous_result_is_never_replayed_or_logged(self):
        response = subprocess.CompletedProcess([], 1, "", "sensitive (HTTP 502)")
        with patch.object(sweep.subprocess, "run", return_value=response) as gh:
            with self.assertRaises(watchdog.GitHubOperationError) as err:
                watchdog.run("api", "repos/owner/repo/issues", "-f", "title=sensitive")
            self.assertNotIn("sensitive", str(err.exception))
            gh.assert_called_once()
        self.sleep.assert_not_called()
        self.assertEqual((self.meter.api_calls, self.meter.gh_operations), (1, 0))

    def test_throttle_in_projected_read_uses_stderr_without_logging_it(self):
        with self.replies([reply(403, stderr=b"sensitive: secondary rate limit"), reply(200, b"42")]) as gh:
            self.assertEqual(watchdog.run("api", "repos/owner/repo/issues/42", "--jq", ".number"), "42")
        self.assertEqual(gh.call_args.args[0][-2:], ["--jq", ".number"])
        self.sleep.assert_called_once_with(60)

    def test_bad_next_link_never_yields_partial_evidence_or_contacts_another_host(self):
        response = reply(200, b"[1]", b'Link: <https://elsewhere.invalid/?page=2>; rel="next"\r\n')
        with self.replies([response]) as gh:
            with self.assertRaises(RuntimeError):
                decisions.api("repos/owner/repo/issues", paginate=True)
            gh.assert_called_once()
