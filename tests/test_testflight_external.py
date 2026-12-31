from contextlib import redirect_stdout
from datetime import datetime, timezone
import io
import json
import os
from pathlib import Path
import re
import tempfile
import unittest
from unittest import mock
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qs, urlsplit

from scripts import testflight_external as external

GROUP, TOKEN, KEY = "Made-up friends", "made-up token", "made-up key"
READY, REVIEW, LIVE, REJECTED = "READY_FOR_BETA_SUBMISSION", "WAITING_FOR_BETA_REVIEW", "IN_BETA_TESTING", "BETA_REJECTED"
CODE = "ENTITY_UNPROCESSABLE."


class Apple:
    """App Store Connect behind urlopen. Builds: {number: external state}, a later number uploaded later."""

    def __init__(self, builds, *, inside=(), groups=(GROUP,), refuse=None, texts=(), notify=True, down=None):
        self.builds, self.inside, self.groups = builds, list(inside), groups
        self.refuse, self.texts, self.notify, self.down = refuse or {}, texts, notify, down
        self.writes, self.asked = [], []

    def page(self, numbers):
        numbers = sorted(numbers, reverse=True)
        return {"data": [{"type": "builds", "id": f"b{n}", "attributes": {
                    "version": str(n), "uploadedDate": f"2026-12-31T{n:02}:00:00-08:00"},
                    "relationships": {"buildBetaDetail": {"data": {"type": "buildBetaDetails", "id": f"d{n}"}}}} for n in numbers],
                "included": [{"type": "buildBetaDetails", "id": f"d{n}", "attributes": {
                    "externalBuildState": self.builds[n], "autoNotifyEnabled": self.notify}} for n in numbers]}

    def __call__(self, request, timeout):
        url = urlsplit(request.full_url)
        assert (url.scheme, url.netloc) == ("https", "api.appstoreconnect.apple.com") and timeout
        assert request.get_header("Authorization") == "Bearer " + TOKEN
        path, query, method = url.path.removeprefix("/v1/"), parse_qs(url.query), request.get_method()
        self.asked.append((method, path))
        if self.down:
            raise self.down
        if method != "GET":
            if path in self.refuse:
                status, *codes = self.refuse[path]
                raise HTTPError(request.full_url, status, "", {}, io.BytesIO(json.dumps({"errors": [
                    {"status": str(status), "code": c, "title": "t", "detail": "private detail"} for c in codes]}).encode()))
            self.writes.append((path, json.loads(request.data)["data"]))
            return io.BytesIO(b"")
        if path == "apps":
            answer = {"data": [{"id": "1", "attributes": {"bundleId": "com.kivarsha.changelog"}},
                               {"id": "2", "attributes": {"bundleId": "com.kivarsha.changelog.other"}}]}
        elif path == "betaGroups":
            assert query["filter[isInternalGroup]"] == ["false"] and query["filter[app]"] == ["1"]
            answer = {"data": [{"id": f"g{i}", "attributes": {"name": name}} for i, name in enumerate(self.groups)]}
        elif path == "builds" and "filter[betaGroups]" in query:
            answer = self.page(sorted(self.inside)[-1:])
        elif path == "builds":
            assert [query[f"filter[{key}]"] for key in ("app", "processingState", "buildAudienceType")] == [
                ["1"], ["VALID"], ["APP_STORE_ELIGIBLE"]]
            answer = self.page(self.builds)
        else:
            assert path.endswith("/betaBuildLocalizations"), path
            answer = {"data": [{"id": f"t{i}", "attributes": {"whatsNew": text}} for i, text in enumerate(self.texts)]}
        return io.BytesIO(json.dumps(answer).encode())


def submitted(n):
    return ("betaAppReviewSubmissions", {"type": "betaAppReviewSubmissions",
                                         "relationships": {"build": {"data": {"type": "builds", "id": f"b{n}"}}}})


def added(n):
    return ("betaGroups/g0/relationships/builds", [{"type": "builds", "id": f"b{n}"}])


class SendTests(unittest.TestCase):
    def run_send(self, apple, **env):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory, "output")
            output.touch()
            env = {"TESTFLIGHT_EXTERNAL_GROUP": GROUP, "ASC_KEY_ID": "ABCDEFGHIJ", "ASC_ISSUER_ID": "issuer",
                   "ASC_KEY_P8": KEY, "ASC_APP_ID": "", "GITHUB_OUTPUT": str(output)} | env
            out = io.StringIO()
            with mock.patch.dict(os.environ, env), mock.patch("sys.argv", ["x", "send"]), redirect_stdout(out), \
                    mock.patch.object(external, "urlopen", apple), \
                    mock.patch.object(external.gate, "asc_token", return_value=TOKEN):
                external.run()
            text = out.getvalue()
            self.assertEqual(text.count("\n"), 1, text)  # One line, and nothing private in it.
            for private in (GROUP, TOKEN, KEY, "private detail"):
                self.assertNotIn(private, text)
            self.assertNotIn("betaTesters", str(apple.asked))
            return dict(line.split("=") for line in output.read_text().splitlines()), text

    def check(self, apple, state, build, writes, said, review=""):
        outputs, text = self.run_send(apple)
        self.assertEqual((outputs, apple.writes), ({"state": state, "build": build, "review": review}, writes), text)
        self.assertIn(said, text)

    def test_unset_variable_skips_on_purpose_without_asking_apple(self):
        for value in ("", "  "):
            apple = Apple({3: READY})
            outputs, text = self.run_send(apple, TESTFLIGHT_EXTERNAL_GROUP=value, ASC_KEY_P8="")
            self.assertEqual((outputs, apple.asked), ({}, []))
            self.assertIn("::notice::Skipped on purpose", text)

    def test_newest_build_is_submitted_then_added_and_builds_in_between_are_skipped(self):
        self.check(Apple({1: LIVE, 2: READY, 3: READY}, inside=[1], texts=["Read this"]), "ok", "3",
                   [submitted(3), added(3)], "Build 3 is in the group", "approved")

    def test_testers_are_notified_and_what_to_test_is_filled_in_before_the_review(self):
        notify = ("buildBetaDetails/d3", {"type": "buildBetaDetails", "id": "d3", "attributes": {"autoNotifyEnabled": True}})
        text = {"whatsNew": external.WHAT_TO_TEST}
        made = ("betaBuildLocalizations", {
            "type": "betaBuildLocalizations", "attributes": {"locale": "en-US"} | text,
            "relationships": {"build": {"data": {"type": "builds", "id": "b3"}}}})
        filled = ("betaBuildLocalizations/t0", {"type": "betaBuildLocalizations", "id": "t0", "attributes": text})
        for texts, write in (((), made), ((None,), filled)):
            self.check(Apple({3: READY}, notify=False, texts=texts), "ok", "3",
                       [notify, write, submitted(3), added(3)], "Build 3")

    def test_nothing_to_do(self):
        for case, apple, state, build, said, review in (
            ("still processing", Apple({}), "", "", "still be processing", ""),
            ("processed, not ready for testers yet", Apple({3: "PROCESSING"}), "", "", "still be processing", ""),
            ("in review", Apple({2: REVIEW, 3: READY}, inside=[2]), "ok", "2", "Build 2", ""),
            ("approved and in the group", Apple({3: LIVE}, inside=[3]), "ok", "3", "approved by Apple", "approved"),
            ("group has a newer one, expired since", Apple({3: READY, 4: "EXPIRED"}, inside=[4]), "ok", "3", "newer than build 3", ""),
            ("rejected", Apple({2: LIVE, 3: REJECTED}, inside=[3]), "ok", "3", "Apple rejected build 3. The next", "3"),
        ):
            with self.subTest(case):
                self.check(apple, state, build, [], said, review)

    def test_a_rejection_is_noticed_while_a_newer_build_goes_on(self):
        self.check(Apple({2: LIVE, 3: REJECTED, 4: READY}, inside=[3], texts=["x"]), "ok", "4", [submitted(4), added(4)],
                   "Build 4 is in the group. Testers get it when Apple approves it. Apple rejected build 3.", "3")
        self.check(Apple({3: REJECTED, 4: REVIEW, 5: READY}, inside=[4]), "ok", "4", [], "Apple rejected build 3.", "3")
        self.check(Apple({3: REJECTED, 4: LIVE, 5: REVIEW}, inside=[5]), "ok", "5", [], "Build 5", "approved")
        self.check(Apple({3: REJECTED, 4: "EXPIRED", 5: REVIEW}, inside=[5]), "ok", "5", [], "Build 5", "")

    def test_a_half_done_run_is_finished(self):
        for case, apple, writes in (
            ("in review, not in the group", Apple({3: REVIEW}, texts=["x"]), [added(3)]),
            ("approved, not in the group", Apple({3: LIVE}, texts=["x"]), [added(3)]),
            ("in the group, never submitted", Apple({3: READY}, inside=[3], texts=["x"]), [submitted(3)]),
        ):
            with self.subTest(case):
                self.run_send(apple)
                self.assertEqual(apple.writes, writes)

    def test_problems_only_the_owner_can_solve(self):
        review, group = "betaAppReviewSubmissions", "betaGroups/g0/relationships/builds"
        for case, apple, state in (
            ("no group", Apple({3: READY}, groups=("Others", GROUP.lower())), "no-group"),
            ("two groups", Apple({3: READY}, groups=(GROUP, GROUP)), "two-groups"),
            ("no description", Apple({3: READY}, texts=["x"], refuse={review: (422, CODE + "MISSING_BETA_APP_DESCRIPTION")}),
             "information"),
            ("no contact", Apple({3: READY}, texts=["x"], refuse={review: (422, CODE + "MISSING_REQUIRED_DATA")}), "information"),
            ("unknown reason", Apple({3: READY}, texts=["x"], refuse={review: (422, "ENTITY_UNPROCESSABLE")}), "refused"),
            ("agreement", Apple({3: READY}, texts=["x"], refuse={review: (403,)}), "refused"),
        ):
            with self.subTest(case):
                self.check(apple, state, "3", [], "::notice::")
                self.assertIn(state, external.PROBLEMS)
        # Apple took the build, only the group refuses it: the next run adds it.
        apple = Apple({3: READY}, texts=["x"], refuse={group: (422, "ENTITY_ERROR.RELATIONSHIP.INVALID")})
        self.check(apple, "refused", "3", [submitted(3)], "ENTITY_ERROR.RELATIONSHIP.INVALID")

    def test_apples_limits_and_outages_wait_for_the_next_run(self):
        review = "betaAppReviewSubmissions"
        for answer, said in (((422, CODE + "ANOTHER_BUILD_IN_REVIEW"), "still reviewing"),
                             ((422, CODE + "SUBMISSION_LIMIT_REACHED"), "six builds in 24 hours"),
                             ((429,), "429"), ((503,), "503"), ((401, "NOT_AUTHORIZED"), "401")):
            with self.subTest(answer=answer):
                self.check(Apple({3: READY}, texts=["x"], refuse={review: answer}), "", "3", [], said)
        apple = Apple({3: READY}, down=URLError("https://private.example"))
        outputs, text = self.run_send(apple)
        self.assertEqual((outputs, apple.writes), ({}, []))
        self.assertEqual(text, "::warning::Couldn't finish (URLError). The next run tries again.\n")


class TellTests(unittest.TestCase):
    """GitHub's issue list, newest first, as the job sees it."""

    def setUp(self):
        self.issues = []
        env = {"GITHUB_SERVER_URL": "https://github.com", "GITHUB_REPOSITORY": "o/r", "GITHUB_RUN_ID": "7"}
        for patch in (mock.patch.object(external, "api", lambda path: self.issues),
                      mock.patch.object(external, "write_json", self.write), mock.patch.dict(os.environ, env)):
            patch.start()
            self.addCleanup(patch.stop)

    def write(self, path, method, body):
        if method == "POST":
            self.assertEqual((path, body["labels"]), ("repos/o/r/issues", ["needs:decision"]))
            self.issues.insert(0, body | {"number": len(self.issues) + 1, "state": "open", "user": {"id": external.BOT_ID}})
        else:
            next(i for i in self.issues if path.endswith(f"/{i['number']}")).update(body)

    def tell(self, state, build="3", review=""):
        """The open issues as problem:build after a run. A second run must change nothing."""
        seen = []
        for _ in range(2):
            external.tell("o/r", state, build, review, datetime(2026, 12, 31, tzinfo=timezone.utc))
            seen.append([re.search(r"v1:(\S+) -->$", i["body"])[1] for i in self.issues if i["state"] == "open"])
        self.assertEqual(*seen)
        return seen[0]

    def test_one_issue_per_problem_until_it_is_solved(self):
        self.assertEqual(self.tell("ok"), [])
        self.assertEqual(self.tell("information"), ["information:3"])
        self.assertEqual(self.tell("information", "4"), ["information:3"])
        self.assertEqual(self.tell("", "4"), ["information:3"])  # Outage or limit: nothing is known.
        self.assertEqual(self.tell("ok", "4"), [])
        self.assertEqual(self.tell("no-group", "5"), ["no-group:5"])

    def test_a_problem_that_comes_back_is_told_again(self):
        self.tell("information")
        self.assertEqual(self.tell("no-group"), ["no-group:3"])
        self.assertEqual(self.tell("information"), ["information:3"])
        self.assertEqual(self.tell("ok"), [])
        self.assertEqual(self.tell("refused", ""), ["refused:2026-12"])
        self.assertEqual(self.tell("ok"), [])
        self.assertEqual(self.tell("refused", ""), ["refused:2026-12"])

    def test_an_issue_the_owner_closed_does_not_come_back_for_the_same_build(self):
        self.tell("ok", review="3")
        self.issues[0]["state"] = "closed"
        self.assertEqual(self.tell("ok", review="3"), [])
        self.assertEqual(self.tell("ok", "5", review="4"), ["rejected:4"])

    def test_a_rejection_stays_open_until_apple_approves_a_build(self):
        self.assertEqual(self.tell("ok", "4", review="3"), ["rejected:3"])
        self.assertEqual(self.tell("ok", "5", review=""), ["rejected:3"])
        self.assertEqual(self.tell("ok", "5", review="4"), ["rejected:3"])
        self.assertEqual(self.tell("ok", "6", review="approved"), [])
        self.assertEqual(self.tell("information", "7", review="6"), ["rejected:6", "information:7"])

    def test_every_problem_reads_as_plain_text(self):
        for state in external.PROBLEMS:
            for build in ("3", ""):
                self.issues.clear()
                self.assertEqual(self.tell(state, build), [f"{state}:{build or '2026-12'}"])
                body = self.issues[0]["body"]
                self.assertIn("App Store Connect", body)
                self.assertIn("build 3" if build else "the newest build", body)
                self.assertNotRegex(body, r"[{}]")
        self.assertIn("(https://github.com/o/r/actions/runs/7)", body)


if __name__ == "__main__":
    unittest.main()
