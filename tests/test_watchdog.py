import subprocess
import unittest
from unittest.mock import patch

from scripts.factory import watchdog


def result(code, stdout="", stderr=""):
    return subprocess.CompletedProcess([], code, stdout, stderr)


class TransportTests(unittest.TestCase):
    def test_reads_back_off_only_on_limits_and_server_errors(self):
        with patch.object(watchdog.time, "sleep") as sleep, patch.object(watchdog.subprocess, "run", side_effect=[
                result(1, stderr="gh: API rate limit exceeded (HTTP 403)"), result(1, stderr="HTTP 502"), result(0, "{}")]):
            self.assertEqual(watchdog.api("repos/example/factory"), {})
            self.assertEqual([c.args[0] for c in sleep.call_args_list], list(watchdog.READ_DELAYS))
        with patch.object(watchdog.time, "sleep"), \
                patch.object(watchdog.subprocess, "run", return_value=result(1, stderr="HTTP 404")) as run:
            self.assertRaisesRegex(watchdog.GitHubOperationError, "HTTP 404", watchdog.api, "repos/example/factory")
            self.assertEqual(run.call_count, 1)

    def test_writes_run_once_even_when_limited(self):
        with patch.object(watchdog.subprocess, "run", return_value=result(1, stderr="HTTP 429")) as run:
            self.assertRaises(watchdog.GitHubOperationError, watchdog.write_json, "repos/example/factory/issues", "POST", {})
            self.assertEqual(run.call_count, 1)
        self.assertRaises(ValueError, watchdog.command, ["gh", "--paginate", "api", "x"])

    def test_pages_are_flattened_from_one_paginated_read(self):
        with patch.object(watchdog.subprocess, "run", return_value=result(0, "[[1, 2], [3]]")) as run:
            self.assertEqual(watchdog.api("repos/example/factory/issues", paginate=True), [1, 2, 3])
            self.assertEqual(run.call_args.args[0][:4], ["gh", "api", "--paginate", "--slurp"])
