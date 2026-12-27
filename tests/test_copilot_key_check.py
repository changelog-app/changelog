import unittest
from unittest import mock

from scripts import copilot_key_check

NO = {"message": copilot_key_check.REFUSAL}
PRIVATE = "/user/repos?visibility=private&per_page=1"
OWN = "/user/repos?affiliation=owner&visibility=public&per_page=1"


class KeyCheckTests(unittest.TestCase):
    def run_check(self, changed=()):
        answers = {"/user": (200, {"login": "o"}), PRIVATE: (200, []), OWN: (200, [{"full_name": "o/r"}])} | dict(changed)

        def call(key, method, path, body=None):
            status, answer = answers.get(path, (403, NO))
            return status, {}, answer
        env = {"COPILOT_GITHUB_TOKEN": "github_pat_x", "GH_REPO": "o/app"}
        with mock.patch.object(copilot_key_check, "call", call), mock.patch.dict("os.environ", env), mock.patch("builtins.print"):
            copilot_key_check.main()

    def test_key_check_passes_only_when_github_refuses_every_other_permission(self):
        self.run_check()
        for path, status, answer in (
            ("/gists", 422, {"message": "Invalid request"}),
            ("/repos/o/r/issues", 404, {"message": "Not Found"}),
            ("/repos/o/app/actions/permissions", 200, {}),
            ("/user/keys", 401, {"message": "Bad credentials"}),
        ):
            with self.subTest(path), self.assertRaises(SystemExit):
                self.run_check({path: (status, answer)})

    def test_an_unclear_answer_is_a_failed_check(self):
        for path, status, answer in (
            ("/repos/o/r/pulls", 403, {"message": "You have exceeded a secondary rate limit."}),
            ("/repos/o/r/dependabot/alerts", 403, {"message": "Dependabot alerts are disabled for this repository."}),
            ("/repos/o/r/pulls", 403, None),
            (PRIVATE, 429, None), (PRIVATE, 500, None), (PRIVATE, 403, NO),
            (OWN, 500, None), (OWN, 403, NO), (OWN, 200, []),
        ):
            with self.subTest(path=path, status=status), self.assertRaises(SystemExit):
                self.run_check({path: (status, answer)})


if __name__ == "__main__":
    unittest.main()
