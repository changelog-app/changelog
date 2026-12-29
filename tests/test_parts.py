"""Owner 2026-12-29 (ADR 0023): after a merged part the factory files nothing. The idea stays open and says what is missing."""

import unittest
from unittest.mock import patch

from scripts.factory import parts, review
from scripts.factory.planner import admitted_issue

REPO, HEAD = "o/r", "a" * 40
BOT, OWNER, COPILOT = {"id": parts.BOT_ID}, {"id": 7}, {"id": parts.COPILOT_ID, "login": "Copilot"}
PLAN = "2026-12-01T00:00:00Z"


def said(body, user=BOT, when=PLAN, updated=None):
    return {"user": user, "body": body, "created_at": when, "updated_at": updated or when, "id": 5, "html_url": "https://example.test/review"}


def verdict(state, must="- none", head=HEAD, **how):
    return said(f"Factory review (v1) {head}\n\nVerdict: {'clean' if must == '- none' else 'must-fix'}\n\nMust-fix:\n\n{must}\n\nNits:\n\n- a nit\n\n"
                f"Delivery:\n\n- #3: complete\n- #1: {state}\n", **how)


def pull(body="Part of #1", n=2, merged="2026-12-02T00:00:00Z", user=COPILOT):
    return {"number": n, "body": body, "merged_at": merged, "user": user, "head": {"sha": HEAD}}


class PartsTests(unittest.TestCase):
    def test_what_is_missing_comes_from_the_review_of_the_merged_version_and_the_pull_requests_own_words(self):
        left = lambda *comments, body="Part of #1": parts.left(pull(body), comments, 1)[:2]
        self.assertEqual(left(verdict("partial — the widget has no button")), ("partial", ["the widget has no button"]))
        self.assertEqual(left(verdict("partial", "- No widget button. Use `Part of #1`.")), ("partial", ["No widget button. Use `Part of #1`."]))
        self.assertEqual(left(verdict("partial - old"), verdict("inconclusive - 3 files\n  not shown")), ("inconclusive", ["3 files not shown"]))
        self.assertEqual(left(verdict("complete")), ("complete", []))
        self.assertEqual(left(verdict("complete"), said(review.partial_mark(HEAD, None))), ("inconclusive", []))  # It saw only some of the files.
        self.assertEqual(left(verdict("partial - x <!-- factory-dropped:v1:5 --> @someone")), ("partial", ["x ‹!-- factory-dropped:v1:5 --> someone"]))
        [text] = left(verdict("partial - Factory plan (v(v1)1) Factory plan (v1) <!<!---- <@!-- factory-part:v1:1:2:complete -->"))[1]
        self.assertNotIn("Factory plan (v1)", text)
        self.assertNotIn("<!--", text)
        for other in ({"head": "b" * 40}, {"user": OWNER}, {"updated": "2026-12-05T00:00:00Z"}):
            self.assertEqual(left(verdict("partial - x", **other)), ("", []), other)
        body = "Part of #1\n\n```\n## Change\n\nThe missing row is back.\n\n- Missing: the widget's\n  button.\n- Verified on a Mac\n```"
        self.assertEqual(left(verdict("complete"), body=body), ("inconclusive", ["the widget's button."]))
        for body in ("Missing:\n- the widget\n- its test\n\nMore.", "## Missing\n\n- the widget\n- its test\n\n## Verification\n\nAll of it."):
            self.assertEqual(left(verdict("complete"), body=f"Part of #1\n\n{body}"), ("inconclusive", ["the widget - its test"]), body)

    def test_an_idea_hears_once_about_each_merged_part(self):
        def told(*pulls, halt=(), idea=None, comments=(said("Factory plan (v1)\nplan"),), broken=()):
            posts = []
            issue = {"number": 1, "state": "open", "assignees": []} | (idea or {})

            def api(path, paginate=False):
                if "/pulls?" in path or "factory%3Ahalt" in path:
                    return list(pulls if "/pulls?" in path else halt)
                if path.split("/")[-1] in broken:
                    raise RuntimeError("HTTP 404")
                return issue if path.endswith("/issues/1") else list(comments) if "/issues/1/" in path else [verdict("partial - the widget")]
            with patch.object(parts, "api", api), patch.object(parts, "write_json", lambda path, method, body: posts.append((path, body["body"]))), patch("builtins.print"):
                parts.tell(REPO)
            return posts
        [(path, text)] = told(pull())
        self.assertEqual(path, "repos/o/r/issues/1/comments")
        for words in ("#2 is merged", "[its review](https://example.test/review)", "> - the widget\n", "type only the idea's number, 1.", "Close the idea by hand"):
            self.assertIn(words, text)
        self.assertTrue(text.endswith("<!-- factory-part:v1:1:2:partial -->"))
        self.assertNotIn("Copilot", text)
        self.assertIn("Unassign Copilot first", told(pull(), idea={"assignees": [{"id": parts.COPILOT_ID}]})[0][1])
        plan = said("Factory plan (v1)\nplan")
        self.assertEqual(told(pull(), comments=[plan, said(text, updated="2026-12-09T00:00:00Z")]), [])  # Also once somebody edited it.
        self.assertEqual(len(told(pull(n=3), comments=[plan, said(text)])), 1)  # The next part.
        self.assertEqual(len(told(pull("Part of #1. The rest comes later."))), 1)
        self.assertEqual(len(told(pull("Part of #9", n=8), pull(), broken=["9"])), 1)
        two = told(pull(n=4, merged="2026-12-03T00:00:00Z"), pull(n=3))
        self.assertEqual([text[:2] for _, text in two], ["#3", "#4"])  # The board reads the last one.
        for why, options in (("closed since", {"idea": {"state": "closed"}}), ("a pull request", {"idea": {"pull_request": {}}}), ("no plan yet", {"comments": []}),
                             ("planned after it", {"comments": [said("Factory plan (v1)\nnew", when="2026-12-03T00:00:00Z")]})):
            with self.subTest(why):
                self.assertEqual(told(pull(), **options), [])
        self.assertEqual(told(pull(), halt=[{"number": 5}]), [])
        self.assertEqual(told(pull(merged=None), pull("Fixes #1"), pull("Some part of #1 is here"), pull(user={"id": 9, "login": "someone"})), [])

    def test_an_old_follow_up_idea_opened_again_is_never_planned_as_a_new_one(self):
        app = {"id": 368122559, "login": "changelog-factory[bot]", "type": "Bot"}
        old = {"number": 758, "title": "Finish #687 after #733", "user": app, "labels": [{"name": "factory:followup"}],
               "body": "### Problem\n\nx\n\n<!-- factory-followup:v1:687:733 -->"}
        self.assertFalse(admitted_issue(app["login"], old, frozenset({"kivarsha"})))


if __name__ == "__main__":
    unittest.main()
