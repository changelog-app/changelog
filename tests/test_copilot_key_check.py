import unittest
from unittest import mock

from scripts import copilot_key_check

NO = {"message": copilot_key_check.REFUSAL}
PRIVATE = "/user/repos?visibility=private&per_page=1"
OWN = "/users/o/repos?type=owner&per_page=100&page={}"


class KeyCheckTests(unittest.TestCase):
    def run_check(self, changed=()):
        answers = {"/user": (200, {"login": "o"}), PRIVATE: (200, []), OWN.format(1): (200, [{"full_name": "o/r"}, {"full_name": "o/r2"}])} | dict(changed)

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
            (OWN.format(1), 500, None), (OWN.format(1), 403, NO), (OWN.format(1), 200, []),
        ):
            with self.subTest(path=path, status=status), self.assertRaises(SystemExit):
                self.run_check({path: (status, answer)})

    def test_every_public_repository_of_the_owner_is_probed(self):
        full = {OWN.format(1): (200, [{"full_name": f"o/r{n}"} for n in range(100)])}
        last = full | {OWN.format(2): (200, [{"full_name": "o/last"}])}
        self.run_check(last)
        for case, changed in (
            ("only the second grants", {"/repos/o/r2/issues": (422, {"message": "Validation Failed"})}),
            ("only one on the second page grants", last | {"/repos/o/last/git/refs": (422, {"message": "Validation Failed"})}),
            ("the second page fails", full | {OWN.format(2): (500, None)}),
        ):
            with self.subTest(case), self.assertRaises(SystemExit):
                self.run_check(changed)


if __name__ == "__main__":
    unittest.main()
