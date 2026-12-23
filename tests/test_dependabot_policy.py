import os
from unittest.mock import patch
import unittest

from scripts.factory.dependabot_policy import BOT, COPILOT, DECIDE, MAJOR, READY, classify, plan, reconcile, vote


class DependencyTests(unittest.TestCase):
    sha = "a" * 40

    def commit(self, author=49699333, verified=True, kind="major"):
        message = ("---\nupdated-dependencies:\n- dependency-name: actions/checkout\n"
                   "  update-type: version-update:semver-patch\n- dependency-name: firebase-sdk\n"
                   f"  update-type: version-update:semver-{kind}\n...\n")
        return dict(sha=self.sha, author={"id": author}, committer={"id": 19864447},
                    commit=dict(message=message, verification={"verified": verified, "reason": "valid"}))

    def test_grouped_signed_transitions(self):
        self.assertEqual(classify(self.commit(), self.sha), "firebase")
        self.assertEqual(classify(self.commit(kind="minor"), self.sha), "routine")
        for args in (dict(author=BOT), dict(verified=False), dict(kind="unknown")):
            with self.assertRaises(ValueError):
                classify(self.commit(**args), self.sha)
        with self.assertRaises(ValueError):
            classify(self.commit(), "b" * 40)

    def test_ci_is_a_hint_and_duplicate_wakes_do_not_repeat_writes(self):
        repo = "example/factory"
        origin = {"full_name": repo}
        head = {"sha": self.sha, "ref": "dependabot/actions", "repo": origin}
        pull = dict(head=head, number=7, state="open", commits=1, draft=False, labels=[],
                    base={"ref": "main", "repo": origin}, user={"login": "dependabot[bot]", "id": 49699333})
        run = dict(head_sha=self.sha, head_branch=head["ref"], head_repository=origin,
                   path=".github/workflows/ci.yml", id=77, run_attempt=1)
        comments, writes = [], []
        job = {"name": "dependabot-metadata", "conclusion": "failure"}
        commit = self.commit(kind="patch")
        def api(path, *_):
            route = path.removeprefix(f"repos/{repo}/").split("?")[0]
            return {"pulls/7": pull, "actions/workflows/ci.yml/runs": {"workflow_runs": [run]},
                    "actions/runs/77/attempts/1/jobs": {"jobs": [job]}, "commits/" + self.sha: commit,
                    "issues/7/comments": comments, "issues/7/events": []}[route]
        def write(args, **kw):
            writes.append(args[2])
            if args[2] == "comment":
                comments.append(self.comment(BOT, 1, args[5]))
            else:
                pull["labels"].append({"name": args[5]})
        reconcile(api, repo, 7, self.sha, write)
        job["conclusion"] = "success"
        commit["commit"]["verification"]["verified"] = False
        with self.assertRaises(ValueError):
            reconcile(api, repo, 7, self.sha, write)
        self.assertFalse(writes)
        commit["commit"]["verification"]["verified"] = True
        reconcile(api, repo, 7, self.sha, write)
        reconcile(api, repo, 7, self.sha, write)
        self.assertEqual(writes, ["comment", "edit"])

    def test_firebase_card_sits_on_the_pr_and_hooray_takes_it_off_the_decision_filter(self):
        # Owner 2026-12-22: no #79 hub; the ask lives on the Dependabot PR under needs:decision.
        repo, origin = "example/factory", {"full_name": "example/factory"}
        head = {"sha": self.sha, "ref": "dependabot/firebase", "repo": origin}
        pull = dict(head=head, number=7, state="open", commits=1, draft=False, labels=[],
                    base={"ref": "main", "repo": origin}, user={"login": "dependabot[bot]", "id": 49699333})
        run = dict(head_sha=self.sha, head_branch=head["ref"], head_repository=origin,
                   path=".github/workflows/ci.yml", id=77, run_attempt=1)
        comments, reactions, writes = [], [], []
        def api(path, *_):
            route = path.removeprefix(f"repos/{repo}/").split("?")[0]
            if route.startswith("issues/comments/"):
                return reactions
            return {"pulls/7": pull, "actions/workflows/ci.yml/runs": {"workflow_runs": [run]},
                    "actions/runs/77/attempts/1/jobs": {"jobs": [{"name": "dependabot-metadata", "conclusion": "success"}]},
                    "commits/" + self.sha: self.commit(), "issues/7/comments": comments, "issues/7/events": [],
                    "users/lead": {"login": "lead", "id": 77, "type": "User"}}[route]
        def write(args, **kw):
            writes.append(args[2:6])
            if args[2] == "comment":
                comments.append(self.comment(BOT, 2, args[5]))
            elif args[4] == "--add-label":
                pull["labels"].append({"name": args[5]})
            else:
                pull["labels"] = [l for l in pull["labels"] if l["name"] != args[5]]
        with patch.dict(os.environ, FACTORY_OWNER_LOGIN="lead"):
            reconcile(api, repo, 7, self.sha, write)
            reconcile(api, repo, 7, self.sha, write)
            self.assertEqual([w[:3] for w in writes], [["edit", "7", "--add-label"], ["comment", "7", "--body"]])
            self.assertTrue(writes[1][3].startswith("Should Copilot review and merge this Firebase major upgrade?"))  # No @ (owner 2026-12-23).
            self.assertTrue(writes[1][3].endswith(f"<!-- factory-dependabot-decision:v3:{self.sha} -->"))
            reactions.append({"user": {"id": 77}, "content": "hooray", "created_at": "3"})
            writes.clear()
            reconcile(api, repo, 7, self.sha, write)
        self.assertEqual(writes, [["edit", "7", "--remove-label", DECIDE], ["edit", "7", "--add-label", "factory:blocked"]])

    def comment(self, author, day, text):
        return dict(id=day, user={"id": author}, created_at=str(day), updated_at=str(day), body=text)

    def test_major_requires_current_receipt_launch_review_and_own_hold(self):
        receipt = self.comment(BOT, 1, f"<!-- factory-dependabot-major:v1:{self.sha} -->")
        launch = self.comment(77, 2, f"review\n<!-- factory-dependabot-launch:v1:{self.sha}:1 -->")
        review = self.comment(COPILOT, 3, "> quoted\nFactory major review complete.")
        history = [dict(event="labeled", label={"name": MAJOR}, actor={"id": BOT}, id=1, created_at="1")]
        def actions(rows, events=history):
            return plan("major", self.sha, {MAJOR}, rows, events, 77)
        for bad in ([receipt, review], [receipt, launch, review | {"updated_at": "4"}],
                    [receipt, launch, review | {"user": {"id": BOT}}],
                    [receipt, launch, review | {"body": "> Factory major review complete."}]):
            self.assertNotIn(("add", READY), actions(bad))
        rows = [receipt, launch, review]
        self.assertIn(("add", READY), actions(rows))
        self.assertFalse(actions(rows, [history[0] | {"created_at": "4"}]))
        ready = self.comment(BOT, 4, f"<!-- factory-dependabot-ready:v2:{self.sha} -->")
        self.assertFalse(plan("major", self.sha, {READY}, rows + [ready], history, 77))

    def test_firebase_waits_for_owner_rocket_on_one_card_then_follows_major_review(self):
        hold = dict(event="labeled", label={"name": DECIDE}, actor={"id": BOT}, id=1, created_at="1")
        self.assertEqual(plan("firebase", self.sha, set(), [], [], 77), [("add", DECIDE), ("card", self.sha)])
        self.assertEqual(plan("firebase", self.sha, {DECIDE}, [], [hold], 77, None, True), [])
        # 🎉 answers the ask (owner 2026-12-22): off the needs:decision filter, PR blocked.
        self.assertEqual(plan("firebase", self.sha, {DECIDE}, [], [hold], 77, "B", True),
                         [("remove", DECIDE), ("add", "factory:blocked")])
        approved = plan("firebase", self.sha, {DECIDE}, [], [hold], 77, "A", True)
        self.assertEqual(approved, [("remove", DECIDE), ("add", MAJOR), ("comment", f"<!-- factory-dependabot-major:v1:{self.sha} -->")])
        self.assertEqual(plan("firebase", self.sha, {DECIDE}, [], [hold | {"actor": {"id": 77}}], 77, "A", True), [])
        rows = [self.comment(BOT, 1, f"<!-- factory-dependabot-major:v1:{self.sha} -->"),
                self.comment(77, 2, f"<!-- factory-dependabot-launch:v1:{self.sha}:1 -->"),
                self.comment(COPILOT, 3, "Factory major review complete.")]
        holds = [dict(event="labeled", label={"name": MAJOR}, actor={"id": BOT}, id=2, created_at="2")]
        self.assertEqual(plan("firebase", self.sha, {MAJOR}, rows, holds, 77),
                         [("remove", MAJOR), ("comment", f"<!-- factory-dependabot-ready:v2:{self.sha} -->"), ("add", READY)])

    def test_card_vote_is_latest_owner_emoji_after_the_card(self):
        card = {"created_at": "2"}
        def react(user, day, content):
            return {"user": {"id": user}, "created_at": str(day), "content": content}
        self.assertIsNone(vote([react(77, 1, "rocket"), react(78, 3, "rocket"), react(77, 3, "heart")], card, 77))
        self.assertEqual(vote([react(77, 3, "hooray"), react(77, 4, "rocket")], card, 77), "A")
        self.assertIsNone(vote([react(77, 4, "hooray"), react(77, 4, "rocket")], card, 77))


if __name__ == "__main__":
    unittest.main()
