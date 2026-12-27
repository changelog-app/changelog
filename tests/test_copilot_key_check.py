import unittest
from unittest import mock

from scripts import copilot_key_check


class KeyCheckTests(unittest.TestCase):
    def test_key_check_passes_only_when_every_other_permission_is_refused(self):
        def run(allowed=None, status=403):
            def call(key, method, path, body=None):
                if path == "/user":
                    return 200, {}, {}
                if path.startswith("/user/repos"):
                    return 200, {}, [] if "private" in path else [{"full_name": "o/r"}]
                return (status if path == allowed else 403), {}, None
            env = {"COPILOT_GITHUB_TOKEN": "github_pat_x", "GH_REPO": "o/app"}
            with mock.patch.object(copilot_key_check, "call", call), mock.patch.dict("os.environ", env), mock.patch("builtins.print"):
                copilot_key_check.main()
        run()
        for allowed, status in (("/gists", 422), ("/repos/o/r/issues", 404), ("/repos/o/app/actions/secrets", 200)):
            with self.assertRaises(SystemExit):
                run(allowed, status)


if __name__ == "__main__":
    unittest.main()
