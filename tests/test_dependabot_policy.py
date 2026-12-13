import unittest

from scripts.factory.dependabot_policy import BOT, COPILOT, DECIDE, MAJOR, READY, classify, plan, reconcile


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

    def test_firebase_needs_owner_before_review(self):
        receipt = self.comment(BOT, 1, f"brief\n<!-- factory-dependabot-decision:v1:{self.sha} -->")
        vote = self.comment(77, 2, "/decide A")
        hold = dict(event="labeled", label={"name": DECIDE}, actor={"id": BOT}, id=1, created_at="1")
        for user in (77, 78):
            writes = plan("firebase", self.sha, {DECIDE}, [receipt, vote], [hold], user)
            self.assertEqual(("remove", DECIDE) in writes, user == 77)
            self.assertEqual(("add", MAJOR) in writes, user == 77)
            self.assertNotIn(("add", READY), writes)

    def test_review_permission_cannot_accept_firebase_upgrade(self):
        sha = self.sha
        rows = [self.comment(BOT, 1, f"brief\n<!-- factory-dependabot-decision:v1:{sha} -->"),
                self.comment(77, 2, "/decide A"),
                self.comment(BOT, 3, f"<!-- factory-dependabot-major:v1:{sha} -->"),
                self.comment(77, 4, f"<!-- factory-dependabot-launch:v1:{sha}:1 -->"),
                self.comment(COPILOT, 5, "Factory major review complete.")]
        holds = [dict(event="labeled", label={"name": label}, actor={"id": BOT}, id=i, created_at=str(i))
                 for i, label in ((3, MAJOR), (6, DECIDE))]
        def actions(comments):
            return plan("firebase", sha, {MAJOR, DECIDE}, comments, holds, 77)
        [(action, prompt)] = actions(rows)
        self.assertEqual(action, "comment")
        self.assertIn(f"/accept {sha}", prompt)
        rows.append(self.comment(BOT, 6, prompt))
        for author, day, body in [(77, 5, f"/accept {sha}"), (77, 7, "/decide A"),
                                  (77, 7, "/accept " + "b" * 40), (123, 7, f"/accept {sha}"),
                                  (77, 7, f"/defer {sha}")]:
            self.assertFalse(actions(rows + [self.comment(author, day, body)]))
        self.assertIn(("add", READY), actions(rows + [self.comment(77, 7, f"/accept {sha}")]))
