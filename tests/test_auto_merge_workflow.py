from datetime import datetime, timedelta, timezone
import json
import os
import re
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from scripts.factory import admission as a
from tests.factory_fixtures import FAILED_SESSION, RESTARTED, SUCCEEDED
from tests.test_assignment_isolation import WORKFLOWS, load_workflow

NOW = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

REVIEW_GATE = a.review_gate
DELIVERY_GATE = a.delivery_gate
CHECK_RUNS = a.check_runs
REQUEST_MARK = "<!-- factory-review-requested:v1:" + "a" * 40 + " -->"


class AdmissionTests(unittest.TestCase):
    head, base, repo = "a" * 40, "b" * 40, "example/factory"

    def setUp(self):
        a.repo, a.allowed = self.repo, ["maintainer"]
        self.q = dict(id="PR", headRefOid=self.head, isMergeQueueEnabled=True, mergeQueueEntry=None,
                      autoMergeRequest=None, timelineItems={"nodes": []})
        self.p = dict(number=7, state="open", draft=False, title="", labels=[], assignees=[], changed_files=2,
                      head=dict(sha=self.head, ref="feat/sample", repo={"full_name": self.repo}),
                      base=dict(sha=self.base, ref="main"), user=dict(id=1, type="User", login="maintainer"))
        self.comments, self.writes, self.files, self.closes = [], [], [], []
        self.timelines, self.issue_comments, self.issues, self.group_runs, self.group_jobs = {}, {}, {}, [], {}
        self.enterContext(patch.dict(os.environ, FACTORY_APP_ID="123"))
        for key, value in dict(queue=lambda _: self.q, api=self.api, check_runs=lambda _: [],
                               gh=self.gh, required=lambda _: [{"state": "SUCCESS", "name": "ci-core"}],
                               queue_rules=lambda: [{"context": "ci-core"}], review_gate=lambda *_: None,
                               delivery_gate=lambda *_: ([], [], False)).items():
            self.enterContext(patch.object(a, key, value))

    def api(self, path, **_):
        if path == "pulls/7":
            return self.p
        if path.startswith("issues/7/comments?"):
            return self.comments
        if path.startswith("pulls/7/files?"):
            return self.files
        if path.startswith("issues/") and "/timeline?" in path:
            return self.timelines.get(int(path.split("/")[1]), [])
        if path.startswith("issues/") and "/comments?" in path:
            self.assertNotEqual(path.split("/")[1], "147")
            return self.issue_comments.get(int(path.split("/")[1]), [])
        if path.startswith("issues?state=open&labels=factory%3Adesign&"):  # Open design tasks (ADR 0020).
            return []
        if path.startswith("actions/runs?head_sha="):  # Merge group CI run (requeue_infra).
            return {"workflow_runs": list(self.group_runs)}
        if path.startswith("actions/runs/") and "/jobs?" in path:
            return {"jobs": list(self.group_jobs.get("jobs", ())), "total_count": len(self.group_jobs.get("jobs", ()))}
        if path.startswith("check-runs/") and "/annotations" in path:
            return list(self.group_jobs.get("notes", ()))
        if re.fullmatch(r"issues/[1-9]\d*", path):  # Design gate reads each Fixes target (ADR 0020).
            n = int(path.split("/")[1])
            return self.issues.get(n, {"number": n, "state": "open", "labels": [], "user": {"id": 1}, "body": ""})
        self.fail(path)

    def gh(self, *args):
        if args[:2] == ("api", "graphql"):
            self.assertIn("dequeuePullRequest", args[3])
            self.q["mergeQueueEntry"] = None
            self.writes.append("dequeue")
        elif "--disable-auto" in args:
            self.q["autoMergeRequest"] = None
            self.writes.append("disarm")
        elif args[:2] == ("pr", "ready"):
            self.p["draft"] = False
            self.writes.append("ready")
        elif args == ("pr", "view", "7", "--repo", self.repo, "--json", "closingIssuesReferences"):
            owner, name = self.repo.split("/")
            return json.dumps({"closingIssuesReferences": [
                {"number": n, "repository": {"owner": {"login": o or owner}, "name": name}} for n, o in self.closes]})
        else:
            self.assertEqual(args, ("pr", "merge", "7", "--repo", self.repo, "--auto", "--match-head-commit", self.head))
            self.q["mergeQueueEntry"] = {"id": "Q"}
            self.writes.append("enqueue")

    def test_a_pr_that_merged_while_it_was_checked_is_no_error(self):
        # Run 52691297623: #902 merged 06:02:24Z, its check failed at 06:02:27Z and the job went red.
        def main(*after):
            reads = iter(after)
            def api(path, **_):
                if path.startswith("pulls?state=open"):
                    return [self.p | {"number": 6}, self.p]
                state = next(reads)
                if state is None:
                    raise RuntimeError("GitHub operation failed")
                return self.p | {"state": state}
            def reconcile(n):
                if n == 7:
                    raise RuntimeError("GitHub operation failed")
            with tempfile.TemporaryDirectory() as folder, patch.object(a, "api", api), patch.object(a, "settle"), \
                    patch.object(a, "reconcile", reconcile), patch.object(a, "issue_token", "", create=True), \
                    patch.dict(os.environ, GH_REPO=self.repo, ALLOWED_AUTHORS='["maintainer"]', GH_TOKEN="x", ISSUE_TOKEN="x",
                               GITHUB_OUTPUT=os.path.join(folder, "out")):
                try:
                    a.main()
                    failed = None
                except SystemExit as error:
                    failed = str(error)
                with open(os.environ["GITHUB_OUTPUT"], encoding="utf-8") as out:
                    return failed, out.read()
        self.assertEqual(main("closed"), (None, "reasons=\n"))
        for state in ("open", None):  # Still open, or unreadable: a real error stays red.
            self.assertEqual(main(state), ("Could not reconcile PRs: 7", "reasons=7:merge_error\n"))

    def test_green_duplicate_wake_and_hold_withdrawal(self):
        a.reconcile(7)
        a.reconcile(7)
        self.assertEqual(self.writes, ["enqueue"])
        self.q["autoMergeRequest"] = {}
        self.p["labels"] = [{"name": "factory:halt"}]
        a.reconcile(7)
        self.assertEqual(self.writes, ["enqueue", "dequeue", "disarm"])

    def test_merge_closes_only_the_issues_on_fixes_lines(self):
        # #323: "First candidates once their blockers close: #292 + #299" closed #292 on merge.
        hold = f"closing_mismatch:{self.head}:{self.base}"
        for body, closes, reason in (
            ("Factory change.", [(292, None)], hold),              # Factory-only PR closes nothing.
            ("Factory change.", [], None),
            ("Today fix.\n\nFixes #4", [(4, None)], None),
            ("Today fix.\n\nFixes #4\nFixes #5", [(4, None), (5, None)], None),  # Batched ideas.
            ("Today fix.\n\nFixes #4", [(4, None), (292, None)], hold),
            ("Fixes #4", [(4, "elsewhere")], hold),               # Same number, other repository.
            ("Today fix, fixes #4.", [(4, None)], hold),         # Prose, not a Fixes line.
            ("Such a line: `Fixes #4`.", [(4, None)], hold),     # GitHub reads code marks too (#755 held itself).
            ("Fixes #4. The plan's one-word fix.", [(4, None)], None),  # #749 waited 50 minutes on this line.
            ("Fixes #4. This also closes #5.", [(4, None), (5, None)], hold),
            ("First candidates once their blockers close: #292 + #299", [(292, None)], hold),
        ):
            with self.subTest(body=body, closes=closes), patch.object(a, "local_idea", return_value=False), \
                    patch.object(a, "held_note"):
                self.p["body"], self.closes = body, closes
                self.writes.clear()
                self.q["mergeQueueEntry"] = None
                self.assertEqual(a.reconcile(7), reason)
                self.assertEqual(self.writes, [] if reason else ["enqueue"])
                if reason:
                    self.assertEqual(a.public_reason(self.p, reason), reason)

    def test_a_held_local_pr_gets_one_note_per_version_and_reason(self):
        # #749: 50 minutes on its closing line, then 100 on an `inconclusive` delivery, and nothing on the pull request.
        posted = []
        def write(path, method, data):
            posted.append(data["body"])
            self.comments.append({"user": {"id": 41898282}, "body": data["body"]})
        self.p["body"], self.closes = "Now closes #4.", [(4, None)]
        with patch.object(a, "issue_write", write), patch.object(a, "local_idea", return_value=True), \
                patch.object(a, "green", return_value=True), patch.object(a, "finished", return_value=True), \
                patch.object(a, "delivery_gate", return_value=([4], [], False)):
            copilot = {"user": {"id": 198982749, "type": "Bot", "login": "Copilot"}}
            for change in ({"draft": True}, copilot | {"labels": [{"name": "factory:design"}]}):
                with patch.dict(self.p, change):
                    self.assertEqual(a.reconcile(7), f"closing_mismatch:{self.head}:{self.base}")
            self.assertEqual(posted, [])  # A draft isn't waiting yet; a design gets its rounds from Copilot.
            with patch.dict(self.p, copilot | {"draft": True}):  # Handed to Copilot by hand: a person moves it on (ADR 0026).
                self.assertEqual(a.reconcile(7), f"closing_mismatch:{self.head}:{self.base}")
            self.assertEqual(len(posted), 1)
            posted.clear(), self.comments.clear()
            for _ in range(2):
                self.assertEqual(a.reconcile(7), f"closing_mismatch:{self.head}:{self.base}")
            self.p["body"] = "Fixes #4"
            for _ in range(2):
                self.assertEqual(a.reconcile(7), f"partial_delivery:{self.head}:{self.base}")
        self.assertEqual([body.splitlines()[-1] for body in posted],
                         [a.HELD.format(self.head, code) for code in ("closing_mismatch", "partial_delivery")])
        self.assertIn("differ on #4. Give every issue", posted[0])
        self.assertIn("merging would close #4, but", posted[1])
        self.assertIn("Change `Fixes` to `Part of`", posted[1])

    def test_design_pr_holds_until_the_owner_approves_and_asks_to_finalize(self):
        # Owner 2026-12-21 (ADR 0020): a designer docs PR never merges on green alone.
        bot = {"id": 41898282, "login": "github-actions[bot]"}
        self.issues[11] = {"number": 11, "state": "open", "user": bot, "labels": [{"name": "factory:design"}],
                           "body": "Designer task.\n\n<!-- factory-design:v1:10 -->"}
        self.issues[10] = {"number": 10, "state": "open", "user": {"id": 1}, "labels": [{"name": "design:iterating"}],
                           "body": ""}
        self.files = [{"filename": "docs/design/mockups/next-feed/r1/round.json", "status": "added"}]
        self.p["body"], self.closes = "Design round 1.\n\nFixes #11", [(11, None)]
        hold = f"design_open:{self.head}:{self.base}"
        self.assertEqual(a.reconcile(7), hold)
        self.assertEqual(a.public_reason(self.p, hold), hold)
        self.assertEqual(self.writes, [])
        self.issues[10]["labels"] = [{"name": "design:approved"}]
        # Finalize request must match the idea's newest receipt (a later owner pick supersedes a factory pick).
        self.issue_comments[10] = [{"id": 6, "user": bot, "created_at": "t", "updated_at": "t",
                                    "body": "Approved.\n\n<!-- factory-design-approved:v1:10:1:2:c5 -->"}]
        self.comments = [{"user": {"login": "kivarsha"}, "created_at": "t", "updated_at": "t",
                          "body": "@copilot Finalize.\n\n<!-- factory-design-final:v1:10:1:2:c5 -->"}]
        with patch.dict(os.environ, FACTORY_OWNER_LOGIN="kivarsha"):
            self.assertEqual(a.reconcile(7), hold)  # Not yet bound by the design job.
        self.comments.append({"user": bot, "created_at": "t", "updated_at": "t",
                              "body": "Designer PR for #10.\n\n<!-- factory-design-pr:v1:11:10 -->"})
        with patch.dict(os.environ, FACTORY_OWNER_LOGIN="kivarsha"), patch.object(a, "local_idea", return_value=False):
            self.assertIsNone(a.reconcile(7))
        self.assertEqual(self.writes, ["enqueue"])

    def test_batch_pr_names_every_open_partner_on_its_own_line(self):
        # #352 (host #299 + partner #346) merged with `Fixes #299` only; #346 would have re-entered FIFO.
        hold = f"batch_incomplete:{self.head}:{self.base}"
        def mention(n, state="open", repo=None, pr=False, labels=("plan:posted",)):
            issue = {"number": n, "state": state, "repository": {"full_name": repo or self.repo},
                     "labels": [{"name": label} for label in labels]}
            return {"event": "cross-referenced", "source": {"issue": issue | ({"pull_request": {}} if pr else {})}}
        marker = "Batched into #299's Copilot task (factory).\n\n<!-- factory-batch:v1:299 -->"
        owner = {"user": {"login": "kivarsha"}, "created_at": "t", "updated_at": "t", "body": marker}
        self.timelines = {299: [mention(346), mention(352, pr=True), mention(8, repo="other/repo"), mention(9),
                                mention(147, labels=())]}  # Status issue: never read.
        self.issue_comments = {346: [owner], 9: [owner | {"user": {"login": "someone"}}]}
        self.enterContext(patch.dict(os.environ, FACTORY_OWNER_LOGIN="kivarsha"))
        for body, closes, reason in (
            ("Fixes #299", [(299, None)], hold),
            ("Fixes #299\nFixes #346", [(299, None), (346, None)], None),
            ("Fixes #299\nPart of #346", [(299, None)], None),          # Undelivered partner stays open.
            ("Fixes #4", [(4, None)], None),                             # Not a batch.
            ("Factory change.", [], None),
        ):
            with self.subTest(body=body), patch.object(a, "local_idea", return_value=False), \
                    patch.object(a, "held_note") as note:
                self.p["body"], self.closes = body, closes
                self.writes.clear()
                self.q["mergeQueueEntry"] = None
                self.assertEqual(a.reconcile(7), reason)
                self.assertEqual([c.args[2:] for c in note.call_args_list], [("batch_incomplete", ["#346"])] if reason else [])
                if reason:
                    self.assertEqual(a.public_reason(self.p, reason), reason)
        self.enterContext(patch.object(a, "local_idea", return_value=False))
        self.timelines[299] = [mention(346, state="closed")]                 # Closed by hand (#346): no hold.
        self.p["body"], self.closes = "Fixes #299", [(299, None)]
        self.q["mergeQueueEntry"] = None
        self.assertIsNone(a.reconcile(7))
        owner_edited = owner | {"updated_at": "later"}
        self.timelines[299], self.issue_comments[346] = [mention(346)], [owner_edited]
        self.q["mergeQueueEntry"] = None
        self.assertIsNone(a.reconcile(7))                                    # Edited marker binds nothing.
        # Coordinator 2026-12-23 (#602 lacked #569): a Copilot PR says so too, once per head.
        posted = []
        def write(path, method, body):
            posted.append(body["body"])
            self.comments.append({"user": {"id": 41898282}, "created_at": "t", "updated_at": "t", "body": body["body"]})
        self.issue_comments[346] = [owner]
        self.p["user"] = {"id": 198982749, "type": "Bot", "login": "Copilot"}
        with patch.object(a, "issue_write", write), patch.object(a, "finished", return_value=True):
            for _ in range(2):
                self.assertEqual(a.reconcile(7), hold)
        [note] = posted
        self.assertTrue(note.startswith("Held: the description doesn't name #346") and note.endswith(a.HELD.format(self.head, "batch_incomplete")))

    def delivery(self, comments, body="Core gate.\n\n<!-- START COPILOT CODING AGENT SUFFIX -->\n\n- Fixes #596\n",
                 closes=((596, None),), commits=("Add Core gate",), managed=True, sweeps=1, linked=(),
                 refuse=False, ci=None):
        """One PR through the delivery gate (coordinator 2026-12-23). `linked`: Development links (Copilot's own),
        which survive body edits, as on GitHub (#613). `ci`: "pending", or when required checks went green (default:
        green long ago). Returns (reasons, posts, patches, asks); unlinks in self.unlinked."""
        linked, self.unlinked = set(linked), []
        bot = {"id": 41898282}
        self.comments, self.p["body"], self.closes = list(comments), body, list(closes)
        if managed:
            self.p["user"] = {"id": 198982749, "type": "Bot", "login": "Copilot"}
        posts, patches, asks, reasons = [], [], [], []
        def write(path, method, payload):
            posts.append(payload["body"])
            self.comments.append(dict(user=bot, created_at=NOW, updated_at=NOW, body=payload["body"]))
        def request(repo, n, head, write):
            asks.append(head)
            self.comments.append(dict(user=bot, created_at=NOW, updated_at=NOW, body=a.review.REQUEST.format(head)))
        gh, api = self.gh, self.api
        def fake_gh(*args, issue=False):
            if args[:3] == ("api", "--method", "PATCH"):
                patches.append(args[-1].removeprefix("body="))
                self.p["body"] = patches[-1]
                self.closes = [c for c in self.closes if f"- Fixes #{c[0]}" in patches[-1] or c[0] in linked]
                return "{}"
            if args[:2] == ("api", "graphql") and "removeCloseIssueReferences" in args[3]:
                self.assertTrue(issue)  # Actions token: issues + pull-requests write.
                if refuse:
                    raise RuntimeError("GitHub operation failed")
                number = int(args[5].removeprefix("issue=I"))
                self.unlinked.append(number)
                linked.discard(number)
                self.closes = [c for c in self.closes if c[0] != number]
                return "{}"
            if args[:2] == ("api", "graphql") and "userLinkedOnly:true" in args[3]:
                nodes = [{"id": f"I{c[0]}", "number": c[0], "repository": {"nameWithOwner": c[1] or self.repo}}
                         for c in self.closes if c[0] in linked]
                return json.dumps({"data": {"repository": {"pullRequest": {
                    "id": "PR7", "closingIssuesReferences": {"nodes": nodes}}}}})
            return gh(*args)
        def fake_api(path, **kw):
            if path.startswith("pulls/7/commits?"):
                return [{"commit": {"message": m}} for m in commits]
            return api(path, **kw)
        with patch.object(a, "finished", return_value=True), patch.object(a, "issue_write", write), \
                patch.object(a, "delivery_gate", DELIVERY_GATE), \
                patch.object(a, "gh", fake_gh), patch.object(a, "api", fake_api), patch.object(a.review, "request", request), \
                patch.object(a, "green", return_value=ci != "pending"), \
                patch.object(a, "check_runs", lambda _: [{"name": "ci-core", "app": {"id": 15368}, "conclusion": "success", "completed_at": ci}] if ci and ci != "pending" else []), \
                patch.object(a, "link_screenshots"), patch.object(a, "local_idea", return_value=not managed):
            for _ in range(sweeps):
                self.q["mergeQueueEntry"] = None
                reasons.append(a.reconcile(7))
        return reasons, posts, patches, asks

    def verdict(self, delivery=None, bullet="Add the missing test.", head=None):
        lines = f"\n\nDelivery:\n- {delivery}" if delivery else ""
        body = (f"Factory review (v1) {head or self.head}\n\nVerdict: must-fix\n\nMust-fix:\n- {bullet}\n\n"
                f"Nits:\n- none{lines}\n")
        return dict(user={"id": 41898282}, created_at=NOW, updated_at=NOW, body=body)

    def test_delivery_gate_replays(self):
        held, waiting = f"partial_delivery:{self.head}:{self.base}", f"review_waiting:{self.head}:{self.base}"
        demoted = "Core gate.\n\n<!-- START COPILOT CODING AGENT SUFFIX -->\n\n- Part of #596\n"
        bot, old = {"id": 41898282}, "2026-12-23T01:00:00Z"
        def note(body, at=NOW):
            return dict(user=bot, created_at=at, updated_at=at, body=body)
        fixed = dict(user={"login": "kivarsha"}, created_at=NOW, updated_at=NOW, body="<!-- factory-review-fix:v1:x -->")
        with patch.dict(os.environ, FACTORY_OWNER_LOGIN="kivarsha"):
            # Positive control: a full review of this head says complete → closes on merge, nothing written.
            self.assertEqual(self.delivery([self.verdict("#596: complete")]), ([None], [], [], []))
            # Scope deletion after a complete head (coordinator 2026-12-23): a new head is unconfirmed → one
            # re-review, waiting; its `partial` → demote; next sweep admits.
            earlier = self.verdict("#596: complete", head="c" * 40)
            reasons, posts, patches, asks = self.delivery([earlier, fixed], sweeps=2)
            self.assertEqual((reasons, asks, patches), ([waiting, waiting], [self.head], []))
            reasons, _, patches, _ = self.delivery(self.comments + [self.verdict("#596: partial")], sweeps=2)
            self.assertEqual((reasons, patches), ([held, None], [demoted]))
            # Omission: the verdict came from a review whose plan or source criteria were cut or unverified
            # (head-bound partial marker) → not confirmation, even when it says complete.
            partial = note(a.review.PARTIAL_MARK.format(self.head))
            self.assertEqual(self.delivery([self.verdict("#596: complete"), partial])[2], [demoted])
            # #613/#596 legacy verdict for this head, no Delivery: one re-check; still none after the wait → the
            # numbered `Part of #596` bullet demotes.
            legacy = self.verdict(bullet="Deliver the rest, or use `Part of #596`.")
            reasons, posts, patches, asks = self.delivery([legacy], sweeps=2)
            self.assertEqual((reasons, posts, asks), ([waiting, waiting], [f"<!-- factory-delivery-recheck:v1:{self.head} -->"],
                                                      [self.head]))
            stale = [legacy, note(f"<!-- factory-delivery-recheck:v1:{self.head} -->", old)]
            self.assertEqual(self.delivery(stale)[2], [demoted])
            # #587/#566: a commit message (or the builder's own text) still closes → no edit, held with the way out.
            last = a.HELD.format(self.head, "partial_delivery")
            for change in ({"commits": ("Fixes #596 core",)}, {"body": "Fixes #596\n" + demoted.replace("Part of", "Fixes")}):
                reasons, posts, patches, _ = self.delivery([self.verdict("#596: partial")], **change)
                self.assertEqual((reasons, patches, [post.splitlines()[-1] for post in posts]), ([held], [], [last]))
            # #605/#573: literal `Part of #N` after its re-check wait → hold only, one note, never an edit.
            vague = [self.verdict(bullet="The description says `Fixes #596`, not `Part of #N`."),
                     dict(user=bot, created_at=old, updated_at=old, body=f"<!-- factory-delivery-recheck:v1:{self.head} -->")]
            reasons, posts, patches, _ = self.delivery(vague, sweeps=2)
            self.assertEqual((reasons, patches, len(posts)), ([held, held], [], 1))
            # Inconclusive or unlisted → hold only.
            for state in ("#596: inconclusive", "#9: complete"):
                self.assertEqual(self.delivery([self.verdict(state)])[2], [])
            # Missing verdict: critic failed for this head → never auto-complete; Copilot's code may still merge.
            failed = note(f"Build critic gave no usable verdict.\n\n<!-- factory-review-failed:v1:{self.head} -->")
            asked = note(a.review.REQUEST.format(self.head))
            self.assertEqual(self.delivery([asked, failed])[2], [demoted])
            # A local PR can't be edited by the App: its closer stays held until its author changes it.
            self.p["user"] = {"id": 1, "type": "User", "login": "maintainer"}
            self.assertEqual(self.delivery([asked, failed], body="Fixes #596", managed=False)[0], [held])
            self.assertEqual(self.delivery([asked, failed], body="Part of #596", closes=(), managed=False)[0], [None])

    def test_bound_design_task_skips_delivery_and_closes_only_its_task(self):
        # #661 at 4924c19d (task #660, idea #657): `Delivery: #660: inconclusive` demoted `Fixes #660`; design.gate
        # then held it as design_scope on every wake and it kept a build seat (coordinator 2026-12-24). Astra on #675:
        # a bound design PR closes exactly its task, live, at ready and at the queue check (ADR 0020).
        bot = {"id": 41898282}
        self.issues[660] = {"number": 660, "state": "open", "user": bot, "labels": [{"name": "factory:design"}],
                            "body": "Designer task.\n\n<!-- factory-design:v1:657 -->"}
        self.issues[657] = {"number": 657, "state": "open", "user": {"id": 1}, "labels": [{"name": "design:approved"}]}
        self.issue_comments[657] = [{"id": 6, "user": bot, "created_at": "t", "updated_at": "t",
                                     "body": "Approved.\n\n<!-- factory-design-approved:v1:657:1:1:c5 -->"}]
        self.files = [{"filename": "docs/design/erase-addendum.md", "status": "added"}]
        bind = dict(user=bot, created_at=NOW, updated_at=NOW,
                    body="Designer PR.\n\n<!-- factory-design-pr:v1:660:657 -->")
        final = dict(user={"login": "kivarsha"}, created_at=NOW, updated_at=NOW,
                     body="@copilot Finalize.\n\n<!-- factory-design-final:v1:657:1:1:c5 -->")
        partial = dict(user=bot, created_at=NOW, updated_at=NOW, body=a.review.PARTIAL_MARK.format(self.head))
        body = "Design.\n\n<!-- START COPILOT CODING AGENT SUFFIX -->\n\n- Fixes #660\n"
        scope = f"design_scope:{self.head}:{self.base}"
        removal = a.removal_gate
        def idea():
            self.p["body"] += "Fixes #657\n"
        races = (lambda: (idea(), self.closes.append((657, None))),  # `Fixes #657` after the gates, same SHA.
                 idea,                                                # Same, GraphQL still reports only #660.
                 lambda: self.issues[660].update(labels=[]))          # Task lost `factory:design`.
        with patch.dict(os.environ, FACTORY_OWNER_LOGIN="kivarsha"):
            reasons = self.delivery([bind, final, self.verdict("#660: inconclusive"), partial], body=body,
                                    closes=((660, None),))
            self.assertEqual((reasons, self.writes[-1:]), (([None], [], [], []), ["enqueue"]))
            for race in races:
                with patch.object(a, "removal_gate", lambda *args, race=race: (race(), removal(*args))[1]):
                    self.assertEqual(self.delivery([bind, final, self.verdict("#660: inconclusive")], body=body,
                                                   closes=((660, None),))[0], [scope])
            self.issues[660]["labels"] = [{"name": "factory:design"}]
            def late(*args):  # Same, after the enqueue: withdrawn.
                out = enqueue(*args)
                if "--auto" in args:
                    self.closes.append((657, None))
                return out
            enqueue, self.gh = self.gh, late
            self.assertEqual((self.delivery([bind, final], body=body, closes=((660, None),))[0], self.writes[-2:]),
                             (["stale_revision"], ["enqueue", "dequeue"]))
            del self.gh
            # `Part of #657` with a surviving Development link, read after `#657: complete`, before the partial
            # marker (#672 on #673).
            early = [bind, final, self.verdict("#657: complete")]
            self.assertEqual(self.delivery(early, body=body + "- Part of #657\n", linked=(657,),
                                           closes=((660, None), (657, None)))[0], [scope])
            # Without the bot's binding, naming the task proves nothing: held.
            self.assertEqual(self.delivery([final, partial], body=body, closes=((660, None),))[0],
                             [f"design_open:{self.head}:{self.base}"])

    def test_delivery_acts_on_final_evidence(self):
        # #631/#626 (coordinator 2026-12-23): the critic judged at 09:46Z while the Mac shards (captures) were queued,
        # said partial, and admission demoted and asked Copilot before the evidence existed.
        held, waiting = f"partial_delivery:{self.head}:{self.base}", f"review_waiting:{self.head}:{self.base}"
        demoted = "Core gate.\n\n<!-- START COPILOT CODING AGENT SUFFIX -->\n\n- Part of #596\n"
        early = self.verdict("#596: partial") | {"created_at": "2026-12-23T09:46:16Z", "updated_at": "2026-12-23T09:46:16Z"}
        green = "2026-12-23T10:20:00Z"
        with patch.dict(os.environ, FACTORY_OWNER_LOGIN="kivarsha"):
            # CI still running: wait (checks_waiting), no demotion, no Copilot round.
            reasons, posts, patches, asks = self.delivery([early], ci="pending", sweeps=2)
            self.assertEqual((reasons, posts, patches, asks),
                             ([f"checks_waiting:{self.head}:{self.base}"] * 2, [], [], []))
            # Green after the verdict: one re-review of this head, then wait; repeated sweeps ask nothing more.
            reasons, posts, patches, asks = self.delivery([early], ci=green, sweeps=2)
            self.assertEqual((reasons, posts, patches, asks),
                             ([waiting, waiting], [f"<!-- factory-delivery-final:v1:{self.head} -->"], [], [self.head]))
            # The re-review on the captures decides: complete closes; still partial demotes.
            final = self.comments
            self.assertEqual(self.delivery(final + [self.verdict("#596: complete")], ci=green), ([None], [], [], []))
            self.assertEqual(self.delivery(final + [self.verdict("#596: partial")], ci=green)[:3:2], ([held], [demoted]))
            # A verdict given after green CI already saw the evidence: act at once (positive control).
            self.assertEqual(self.delivery([self.verdict("#596: partial")], ci="2026-12-23T09:00:00Z")[:3:2],
                             ([held], [demoted]))
            # Re-review lost (critic failed, or 30 min passed): the old verdict acts; never a second re-review.
            failed = dict(user={"id": 41898282}, created_at=NOW, updated_at=NOW,
                          body=f"No verdict.\n\n<!-- factory-review-failed:v1:{self.head} -->")
            reasons, posts, patches, asks = self.delivery(final + [failed], ci=green)
            self.assertEqual((reasons, patches, asks), ([held], [demoted], []))
            late = (datetime.now(timezone.utc) - a.review.WAIT - timedelta(minutes=1)).strftime("%Y-%m-%dT%H:%M:%SZ")
            stale = [early, dict(user={"id": 41898282}, created_at=late, updated_at=late,
                                 body=f"<!-- factory-delivery-final:v1:{self.head} -->")]
            self.assertEqual(self.delivery(stale, ci=green)[:3:2], ([held], [demoted]))

    def test_demotion_removes_copilots_development_link_and_keeps_others(self):
        # #613/#596, #612/#524, #605/#573 (coordinator 2026-12-23, 09:59Z): bodies read `Part of`, yet Copilot's
        # Development link still closed each idea; closing_mismatch then held them before the delivery gate.
        held = f"partial_delivery:{self.head}:{self.base}"
        demoted = "Core gate.\n\n<!-- START COPILOT CODING AGENT SUFFIX -->\n\n- Part of #596\n"
        partial = self.verdict("#596: partial")
        receipt = f"<!-- factory-closing-demoted:v1:{self.head}:596 -->"
        with patch.dict(os.environ, FACTORY_OWNER_LOGIN="kivarsha"):
            # Stranded body (already `Part of`): unlink only, no body edit, receipt; next sweep admits.
            reasons, posts, patches, _ = self.delivery([partial], body=demoted, linked=(596,), sweeps=2)
            self.assertEqual((reasons, patches, self.unlinked, self.closes), ([held, None], [], [596], []))
            self.assertTrue(posts[0].startswith("#596 no longer closes on merge") and posts[0].endswith(receipt))
            # Fresh `Fixes` line + link: edit, then unlink. A batch partner's own link (#569) stays.
            reasons, posts, patches, _ = self.delivery(
                [partial], closes=((596, None), (569, None)), linked=(596, 569),
                body="Core gate.\n\n<!-- START COPILOT CODING AGENT SUFFIX -->\n\n- Fixes #596\n- Fixes #569\n")
            self.assertEqual((reasons, self.unlinked, self.closes), ([held], [596], [(569, None)]))
            self.assertEqual(patches[-1].split("SUFFIX -->")[1], "\n\n- Part of #596\n- Fixes #569\n")
            # GitHub refuses: one specific note per head, no Copilot round, the hold stays.
            reasons, posts, _, _ = self.delivery([partial], body=demoted, linked=(596,), refuse=True, sweeps=2)
            self.assertEqual((reasons, self.closes, len(posts)), ([held, held], [(596, None)], 1))
            self.assertTrue(posts[0].endswith(f"<!-- factory-closing-link:v1:{self.head}:596 -->"))

    def test_a_hand_written_part_of_line_drops_copilots_link_too(self):
        # #714 2026-12-26: `Fixes` became `Part of` by hand, the link stayed, and it waited 22 minutes without a word.
        hold, body = f"closing_mismatch:{self.head}:{self.base}", "Repeat the last bottle.\n\nPart of #596"
        with patch.dict(os.environ, FACTORY_OWNER_LOGIN="kivarsha"):
            reasons, posts, patches, _ = self.delivery([], body=body, linked=(596,), sweeps=2)
            self.assertEqual((reasons, patches, self.unlinked, self.closes), ([None, None], [], [596], []))
            [receipt] = posts
            self.assertTrue(receipt.startswith("#596 no longer closes on merge: the description says `Part of`"))
            # Another idea's link stays and still holds; so does a keyword that closes #596, whatever the line says.
            self.assertEqual(self.delivery([], body=body, closes=((596, None), (569, None)), linked=(596, 569))[0], [hold])
            self.assertEqual((self.unlinked, self.closes), ([596], [(569, None)]))
            reasons, [note], *_ = self.delivery([], body=body + "\n\nThis closes #596.")
            self.assertEqual((reasons, note.splitlines()[-1]), ([hold], a.HELD.format(self.head, "closing_mismatch")))
            # GitHub refuses: one note, still held. A person's own pull request keeps its links.
            reasons, posts, _, _ = self.delivery([], body=body, linked=(596,), refuse=True, sweeps=2)
            self.assertEqual((reasons, ["refused to remove" in post for post in posts]), ([hold, hold], [True, False]))  # And what holds it.
        with patch.dict(os.environ, FACTORY_OWNER_LOGIN="kivarsha"), patch.dict(
                self.p, user={"id": 1, "type": "User", "login": "maintainer"}):
            self.assertEqual((self.delivery([], body=body, linked=(596,), managed=False)[0], self.unlinked), ([hold], []))

    def test_main_failure_hold_updates_the_branch_once_after_its_fix_merges(self):
        # #552/#553 (coordinator 2026-12-23): a re-run reuses the old merge commit; a fresh merge picks up the fix.
        bot = {"id": 41898282}
        self.comments = [{"user": bot, "created_at": "t", "updated_at": "t",
                          "body": f"CI red with the same failure as `main`.\n\n<!-- factory-ci-shared:v1:7:{self.head}:640 -->"}]
        self.issues[640] = {"number": 640, "state": "open", "labels": [], "user": {"id": 1}, "body": ""}
        updates, posted = [], []
        gh = self.gh
        def fake_gh(*args):
            if args[:3] == ("api", "--method", "PUT"):
                return updates.append(args[3:])
            return gh(*args)
        def write(path, method, body):
            posted.append(body["body"])
            self.comments.append({"user": bot, "created_at": "t", "updated_at": "t", "body": body["body"]})
        with patch.object(a, "gh", fake_gh), patch.object(a, "issue_write", write):
            self.assertIsNone(a.reconcile(7))  # Fix not merged yet: normal path.
            self.issues[640] |= {"state": "closed", "state_reason": "completed"}
            self.q["mergeQueueEntry"] = None
            self.assertEqual(a.reconcile(7), f"checks_waiting:{self.head}:{self.base}")
            self.q["mergeQueueEntry"] = None
            self.assertIsNone(a.reconcile(7))  # Once per head.
        self.assertEqual(updates, [(f"repos/{self.repo}/pulls/7/update-branch", "-f", f"expected_head_sha={self.head}")])
        self.assertTrue(posted[0].endswith(f"<!-- factory-ci-refreshed:v1:7:{self.head} -->"))
        # A PR restarted for its full failure list (#679) needs the same update: a re-run would reuse the old scripts.
        updates.clear(), posted.clear()
        self.comments = [{"user": bot, "created_at": "t", "updated_at": "t",
                          "body": f"Restarted.\n\n<!-- factory-full-list:v1:{sha} -->"} for sha in ("e" * 40, self.head)]
        with patch.object(a, "gh", fake_gh), patch.object(a, "issue_write", write):
            for reason in (f"checks_waiting:{self.head}:{self.base}", None):
                self.q["mergeQueueEntry"] = None
                self.assertEqual(a.reconcile(7), reason)
        self.assertEqual((len(updates), len(posted)), (1, 1))
        self.assertTrue(posted[0].startswith("CI no longer stops at the first failure here, so"))

    def test_conflict_dequeue_without_merge_group_readmits_only_after_a_newer_push(self):
        self.q["timelineItems"]["nodes"] = [{"__typename": "RemovedFromMergeQueueEvent", "reason": "MERGE_CONFLICT",
                                             "actor": {"login": "github-merge-queue"}, "beforeCommit": None,
                                             "createdAt": "2026-01-01T10:00:00Z"}]
        for pushed, expected, writes in ((None, "queue_unverified", []),
                                         ("2026-01-01T09:59:00+00:00", "queue_unverified", []),
                                         ("2026-01-01T10:05:00+00:00", None, ["enqueue"])):
            with self.subTest(pushed=pushed), patch.object(a, "pushed", return_value=pushed and a.datetime.fromisoformat(pushed)):
                self.writes.clear()
                self.assertEqual(a.reconcile(7), expected)
                self.assertEqual(self.writes, writes)

    def test_merge_group_failed_outside_its_tests_requeues_once_per_head(self):
        # #472 2026-12-20: parked after its merge group failed; merged 11 min after a hand re-queue.
        self.q["timelineItems"]["nodes"] = [{
            "__typename": "RemovedFromMergeQueueEvent", "reason": "FAILED_CHECKS", "createdAt": "2026-01-01T10:00:00Z",
            "actor": {"login": "github-merge-queue"},
            "beforeCommit": {"oid": "c" * 40, "parents": {"totalCount": 2, "nodes": [{"oid": self.base}, {"oid": self.head}]}}}]
        self.group_runs = [{"id": 5, "run_attempt": 1, "path": ".github/workflows/ci.yml", "conclusion": "failure"}]
        setup = {"id": 2, "name": "ci-ios-test", "conclusion": "failure", "runner_name": "r",
                 "steps": [{"name": "Require Xcode 27.2", "conclusion": "failure"}]}
        tests = setup | {"steps": [{"name": "Build and test simulator", "conclusion": "failure"}]}
        lost = {"id": 2, "name": "ci-core", "conclusion": "cancelled", "runner_name": "", "steps": []}
        posted = []
        def write(path, method, body):
            posted.append(body["body"])
            self.comments.append({"user": {"id": 41898282}, "body": body["body"], "created_at": "2026-01-01T10:01:00Z"})
        held = f"queue_failed:{self.head}"
        with patch.object(a, "issue_write", write):
            self.group_jobs = {"jobs": [lost | {"runner_name": "r", "steps": [{}]}], "notes": []}
            self.assertEqual(a.reconcile(7), held)  # It ran and was cancelled.
            self.group_jobs = {"jobs": [lost], "notes": []}  # Never got a runner: says nothing about the code either.
            self.assertIsNone(a.reconcile(7))
            self.comments.clear(), posted.clear(), self.writes.clear(), self.q.update(mergeQueueEntry=None)
            self.group_jobs = {"jobs": [tests], "notes": []}
            self.assertEqual(a.reconcile(7), held)  # A test failure holds (Copilot's to fix).
            self.group_jobs = {"jobs": [setup], "notes": []}
            for _ in range(2):  # Same removal again (lost enqueue): retry, no new note.
                self.q["mergeQueueEntry"] = None
                self.assertIsNone(a.reconcile(7))
            self.assertEqual(self.writes, ["enqueue", "enqueue"])
            self.assertEqual(posted, [f"Re-queued #7 at {self.head[:7]}: its merge group failed outside its tests (CI "
                                      f"infra).\n\n<!-- factory-requeue-infra:v1:{self.head}:2026-01-01T10:00:00Z -->"])
            self.q["timelineItems"]["nodes"][0]["createdAt"] = "2026-01-01T11:00:00Z"  # Infra again: hold.
            self.q["mergeQueueEntry"] = None
            self.assertEqual(a.reconcile(7), held)
            self.group_jobs = {"jobs": [lost], "notes": []}  # No runner again: still nothing about the code, so no hold.
            self.assertIsNone(a.reconcile(7))
            self.assertEqual((len(posted), "T11:00:00Z -->" in posted[1]), (2, True))
            # The other way round: two waits for a runner leave a setup failure its one retry.
            self.comments.clear(), posted.clear()
            for hour, jobs, result in ((12, lost, None), (13, lost, None), (14, setup, None), (15, lost, None), (16, setup, held)):
                self.q["timelineItems"]["nodes"][0]["createdAt"] = f"2026-01-01T{hour}:00:00Z"
                self.q["mergeQueueEntry"], self.group_jobs = None, {"jobs": [jobs], "notes": []}
                self.assertEqual(a.reconcile(7), result, hour)
            self.assertEqual(["never got a runner." in note for note in posted], [True, True, False, True])

    def test_timed_out_merge_group_requeues_once_per_head_with_one_pr_note(self):
        # #385 2026-12-18: removed for checks_timed_out at 04:13Z (Mac wait > queue check timeout), group green later.
        def removed(at):
            self.q["timelineItems"]["nodes"] = [{
                "__typename": "RemovedFromMergeQueueEvent", "reason": "CHECKS_TIMED_OUT", "createdAt": at,
                "actor": {"login": "github-merge-queue"},
                "beforeCommit": {"oid": "c" * 40, "parents": {"totalCount": 2, "nodes": [{"oid": self.base}, {"oid": self.head}]}}}]
        posted, logged = [], []
        def write(path, method, body):
            if path == f"repos/{a.repo}/issues/147/comments":
                return logged.append(body["body"])
            self.assertEqual(path, f"repos/{a.repo}/issues/7/comments")
            posted.append(body["body"])
            self.comments.append({"user": {"id": 41898282}, "body": body["body"], "created_at": "2026-01-01T10:01:00Z"})
        self.enterContext(patch.object(a, "issue_write", write))
        removed("2026-01-01T10:00:00Z")
        self.assertIsNone(a.reconcile(7))
        self.assertEqual(self.writes, ["enqueue"])
        self.assertEqual(logged, [])  # PR note only (#147 retired 2026-12-22).
        self.assertTrue(posted[0].endswith(f"<!-- factory-requeue-timeout:v1:{self.head}:2026-01-01T10:00:00Z -->"))
        self.q["mergeQueueEntry"] = None  # Same removal again (lost enqueue): retry, no new note.
        self.assertIsNone(a.reconcile(7))
        self.q["mergeQueueEntry"] = None
        removed("2026-01-01T12:00:00Z")  # Second timeout on this head: hold.
        self.assertEqual(a.reconcile(7), f"queue_timed_out:{self.head}")
        self.assertEqual((len(posted), len(logged), self.writes), (1, 0, ["enqueue", "enqueue"]))
        self.assertEqual(a.public_reason({"head": {"sha": self.head}, "base": {"sha": self.base}}, f"queue_timed_out:{self.head}"),
                         f"queue_timed_out:{self.head}")

    def test_build_critic_requests_once_holds_must_fix_and_fails_open(self):
        # Reviews from before receipts, paired by head and time: `write` leaves the receipt boundary out.
        bot = {"id": 41898282}
        comments, writes = [], []
        def stamp(minutes):
            return f"2026-01-01T10:{minutes:02d}:00Z"
        def api(path, **_):
            if path == "pulls/7/files?per_page=100":
                return [{"filename": "App/TodayView.swift"}, {"filename": "App/BandView.swift"}]
            if path == "pulls/7":
                return self.p
            self.assertEqual(path, "issues/7/comments?per_page=100")
            return [{"id": i} | c for i, c in enumerate(comments, 50)]
        def write(*args, issue=False):
            self.assertTrue(issue)
            if a.review.BOUND in args[-1]:
                return "{}"
            writes.append(args)
            if args[3].endswith("/comments"):
                comments.append({"user": bot, "body": args[5].removeprefix("body="), "created_at": stamp(0), "updated_at": stamp(0)})
            return '{"id": 55}'
        now = a.datetime(2026, 1, 1, 10, 29, tzinfo=a.timezone.utc)
        clock = type("Clock", (), {"now": staticmethod(lambda tz=None: now)})
        with patch.object(a, "api", api), patch.object(a, "gh", write), patch.object(a.review, "datetime", clock), \
                patch.dict(os.environ, FACTORY_OWNER_LOGIN="lead"):
            self.assertEqual(REVIEW_GATE(7, self.head, self.p), "review_waiting")
            self.assertEqual([w[3].rsplit("/", 1)[1] for w in writes], ["comments", "dispatches"])
            self.assertIn(f"inputs[head_sha]={self.head}", writes[1])
            self.assertEqual(REVIEW_GATE(7, self.head, self.p), "review_waiting")
            self.assertEqual(len(writes), 2)
            now = now.replace(minute=30)
            self.assertEqual(REVIEW_GATE(7, self.head, self.p), "review_waiting")  # Late = failed: asked once more.
            self.assertEqual(len(writes), 4)
            comments[-1].update(created_at=stamp(0), updated_at=stamp(0))
            self.assertIsNone(REVIEW_GATE(7, self.head, self.p))
            self.assertIn("labels[]=factory:critic-skipped", writes[-1])
            verdict = lambda kind: f"Factory review (v1) {self.head}\n\nVerdict: {kind}\n\nMust-fix:\n- x\n\nNits:\n- none\n\n> footer"
            comments.append({"user": bot, "body": verdict("must-fix"), "created_at": stamp(5), "updated_at": stamp(5)})
            self.assertEqual(REVIEW_GATE(7, self.head, self.p), "review_fix")
            comments.append({"user": {"login": "lead"}, "body": "x <!-- factory-review-fix:v1:" + self.head + " -->"})
            self.assertIsNone(REVIEW_GATE(7, self.head, self.p))
            comments[-2:] = [{"user": bot, "body": verdict("clean"), "created_at": stamp(5), "updated_at": stamp(5)}]
            self.assertIsNone(REVIEW_GATE(7, self.head, self.p))
            comments.clear()
            now = now.replace(minute=1)  # #223: run ended without a verdict → act now, not after 30 min.
            failed = {"user": bot, "body": "Build critic gave no usable verdict (no comment).\n\n"
                      f"<!-- factory-review-failed:v1:{self.head} -->", "created_at": stamp(1), "updated_at": stamp(1)}
            comments += [{"user": bot, "body": REQUEST_MARK, "created_at": stamp(0), "updated_at": stamp(0)}, failed]
            writes.clear()
            self.assertEqual(REVIEW_GATE(7, self.head, self.p), "review_waiting")  # Declined: the same request again.
            self.assertEqual(comments[-1]["body"], REQUEST_MARK)
            comments.append(failed)
            self.assertIsNone(REVIEW_GATE(7, self.head, self.p))
            self.assertIn("labels[]=factory:critic-skipped", writes[-1])
            comments.clear()
            def broken(*args, issue=False):
                if a.review.BOUND in args[-1]:
                    return "{}"
                raise RuntimeError("Resource not accessible by integration")
            with patch.object(a, "gh", broken), patch("builtins.print") as printed:
                self.assertEqual(REVIEW_GATE(7, self.head, self.p), "review_waiting")  # Nothing written: next pass asks.
            printed.assert_called_once()
            # The label is the only trace of an unreviewed merge: no label, no merge.
            comments += [{"user": bot, "body": REQUEST_MARK, "created_at": stamp(0), "updated_at": stamp(0)}, failed] * 2
            with patch.object(a, "gh", broken), patch("builtins.print"):
                self.assertEqual(REVIEW_GATE(7, self.head, self.p), "review_waiting")

    def test_build_critic_rereviews_once_when_app_paths_change_after_a_clean_verdict(self):
        # #252: verdict on 618c8c37, then Copilot hand-merged pumping into 6 App files and queued unreviewed.
        gate, rows, posted = self.sensitive_pr("App/Feed.swift", "docs/a.md")
        failed = "x\n\n<!-- factory-review-failed:v1:%s -->"
        gate(), gate.answer(self.verdict_text(self.head, "clean"))
        self.assertEqual([c["body"] for c in rows].count(a.review.BOUND), 1)
        new, newer = "d" * 40, "f" * 40
        with patch.object(a, "changed_since", return_value=False):
            self.assertIsNone(gate(new))
        with patch.object(a, "changed_since", return_value=True):
            self.assertEqual((gate(new), gate(new)), ("review_waiting", "review_waiting"))
            self.assertEqual(posted[-1][1]["inputs"]["head_sha"], new)
            asked = len(rows)
            self.assertEqual(len(posted), 5)  # Asked once.
            gate.answer(failed % new)
            self.assertEqual(gate(new), "review_waiting")  # Failed re-review: asked once more.
            gate.answer(failed % new)
            self.assertIsNone(gate(new))  # Failed twice: admit, labelled.
            self.assertEqual(posted[-1], ("labels", {"labels[]": "factory:critic-skipped"}))
            del rows[asked:], rows[-1]
            gate(new), gate.answer(self.verdict_text(new, "clean"))
            self.assertIsNone(gate(newer))  # One re-review per PR.

    def test_every_people_pr_gets_the_build_critic_and_bot_proofs_do_not(self):
        # Coordinator 2026-12-16: #278, #279 built on the owner's laptop skipped the critic (not Copilot-managed).
        idea, gates = {"number": 9, "state": "open", "labels": [{"name": "plan:posted"}]}, []
        def api(path, **kw):
            return idea if path == "issues/9" else self.api(path, **kw)
        def gate(n, head, p, settled, core):
            gates.append(n)
            return "review_waiting"
        with patch.object(a, "api", api), patch.object(a, "review_gate", gate), \
                patch.object(a, "green", return_value=True), patch.object(a, "finished", side_effect=AssertionError):
            self.p["body"], self.closes = "Sync schema groundwork.\n\nFixes #9", [(9, None)]
            self.assertEqual(a.reconcile(7), f"review_waiting:{self.head}:{self.base}")
            self.assertEqual((gates, self.writes), ([7], []))  # No Copilot session wait, no enqueue yet.
            self.p["draft"] = True
            self.assertEqual(a.reconcile(7), f"session_waiting:{self.head}:{self.base}")
            self.assertEqual((gates, self.writes), ([7], []))  # Drafts never enqueue until the author readies them.
            self.p["draft"] = False
            for body, change in (("chore(factory): tidy", {}), ("Fixes #9\nFixes #10", {}),
                                 ("Fixes #9", {"labels": []}), ("Fixes #9", {"state": "closed"})):
                with self.subTest(body=body, change=change):
                    gates.clear(), self.writes.clear(), self.q.update(mergeQueueEntry=None)
                    self.p["body"], saved = body, dict(idea)
                    self.closes = [(int(m), None) for m in a.FIXES.findall(body)]
                    idea.update(change)
                    self.assertEqual(a.reconcile(7), f"review_waiting:{self.head}:{self.base}")
                    self.assertEqual((gates, self.writes), ([7], []))  # Owner 2026-12-24: every PR, no idea needed.
                    idea.clear(), idea.update(saved)
            gates.clear()
            self.closes = []
            self.p.update(user=dict(id=49699333, type="Bot", login="dependabot[bot]"), body="")
            with patch.object(a, "authorized", return_value=True):
                self.assertIsNone(a.reconcile(7))
            self.assertEqual((gates, self.writes), ([], ["enqueue"]))  # Its own receipt is its proof.

    def test_build_critic_starts_beside_ci_and_screenshots_link_once_green(self):
        # Retro 2026-12-17: request the critic at the first finished head, not after green.
        idea, gates, posted = {"number": 9, "state": "open", "labels": [{"name": "plan:posted"}]}, [], []
        url = f"https://github.com/{self.repo}/actions/runs/5/artifacts/6"
        def api(path, **kw):
            return idea if path == "issues/9" else self.api(path, **kw)
        def gate(n, head, p, settled, core):
            gates.append(n)
            return None
        def write(path, method, body):
            posted.append(body["body"])
            self.comments.append({"body": body["body"]})
        self.p["body"], self.closes = "Fixes #9", [(9, None)]
        with patch.object(a, "api", api), patch.object(a, "review_gate", gate), patch.object(a, "issue_write", write), \
                patch.object(a.review, "screenshot_status", return_value=url):
            with patch.object(a, "green", return_value=False):
                self.assertEqual(a.reconcile(7), f"checks_waiting:{self.head}:{self.base}")
            with patch.object(a, "required", return_value=[{"state": "FAILURE", "name": "ci-core"}]):
                self.assertEqual(a.reconcile(7), f"checks_failed:{self.head}:{self.base}")
            self.assertEqual((gates, posted, self.writes), ([7, 7], [], []))
            with patch.object(a, "green", return_value=True):
                self.assertIsNone(a.reconcile(7))
                self.q["mergeQueueEntry"] = None
                self.assertIsNone(a.reconcile(7))
        self.assertEqual(posted, [f"Factory review screenshots (v1) {self.head}: {url}"])
        self.assertEqual(self.writes, ["enqueue", "enqueue"])

    def test_real_timer_red_holds_a_critic_pr_and_an_unacquired_one_does_not(self):
        # #598: FeedTimerTour.swift:91 red twice with required checks green; admission would have merged it.
        idea = {"number": 9, "state": "open", "labels": [{"name": "plan:posted"}]}
        def api(path, **kw):
            return idea if path == "issues/9" else self.api(path, **kw)
        timer = {"id": 3, "name": "ci-ios-timer", "app": {"id": 15368}, "status": "completed"}
        self.p["body"], self.closes = "Fixes #9", [(9, None)]
        with patch.object(a, "api", api), patch.object(a, "review_gate", return_value=None), \
                patch.object(a, "green", return_value=True), patch.object(a, "link_screenshots"):
            with patch.object(a, "check_runs", return_value=[timer | {"conclusion": "failure"}]):
                self.assertEqual(a.reconcile(7), f"checks_failed:{self.head}:{self.base}")
            self.assertEqual(self.writes, [])
            with patch.object(a, "check_runs", return_value=[timer | {"conclusion": "cancelled"}]):
                self.assertIsNone(a.reconcile(7))
        self.assertEqual(self.writes, ["enqueue"])

    def test_local_idea_author_push_after_must_fix_is_the_one_fix_round(self):
        bot, old, new = {"id": 41898282}, "c" * 40, "d" * 40
        verdict = {"user": bot, "created_at": "t", "updated_at": "t",
                   "body": f"Factory review (v1) {old}\n\nVerdict: must-fix\n\nMust-fix:\n- x\n\nNits:\n- none\n"}
        def api(path, **_):
            return [{"filename": "App/A.swift"}, {"filename": "App/B.swift"}] if "/files?" in path else [verdict]
        with patch.object(a, "api", api), patch.object(a, "issue_write"):
            self.assertEqual(REVIEW_GATE(7, old, self.p), "review_fix")  # Same head: wait for the author.
            self.assertIsNone(REVIEW_GATE(7, new, self.p))  # Author pushed: admit, fail-open rules unchanged.
            copilot = self.p | {"user": {"id": 198982749, "type": "Bot", "login": "Copilot"}}
            self.assertIsNone(REVIEW_GATE(7, new, copilot))  # Nobody asks Copilot for that fix any more (ADR 0026).
            design = copilot | {"labels": [{"name": "factory:design"}]}
            self.assertEqual(REVIEW_GATE(7, new, design), "review_fix")  # A design keeps its @copilot round.

    def sensitive_pr(self, *files, body="", comments=(), changed=None):
        """(gate, rows, posted) for a PR over live-shaped comments: bot writes land in `rows`; `gate.lost` drops dispatches."""
        rows = [c | {"id": i} for i, c in enumerate(comments, 1)]
        posted, clock = [], [a.datetime(2026, 12, 24, 12, tzinfo=a.timezone.utc)]
        def stamp():
            return clock[0].strftime("%Y-%m-%dT%H:%M:%SZ")
        def add(text, user=None):
            rows.append({"id": len(rows) + 1, "user": user or {"id": 41898282}, "body": text, "created_at": stamp(),
                         "updated_at": stamp(), "html_url": f"https://github.com/{self.repo}/pull/7#issuecomment-{len(rows) + 1}"})
            return rows[-1]["id"]
        def answer(text, request=None):  # What the route job leaves: the answer or a failure note, then its receipt.
            asked = [c["id"] for c in rows if a.review.REQUESTED.fullmatch(c["body"]) or a.review.LAST_REQUESTED.fullmatch(c["body"])]
            answered = add(text)
            add(f"<!-- factory-review-result:v1:{request or asked[-1]}:{0 if 'review-failed' in text else answered} -->")
        def write(path, method, data):
            if gate.lost and path.endswith("/dispatches"):
                raise RuntimeError("HTTP 502")
            posted.append((path.split("/7/")[-1].split("/")[-1], data))
            if path.endswith("/comments"):
                add(data["body"])
            return json.dumps({"id": len(rows)})
        def api(path, **_):
            return (rows if "/comments?" in path else [{"filename": f, "patch": "+x"} for f in files] if "/files?" in path
                    else gate.events.get(path.split("/")[1], []) if "/events?" in path else gate.pushes if path.startswith("activity?")
                    else p | gate.live if path == "pulls/7" else changed)
        for target, name, value in ((a, "api", api), (a, "issue_write", write), (a.review, "design_shots", lambda *_: [])):
            self.enterContext(patch.object(target, name, value))
        fake = type("Clock", (a.datetime,), {"now": classmethod(lambda cls, tz=None: clock[0])})
        for module in (a, a.review):
            self.enterContext(patch.object(module, "datetime", fake))
        self.enterContext(patch.dict(os.environ, FACTORY_OWNER_LOGIN="maintainer"))
        p = self.p | {"body": body, "changed_files": len(files)}
        def gate(head=self.head, settled=lambda: a.EPOCH, core=lambda: False, **change):
            return REVIEW_GATE(7, head, p | {"head": p["head"] | {"sha": head}} | change, settled, core)
        gate.add, gate.answer, gate.clock, gate.lost, gate.pushes, gate.live = add, answer, clock, False, [], {}
        gate.events = {}
        return gate, rows, posted

    @staticmethod
    def last_text(head, kind, claims=0):
        """A last answer ruling on `claims` earlier must-fix items; the first is real unless the verdict is clean."""
        rulings = "\n".join(f"- {'real' if kind != 'clean' and i == 1 else 'not real'}: M{i} see line 9."
                            for i in range(1, claims + 1)) or "- none"
        text = AdmissionTests.verdict_text(head, kind).replace("Factory review", "Factory last review")
        return text.replace("\n\nMust-fix:", f"\n\nEarlier must-fix:\n{rulings}\n\nMust-fix:")

    @staticmethod
    def verdict_text(head, kind):
        bullet = "- none" if kind == "clean" else "- `a.py:1`: loses a row."
        return f"Factory review (v1) {head}\n\nVerdict: {kind}\n\nMust-fix:\n{bullet}\n\nNits:\n- none\n\nDelivery:\n- none\n"

    def test_sensitive_pr_merges_only_on_a_clean_verdict_of_its_final_version(self):
        # Owner 2026-12-24: 46 of 57 PRs merged since 12-23 came from local branches, most without a factory review.
        gate, rows, posted = self.sensitive_pr("scripts/factory/retro.py")
        self.assertEqual(gate(), "review_waiting")
        self.assertIn("merges only with a clean factory review of its final version", posted[0][1]["body"])
        self.assertEqual([kind for kind, _ in posted], ["comments", "comments", "dispatches"])
        gate.answer(self.verdict_text(self.head, "must-fix"))
        self.assertEqual(gate(), "review_fix")
        gate.add("@copilot go <!-- factory-review-fix:v1:" + self.head + " -->", {"login": "maintainer", "id": 1})
        self.assertEqual(gate(), "review_fix")  # A fix round alone never admits it.
        head, posted[:] = "d" * 40, []
        self.assertEqual(gate(head, lambda: None), "review_waiting")  # A later review waits for green CI: none spent.
        self.assertEqual(posted, [])
        self.assertEqual(gate(head), "review_waiting")
        gate.answer(self.verdict_text(head, "clean"))
        self.assertIsNone(gate(head))
        with patch.object(a, "changed_since", return_value=True):
            self.assertEqual(gate("e" * 40), "review_waiting")  # Changed after the clean verdict.
        self.assertEqual(len(posted), 4)

    def test_no_review_is_requested_while_the_version_conflicts_with_main(self):
        # #741: parked after its third fix push, unparked four minutes after #748 merged, last review asked on a conflict.
        copilot = {"user": {"id": 198982749, "type": "Bot", "login": "Copilot"}}
        for verdicts, mode in ((0, None), (1, None), (3, "last")):
            for author in ({}, copilot):
                with self.subTest(verdicts=verdicts, author=author), patch.object(a, "changed_since", return_value=True):
                    gate, rows, posted = self.sensitive_pr("App/Sync/SyncClient.swift")
                    for i in range(verdicts):
                        gate(str(i) * 40, **author), gate.answer(self.verdict_text(str(i) * 40, "must-fix"))
                    gate.clock[0] += a.health_cards.STALL
                    head, gate.live = "d" * 40, author | {"mergeable_state": "dirty", "head": self.p["head"] | {"sha": "d" * 40}}
                    before = [p for p in posted if p[0] == "dispatches"]
                    self.assertEqual([gate(head, **author) for _ in range(2)], ["review_waiting"] * 2)
                    self.assertEqual([p for p in posted if p[0] == "dispatches"], before)
                    notes = [c["body"] for c in rows if a.HELD.format(head, "conflict") in c["body"]]
                    self.assertEqual(len(notes), 0 if author else 1)  # Repair asks Copilot for the merge.
                    states = iter(("unknown", "clean"))  # GitHub is still working it out right after a merge.
                    gate.live = author
                    with patch.object(a, "api", (lambda live: lambda path, **k: live(path, **k) | {"mergeable_state": next(states)}
                                                 if path == "pulls/7" else live(path, **k))(a.api)), patch.object(a.time, "sleep") as slept:
                        self.assertEqual(gate(head, **author), "review_waiting")
                    slept.assert_called_once()
                    self.assertEqual((posted[-1][0], posted[-1][1]["inputs"].get("mode")), ("dispatches", mode))

    def test_the_delivery_check_asks_for_no_review_of_a_conflicting_version(self):
        with patch.dict(self.p, mergeable_state="dirty"), patch.dict(os.environ, FACTORY_OWNER_LOGIN="kivarsha"):
            waiting = f"review_waiting:{self.head}:{self.base}"
            for comments in ([], [self.verdict()]):  # Never reviewed; a review from before `Delivery:`.
                self.assertEqual(self.delivery(comments), ([waiting], [], [], []))
            early = self.verdict("#596: inconclusive")  # Judged before its captures existed.
            self.assertEqual(self.delivery([early], ci="2999-01-01T00:00:00Z"), ([waiting], [], [], []))

    def test_second_review_after_a_must_fix_runs_before_the_iphone_tests_and_no_other_does(self):
        # Owner request 2026-12-25: verdict two waited for green iPhone jobs, then its fix push repeated them.
        early = {"settled": lambda: None, "core": lambda: True}
        failed = "x\n\n<!-- factory-review-failed:v1:%s -->"
        one, two, three = "1" * 40, "2" * 40, "3" * 40
        def after(kind):
            gate, rows, posted = self.sensitive_pr("App/BackupView.swift")
            gate(one), gate.answer(self.verdict_text(one, kind))
            posted.clear()
            return gate, posted
        for name, kind, changed, shots, core in (
                ("clean before", "clean", True, [], True), ("only main merged", "must-fix", False, [], True),
                ("mockups need the screenshots", "must-fix", True, [("m.png", "today-light")], True),
                ("mockups unreadable", "must-fix", True, RuntimeError("HTTP 502"), True),
                ("Linux not green", "must-fix", True, [], False)):
            gate, posted = after(kind)
            with self.subTest(name), patch.object(a, "changed_since", return_value=changed), \
                    patch.object(a.review, "design_shots", return_value=shots,
                                 side_effect=shots if isinstance(shots, Exception) else None), \
                    patch.object(a.review, "ci_running", return_value=False):
                self.assertEqual((gate(two, lambda: None, lambda: core), posted), ("review_waiting", []))
        with patch.object(a, "changed_since", return_value=True):
            gate, posted = after("must-fix")
            self.assertEqual([gate(two, **early) for _ in range(2)], ["review_waiting"] * 2)
            self.assertEqual([p[1]["inputs"]["head_sha"] for p in posted if p[0] == "dispatches"], [two])  # One open request.
            gate.answer(failed % two)
            self.assertEqual((gate(two, **early), len(posted)), ("review_waiting", 4))  # Its one retry, early too.
            gate.answer(failed % two)
            self.assertEqual((gate(two, **early), len(posted)), ("review_waiting", 4))  # The last review waits for green CI.
            self.assertEqual((gate(two), posted[-1][1]["inputs"]["mode"]), ("review_waiting", "last"))
            gate, posted = after("must-fix")
            gate(two, **early), gate.answer(self.verdict_text(two, "must-fix"))
            self.assertEqual((gate(two, **early), gate(three, **early), len(posted)), ("review_fix", "review_waiting", 2))
            self.assertEqual((gate(three), posted[-1][1]["inputs"]["head_sha"]), ("review_waiting", three))  # Green: the third.
            gate, posted = after("must-fix")
            gate(two, **early), gate.answer(self.verdict_text(two, "clean"))
            self.assertIsNone(gate(two, **early))
            self.assertEqual((gate(three, **early), len(posted)), ("review_waiting", 2))  # A changed version: green CI first.

    def test_second_review_needs_green_linux_and_nothing_red(self):
        def run(name, conclusion, app=15368):
            return {"name": name, "status": "completed" if conclusion else "in_progress", "conclusion": conclusion, "app": {"id": app}}
        core, pending = run("ci-core", "success"), [{"name": "ci-ios", "state": "PENDING"}]
        for runs, checks, passed in (
                ([core], pending, True), ([core, run("ci-ios-test", None), run("ci-ios-screens", "cancelled")], pending, True),
                ([run("ci-core", None)], pending, False), ([run("ci-core", "failure")], pending, False),
                ([run("ci-core", "success", app=5)], pending, False), ([], pending, False),
                ([core, run("ci-ios-test", "failure")], pending, False), ([core, run("ci-ios-timer", "timed_out")], pending, False),
                ([core], [{"name": "ci-ios", "state": "FAILURE"}], False)):
            with self.subTest(runs=runs), patch.object(a, "check_runs", return_value=runs):
                self.assertIs(a.core_passed(self.head, checks), passed)

    def test_second_review_of_the_mac_builders_fix_does_not_wait_for_linux(self):
        # #823: reopened 17:01, controller 17:01 and 17:03, ci-core green 17:06 woke nobody, iPhone round 17:17 without a verdict.
        app, asked = dict(id=368122559, type="Bot", login="changelog-factory[bot]"), []
        def run(name, conclusion=None):
            return {"name": name, "status": "completed" if conclusion else "in_progress", "conclusion": conclusion, "app": {"id": 15368}}
        a.allowed, self.p["base"]["repo"], self.p["head"]["ref"] = ["maintainer", "kivarsha"], {"full_name": self.repo}, "mac-builder/7-900"
        running, pending = [run("ci-core")], [{"name": "ci-core", "state": "IN_PROGRESS"}]
        for user, runs, checks, early in (
                (app, [], [], True), (app, running, pending, True), (app, [run("ci-core", "success")], pending, True),
                (app, [run("ci-core", "failure")], [{"name": "ci-core", "state": "FAILURE"}], False),
                (app, [run("ci-core", "cancelled")], pending, False), (app, [*running, run("ci-ios-test", "failure")], pending, False),
                (self.p["user"], running, pending, False)):  # Not opened by the App: no Mac has built it.
            self.p["user"] = user
            with self.subTest(user=user["login"], runs=runs), patch.object(a, "check_runs", return_value=runs), \
                    patch.object(a, "required", return_value=checks), \
                    patch.object(a, "review_gate", lambda n, head, p, settled, core: asked.append(core())):
                a.reconcile(7)
                self.assertEqual((asked, self.writes), ([early], []))
            asked.clear()

    def test_a_must_fix_the_mac_builder_calls_wrong_gets_the_next_review_instead_of_silence(self):
        # #892, 2026-12-29: proven wrong in the run's log, both fix rounds used, nobody asked for another review.
        self.p["head"]["ref"], self.p["base"]["repo"] = "mac-builder/7-900", {"full_name": self.repo}
        app = {"user": {"id": 368122559, "type": "Bot"}}
        green = app | {"core": lambda: True}
        def modes(posted):
            return [p[1]["inputs"].get("mode") for p in posted if p[0] == "dispatches"]
        def dispute(gate, verdict, link=True):
            gate.add(f"It says {verdict['html_url'] if link else 'nothing'}.\n\n<!-- factory-builder-stuck:v1:{self.head} -->")
        for path in ("App/Sync/SyncClient.swift", "App/A.swift"):
            for kind, end in (("clean", None), ("must-fix", "review_fix")):
                with self.subTest(path, kind=kind):
                    gate, rows, posted = self.sensitive_pr(path)
                    gate(**green), gate.answer(self.verdict_text(self.head, "must-fix"))
                    verdict = rows[-2]
                    dispute(gate, verdict, link=False)  # It only gave up.
                    gate.add(f"See {verdict['html_url']}", {"login": "kivarsha", "id": 49215128})  # A person can push.
                    self.assertEqual((gate(**green), modes(posted)), ("review_fix", [None]))
                    dispute(gate, verdict)
                    self.assertEqual((gate(**app), modes(posted)), ("review_fix", [None]))  # Something is red too.
                    self.assertEqual((gate(**green), gate(**green), modes(posted)), ("review_waiting", "review_waiting", [None] * 2))
                    gate.answer(self.verdict_text(self.head, kind))
                    self.assertEqual((gate(**green), modes(posted)), (end, [None] * 2))  # Once per verdict.
        for path, end, asked in (("App/A.swift", "review_fix", [None] * 3), ("App/Sync/SyncClient.swift", "review_waiting", [None] * 3 + ["last"])):
            gate, rows, posted = self.sensitive_pr(path)  # Nobody could judge it: never admitted for that.
            gate(**green), gate.answer(self.verdict_text(self.head, "must-fix")), dispute(gate, rows[-2])
            for _ in range(2):
                self.assertEqual(gate(**green), "review_waiting")
                gate.answer(f"x\n\n<!-- factory-review-failed:v1:{self.head} -->")
            self.assertEqual((gate(**green), modes(posted)), (end, asked))

    def test_third_must_fix_gets_its_fix_round_before_the_last_review(self):
        # #699 and #718: the last review was asked a minute after the third must-fix, on the version it was about, and both
        # were held. #718's fix came minutes later.
        author, three = {"login": "maintainer", "id": 1}, "3" * 40
        def last(posted):
            return [p[1]["inputs"]["head_sha"][0] for p in posted if p[0] == "dispatches" and p[1]["inputs"].get("mode") == "last"]
        def after_three():
            gate, rows, posted = self.sensitive_pr("App/Sync/SyncClient.swift")
            for head in ("1" * 40, "2" * 40, three):
                gate(head), gate.answer(self.verdict_text(head, "must-fix"))
            verdict = rows[-2]
            self.assertEqual((gate(three), gate(three), last(posted)), ("review_fix", "review_fix", []))
            [note] = [c["body"] for c in rows if "factory-review-third:v1" in c["body"]]  # Said once.
            self.assertIn(verdict["html_url"], note)
            self.assertIn("after 4 hours", note)
            return gate, posted, verdict
        gate, posted, verdict = after_three()
        with patch.object(a, "changed_since", return_value=False):
            self.assertEqual((gate("4" * 40), last(posted)), ("review_fix", []))  # Only `main` merged: no fix yet.
        # Review of #725: a push from while the third review ran can't answer it. Only what changed after the verdict does.
        def push(minutes, before, after):
            return {"ref": "refs/heads/feat/sample", "timestamp": (gate.clock[0] + timedelta(minutes=minutes)).isoformat(),
                    "before": before, "after": after}
        early, changes = push(-1, three, "6" * 40), []
        def changed(old, new, counts):
            changes.append((old[0], new[0]))
            return True
        with patch.object(a, "changed_since", changed):
            for gate.pushes, head, result, seen in (([early], "6" * 40, ("review_fix", []), []),
                                                    ([push(1, "6" * 40, "7" * 40), early], "7" * 40, ("review_waiting", ["7"]), [("6", "7")])):
                self.assertEqual((gate(head), last(posted), changes), (*result, seen))
            self.assertRaises(ValueError, a.version_at, self.p, gate.clock[0], three)  # A push between two reads: next pass.
        gate, posted, verdict = after_three()
        with patch.object(a, "changed_since", return_value=True):
            self.assertEqual((gate("5" * 40, lambda: None), last(posted)), ("review_waiting", []))  # Green CI first.
            self.assertEqual((gate("5" * 40), last(posted)), ("review_waiting", ["5"]))
        gate, posted, verdict = after_three()
        gate.add("Working on it.", author), gate.add(f"See {verdict['html_url']}.", {"login": "x", "id": 5})
        self.assertEqual((gate(three), last(posted)), ("review_fix", []))
        gate.add(f"Reply to [verdict 3]({verdict['html_url']}): line 9 keeps the row.", author)
        self.assertEqual((gate(three), last(posted)), ("review_waiting", ["3"]))
        gate, posted, verdict = after_three()  # The App opened it for the Mac builder: the owner answers (ADR 0026).
        gate.add(f"See {verdict['html_url']}.", {"login": "kivarsha", "id": 49215128})
        self.p["head"]["ref"], self.p["base"]["repo"] = "mac-builder/7-900", {"full_name": self.repo}
        self.assertEqual((gate(three, user={"id": 368122559, "type": "Bot"}), last(posted)), ("review_waiting", ["3"]))
        gate, posted, verdict = after_three()
        gate.clock[0] += a.health_cards.STALL - timedelta(seconds=1)
        self.assertEqual((gate(three), last(posted)), ("review_fix", []))
        gate.clock[0] += timedelta(seconds=1)
        self.assertEqual((gate(three), last(posted)), ("review_waiting", ["3"]))
        # #742: parked a minute after the third must-fix, unparked 5.5 hours later, last review at once on the same version.
        gate, posted, verdict = after_three()
        def label(event, hours, name="factory:parked"):
            return {"event": event, "label": {"name": name}, "created_at": (start + timedelta(hours=hours)).isoformat()}
        start = gate.clock[0]
        gate.events["7"] = [{"event": "mentioned"}, label("labeled", -1), label("unlabeled", 1),
                            label("labeled", 2, "needs:decision"), label("labeled", 2), label("unlabeled", 6.5)]
        gate.clock[0] = start + timedelta(hours=9.5) - timedelta(seconds=1)  # 5.5 of them parked: 4 h start at the verdict.
        self.assertEqual((gate(three), last(posted)), ("review_fix", []))
        gate.clock[0] += timedelta(seconds=1)
        self.assertEqual((gate(three), last(posted)), ("review_waiting", ["3"]))
        # A Mac builder's idea keeps `factory:parked` while its pull request is open: that doesn't stop the clock.
        gate, posted, verdict = after_three()
        start = gate.clock[0]
        gate.events["4"] = [label("labeled", -1), label("unlabeled", 3.5)]
        gate.clock[0] += a.health_cards.STALL
        self.assertEqual((gate(three, body="Fixes #4"), last(posted)), ("review_waiting", ["3"]))

    def test_after_three_verdicts_one_last_review_decides_and_a_push_never_lifts_a_hold(self):
        for outcome, result in (("clean", None), ("must-fix", "review_hold"), ("pushed", "review_hold"),
                                ("silent", "review_waiting")):
            with self.subTest(outcome):
                gate, rows, posted = self.sensitive_pr("App/Sync/SyncClient.swift")
                for head in ("1" * 40, "2" * 40, "3" * 40):
                    self.assertEqual(gate(head), "review_waiting")
                    gate.answer(self.verdict_text(head, "must-fix"))
                head = "f" * 40  # The third one's fix.
                posted.clear()
                with patch.object(a, "changed_since", return_value=True):
                    self.assertEqual((gate(head), gate(head)), ("review_waiting", "review_waiting"))
                self.assertEqual([kind for kind, _ in posted], ["comments", "dispatches"])  # Asked once.
                self.assertEqual((posted[1][1]["inputs"]["mode"], posted[1][1]["inputs"]["head_sha"]), ("last", head))
                if outcome == "pushed":
                    head = "4" * 40
                elif outcome == "silent":  # Clean, but names only two of the three: counts as failed, asked once more.
                    gate.answer(self.last_text(head, "clean", claims=2))
                else:
                    gate.answer(self.last_text(head, outcome, claims=3))
                posted.clear()
                with patch.object(a, "changed_since", return_value=True):
                    self.assertEqual(gate(head), result)
                if outcome == "silent":
                    self.assertEqual(posted[-1][1]["inputs"]["mode"], "last")
                elif result:
                    self.assertIn("neither the factory review nor the last review", posted[0][1]["body"])
                    self.assertEqual(posted[1], ("labels", {"labels[]": "factory:parked"}))
                    self.assertEqual((gate("5" * 40, labels=[{"name": "factory:parked"}]), len(posted)), ("review_hold", 2))
                    self.assertEqual((gate("5" * 40), posted[2]), ("review_hold", posted[1]))  # A lost label is made up for.
                else:
                    with patch.object(a, "changed_since", return_value=False):
                        self.assertIsNone(gate("5" * 40))  # `main` merged in, nothing else.
                    with patch.object(a, "changed_since", return_value=True):
                        self.assertEqual(gate("5" * 40), "review_hold")  # Changed after the last verdict.

    def test_a_push_during_or_after_the_last_review_decides_the_same_whenever_it_is_seen(self):
        # Review of #705: a docs push held the PR when seen during the review and merged it when seen after.
        for changed, seen, result in ((False, "during", None), (False, "after", None), (True, "during", "review_hold"),
                                      (True, "after", "review_hold")):
            with self.subTest(changed=changed, seen=seen), patch.object(a, "changed_since", return_value=changed):
                gate, rows, posted = self.sensitive_pr("App/Sync/SyncClient.swift")
                for _ in range(2):
                    gate(), gate.answer("x\n\n<!-- factory-review-failed:v1:%s -->" % self.head)
                self.assertEqual((gate(), posted[-1][1]["inputs"]["mode"]), ("review_waiting", "last"))
                if seen == "during":
                    self.assertEqual(gate("b" * 40), "review_hold" if changed else "review_waiting")
                gate.answer(self.last_text(self.head, "clean"))
                self.assertEqual(gate("b" * 40), result)
                self.assertEqual([p[0] for p in posted].count("dispatches"), 3)
        # A push that drops the sensitive files doesn't get a pull request out of its last review either.
        gate, rows, posted = self.sensitive_pr("App/Sync/SyncClient.swift")
        for _ in range(2):
            gate(), gate.answer("x\n\n<!-- factory-review-failed:v1:%s -->" % self.head)
        gate()
        with patch.object(a, "changed_since", return_value=True), patch.object(a.review, "sensitive", return_value=False):
            self.assertEqual(gate("b" * 40), "review_hold")

    def test_one_request_at_a_time_so_pushes_never_buy_a_fourth_verdict(self):
        # Review of #703: two verdicts, then two pushes, sent four requests before the third answered.
        gate, rows, posted = self.sensitive_pr("App/Sync/SyncClient.swift")
        for head in ("1" * 40, "2" * 40):
            gate(head), gate.answer(self.verdict_text(head, "must-fix"))
        self.assertEqual([gate(head) for head in ("3" * 40, "4" * 40, "5" * 40)], ["review_waiting"] * 3)
        self.assertEqual([p[1]["inputs"]["head_sha"][0] for p in posted if p[0] == "dispatches"], ["1", "2", "3"])
        self.assertTrue(a.review.spent(rows))  # The open one is reserved.
        gate.answer(self.verdict_text("3" * 40, "must-fix"))
        with patch.object(a, "changed_since", return_value=True):
            self.assertEqual((gate("5" * 40), posted[-1][1]["inputs"]["mode"]), ("review_waiting", "last"))

    def test_docs_pushes_on_a_planned_pr_keep_one_review_open(self):
        # Second review of #703: A clean; docs push B reuses it, so delivery asks for B; docs push C asked again.
        text = self.verdict_text(self.head, "clean").replace("- none\n", "- #9: complete\n").replace("Must-fix:\n- #9: complete", "Must-fix:\n- none")
        text = text.replace("Nits:\n- #9: complete", "Nits:\n- none")
        gate, rows, posted = self.sensitive_pr("App/BackupView.swift", body="Fixes #9")
        gate(), gate.answer(text)
        reviewed = []
        with patch.object(a, "changed_since", return_value=False), \
                patch.object(a, "closing_refs", return_value=[f"{self.repo}#9"]), patch.object(a.design, "bound_task", return_value=None):
            for head in (self.head, "b" * 40, "c" * 40):
                reviewed.append(gate(head) or DELIVERY_GATE(7, head, self.p))
        self.assertEqual(reviewed, [([], [], False), ([9], [], True), "review_waiting"])
        self.assertEqual([p[1]["inputs"]["head_sha"][0] for p in posted if p[0] == "dispatches"], ["a", "b"])
        # Third review of #703: the review of B failed, A was reused, and the idea stayed held with no retry or note.
        failed, saved = "x\n\n<!-- factory-review-failed:v1:%s -->" % ("b" * 40), None
        with patch.object(a, "changed_since", return_value=False):
            gate.answer(failed)
            self.assertEqual((gate("b" * 40), gate("b" * 40)), ("review_waiting", "review_waiting"))
            self.assertEqual([p[1]["inputs"]["head_sha"][0] for p in posted if p[0] == "dispatches"], ["a", "b", "b"])
            saved = list(rows)
            gate.answer(text.replace(self.head, "b" * 40))
            self.assertIsNone(gate("b" * 40))  # Complete on B: the delivery check has its proof.
            rows[:] = saved
            gate.answer(failed)
            self.assertEqual((gate("b" * 40), posted[-1][1]["inputs"]["mode"]), ("review_waiting", "last"))
            gate.answer(self.last_text("b" * 40, "clean").replace("Delivery:\n- none", "Delivery:\n- #9: complete"))
            self.assertIsNone(gate("b" * 40))
            with patch.object(a, "closing_refs", return_value=[f"{self.repo}#9"]), patch.object(a.design, "bound_task", return_value=None):
                self.assertEqual(DELIVERY_GATE(7, "b" * 40, self.p), ([], [], False))  # Its Delivery counts too.
                # Review of #705: a docs push after the last verdict bought one more critic review through delivery.
                sent = len(posted)
                self.assertEqual((gate("c" * 40), DELIVERY_GATE(7, "c" * 40, self.p)[2], len(posted)), (None, False, sent))
                # The critic's partial marker stays on this head; only the last review's own marker cuts its Delivery.
                gate.add(a.review.PARTIAL_MARK.format("b" * 40))
                self.assertEqual(DELIVERY_GATE(7, "b" * 40, self.p), ([], [], False))
                answer = [c for c in rows if c["body"].startswith(a.review.LAST)][-1]
                gate.add(a.review.partial_mark("b" * 40, answer))
                self.assertEqual(DELIVERY_GATE(7, "b" * 40, self.p)[0], [9])

    def test_only_a_checked_timely_answer_closes_a_sensitive_request(self):
        # Second review of #703: the first run answered 5 s after the retry went out and closed it until deleted.
        for path, unusable in (("App/Sync/SyncClient.swift", "review_waiting"), ("App/TodayView.swift", None)):
            for kind in ("clean", "must-fix"):
                with self.subTest(path=path, kind=kind):
                    gate, rows, posted = self.sensitive_pr(path)
                    gate()
                    first = len(rows)
                    gate.clock[0] += a.review.WAIT
                    self.assertEqual(gate(), "review_waiting")
                    gate.clock[0] += timedelta(seconds=5)
                    gate.add(self.verdict_text(self.head, kind))  # Never deleted, never checked.
                    self.assertEqual([r[:2] for r in a.review.rounds(rows)], [[self.head, "late"], [self.head, "pending"]])
                    gate.answer(self.verdict_text(self.head, kind), request=first)  # Even a receipt, past its own 30 minutes.
                    self.assertEqual(gate(), "review_waiting")
                    self.assertEqual([p[0] for p in posted].count("dispatches"), 2)
                    saved = list(rows)
                    gate.answer(self.verdict_text(self.head, kind).replace("Nits:", "Notes:"))
                    self.assertEqual(a.review.rounds(rows)[-1][1], "failed")  # Malformed: a receipt alone is no verdict.
                    self.assertEqual(gate(), unusable)
                    self.assertEqual(posted[-1][1].get("inputs", posted[-1][1]).get("mode" if unusable else "labels[]"),
                                     "last" if unusable else "factory:critic-skipped")
                    rows[:] = saved
                    gate.answer(self.verdict_text(self.head, "clean"))
                    self.assertIsNone(gate())

    def test_lost_dispatch_counts_as_a_failed_review_for_every_pr(self):
        for path, end in (("App/TodayView.swift", None), ("App/BackupView.swift", "review_hold")):
            with self.subTest(path):
                gate, rows, posted = self.sensitive_pr(path)
                gate.lost = True
                for _ in range(4 if end else 2):  # The critic twice, then for a sensitive PR the last review twice.
                    self.assertEqual(gate(), "review_waiting")
                    gate.clock[0] += a.review.WAIT
                self.assertEqual(gate(), end)
                self.assertEqual(posted[-1][1]["labels[]"], "factory:parked" if end else "factory:critic-skipped")

    def test_declined_review_is_retried_once_unchanged_then_another_family_decides(self):
        failed = "Build critic gave no usable verdict (no comment).\n\n<!-- factory-review-failed:v1:%s -->"
        gate, rows, posted = self.sensitive_pr("supabase/migrations/1.sql")
        gate(), gate.answer(failed % self.head)
        first = posted[-1]
        self.assertEqual(gate(), "review_waiting")
        again = posted[-1][1]["inputs"]  # Same head, same inputs: nothing reworded.
        self.assertEqual(again | {"request_id": ""}, first[1]["inputs"] | {"request_id": ""})
        self.assertNotEqual(again["request_id"], first[1]["inputs"]["request_id"])
        gate.answer(failed % self.head)
        self.assertEqual((gate(settled=lambda: None), posted[-1][1]["inputs"]), ("review_waiting", again))  # Red or running CI.
        self.assertEqual((gate(), posted[-1][1]["inputs"]["mode"]), ("review_waiting", "last"))
        lost = (failed % self.head).replace("factory-review-failed", "factory-last-review-failed")
        gate.answer(lost)
        self.assertEqual((gate(), posted[-1][1]["inputs"]["mode"]), ("review_waiting", "last"))  # Its own one retry.
        gate.answer(lost)
        self.assertEqual(gate(), "review_hold")
        # A push after a failure, for example to reword what the model declined, doesn't reset the count.
        gate, rows, posted = self.sensitive_pr("supabase/migrations/1.sql")
        gate(), gate.answer(failed % self.head)
        self.assertEqual(gate("c" * 40), "review_waiting")
        gate.answer(failed % ("c" * 40))
        self.assertEqual((gate("c" * 40), posted[-1][1]["inputs"]["mode"]), ("review_waiting", "last"))
        # A review of a head replaced meanwhile stops without an answer: not a failure of this PR.
        gate, rows, posted = self.sensitive_pr("supabase/migrations/1.sql")
        for head in ("1" * 40, "2" * 40, "3" * 40):
            self.assertEqual(gate(head), "review_waiting")
            gate.clock[0] += a.review.WAIT
        self.assertEqual(gate("3" * 40), "review_waiting")  # Late on the live head: one retry.
        self.assertNotIn("mode", posted[-1][1]["inputs"])
        gate.clock[0] += a.review.WAIT
        self.assertEqual((gate("3" * 40), posted[-1][1]["inputs"]["mode"]), ("review_waiting", "last"))

    def test_clean_verdict_that_missed_a_sensitive_file_never_admits(self):
        # The last review has the same room as the others, so asking it can't help.
        for path, result in (("App/Today.swift", None), ("App/Backup.swift", "review_hold")):
            with self.subTest(path=path):
                gate, rows, posted = self.sensitive_pr("App/Backup.swift", "App/Today.swift")
                gate(), gate.answer(self.verdict_text(self.head, "clean"))
                with patch.object(a.review, "diff_sections", return_value=([], [path])):
                    self.assertEqual(gate(), result)
                if result:
                    self.assertIn("too large for a review to show `App/Backup.swift`", posted[-2][1]["body"])

    def test_open_pr_with_old_verdicts_starts_its_three_at_the_note(self):
        # #684 had five must-fix verdicts before this rule; only the ones after the note count.
        old = [{"user": {"id": 41898282}, "body": self.verdict_text(self.head, "must-fix"), "created_at": NOW, "updated_at": NOW}] * 5
        gate, rows, posted = self.sensitive_pr("App/BackupView.swift", comments=old)
        self.assertEqual(gate(), "review_waiting")
        clean = [old[0] | {"body": self.verdict_text(self.head, "clean")}]
        gate, rows, posted = self.sensitive_pr("App/BackupView.swift", comments=clean)
        self.assertIsNone(gate())  # A clean verdict on this version still stands.

    def test_plain_docs_need_no_verdict_and_an_incomplete_file_list_never_admits(self):
        gate, _, posted = self.sensitive_pr("docs/PRODUCT.md", "docs/design/a.png")
        self.assertEqual((gate(), posted), (None, []))
        self.assertEqual(gate(body="Fixes #9"), "review_waiting")  # Its delivery needs a verdict.
        gate, _, posted = self.sensitive_pr("docs/PRODUCT.md", "docs/decisions/0001-a.md")
        self.assertEqual(gate(), "review_waiting")
        gate, _, posted = self.sensitive_pr("docs/PRODUCT.md")
        self.assertEqual((gate(changed_files=2), posted), ("review_waiting", []))  # A push between the reads.
        self.assertEqual(gate(changed_files=3001), "review_hold")

    def test_sensitive_paths_cover_sync_server_restore_consent_and_factory_code(self):
        root = a.review.Path(__file__).resolve().parents[1]
        tracked = a.review.subprocess.run(["git", "ls-files"], cwd=root, capture_output=True, text=True, check=True).stdout.split("\n")
        for part in ("App/Sync/", "Packages/Core/Sources/Core/Sync/", "supabase/", ".github/workflows/", "scripts/factory/", "tests/"):
            found = [p for p in tracked if p.startswith(part)]
            self.assertTrue(found and all(map(a.review.sensitive, found)), part)
        for path in ("Packages/Core/Sources/Core/Journal+Restore.swift", "App/BackupView.swift", "App/CaregiverFlow+Live.swift",
                     "App/LiveMembershipClient.swift", "App/AccountDeletion.swift", "AGENTS.md", "App/PhoneCredentials.swift",
                     "App/PracticePushDelegate.swift", "App/PushDevices.swift", "scripts/screenshot-sets/today.json"):
            self.assertIn(path, tracked)
            self.assertTrue(a.review.sensitive(path), path)
        for path in ("App/TodayView.swift", "docs/PRODUCT.md"):
            self.assertFalse(a.review.sensitive(path), path)

    def test_public_status_never_forwards_diagnostics_or_mismatched_revisions(self):
        bound = f"checks_failed:{self.head}:{self.base}"
        self.assertEqual(a.public_reason(self.p, bound), bound)
        for reason in (bound + "\nother=value", f"queue_failed:{self.base}", "synthetic diagnostic",
                       f"trusted_warned_privacy:policy_privacy:{self.head}:{self.base}"):
            self.assertEqual(a.public_reason(self.p, reason), "stale_revision")

    def test_admits_on_required_checks_without_any_factory_check_run(self):
        for runs in ([], [{"name": "factory/privacy", "app": {"id": 15368}, "conclusion": "failure"}]):
            with self.subTest(runs=runs), patch.object(a, "check_runs", return_value=runs):
                self.q["mergeQueueEntry"] = None
                self.writes.clear()
                self.assertIsNone(a.reconcile(7))
                self.assertEqual(self.writes, ["enqueue"])

    def test_managed_head_without_push_record_waits_without_error(self):
        self.p.update(draft=True, assignees=[{"id": 198982749}])
        work = [{"event": e, "created_at": t, "performed_via_github_app": {"id": 1143301}}
                for e, t in (("copilot_work_started", "2026-01-01T10:00:00Z"), ("copilot_work_finished", "2026-01-01T10:05:00Z"))]
        api = self.api
        def reads(path, **kw):
            return [] if path.startswith("activity?") else work if path.startswith("issues/7/timeline") else \
                [] if path.startswith("pulls/7/comments") else api(path, **kw)
        with patch.object(a, "api", reads):
            self.assertEqual(a.reconcile(7), f"session_waiting:{self.head}:{self.base}")
        self.assertEqual(self.writes, [])

    def test_failed_copilot_session_is_inactive_never_done_until_a_later_success(self):
        # #409: session died 20:08:27Z; admission read session_waiting even after the 21:28Z success.
        self.p.update(draft=True, assignees=[{"id": 198982749}])
        ask = {"event": "commented", "body": "@copilot Fix ci-core.", "created_at": "2026-12-18T21:40:00Z"}
        api, waiting = self.api, f"session_waiting:{self.head}:{self.base}"
        for timeline, reason in (
                (FAILED_SESSION, waiting),                                    # Died: not a success.
                ([*FAILED_SESSION, RESTARTED], waiting),                      # Retry running.
                ([*FAILED_SESSION, RESTARTED, SUCCEEDED], None),              # Later verified success.
                ([*FAILED_SESSION, RESTARTED, SUCCEEDED | {"event": "copilot_work_finished_cancelled"}], waiting),
                ([*FAILED_SESSION, RESTARTED, SUCCEEDED | {"performed_via_github_app": {"id": 1}}], waiting),
                ([*FAILED_SESSION, RESTARTED, SUCCEEDED, ask], waiting)):     # Newer request pending.
            with self.subTest(events=[e["event"] for e in timeline[4:]]):
                def reads(path, **kw):
                    return (timeline if path.startswith("issues/7/timeline") else [] if path.startswith("pulls/7/comments")
                            else api(path, **kw))
                self.writes.clear()
                self.p["draft"], self.q["mergeQueueEntry"] = True, None
                later = a.datetime.fromisoformat("2026-12-18T21:30:00+00:00")
                with patch.object(a, "api", reads), patch.object(a, "pushed", return_value=later):
                    self.assertEqual(a.reconcile(7), reason)
                self.assertEqual(self.writes, [] if reason else ["ready", "enqueue"])

    def test_owner_push_after_last_copilot_session_still_admits(self):
        # #253: owner lint fix + conflict merge after Copilot's 20:40Z finish; ready gate waited 70+ min.
        self.p.update(draft=True, assignees=[{"id": 198982749}])
        work = [{"event": e, "created_at": t, "performed_via_github_app": {"id": 1143301}}
                for e, t in (("copilot_work_started", "2026-01-01T10:00:00Z"), ("copilot_work_finished", "2026-01-01T10:05:00Z"))]
        comments, api = [], self.api
        def reads(path, **kw):
            return (work if path.startswith("issues/7/timeline") else comments if path.startswith("pulls/7/comments")
                    else api(path, **kw))
        later = a.datetime.fromisoformat("2026-01-01T10:30:00+00:00")
        with patch.object(a, "api", reads), patch.object(a, "pushed", return_value=later):
            self.assertIsNone(a.reconcile(7))
            self.assertEqual(self.writes, ["ready", "enqueue"])
            self.q["mergeQueueEntry"], self.p["draft"] = None, True
            self.writes.clear()
            work.append(work[0] | {"created_at": "2026-01-01T10:40:00Z"})  # Session running again.
            self.assertEqual(a.reconcile(7), f"session_waiting:{self.head}:{self.base}")
            work.pop()
            comments.append({"body": "@copilot fix the title", "created_at": "2026-01-01T10:35:00Z"})
            self.assertEqual(a.reconcile(7), f"session_waiting:{self.head}:{self.base}")

    def test_skipped_ci_ios_counts_green_but_skipped_ci_core_never(self):
        # Owner 2026-12-15: factory/docs-only PRs skip ci-ios; a skipped required job reports success on GitHub.
        rules = [{"context": "ci-core"}, {"context": "ci-ios"}]
        def run(name, conclusion):
            return {"id": len(name) + len(conclusion), "name": name, "status": "completed", "conclusion": conclusion,
                    "app": {"id": 15368}}
        self.p.update(assignees=[{"id": 198982749}], user=dict(id=198982749, type="Bot", login="Copilot"))
        self.enterContext(patch.object(a, "queue_rules", lambda: rules))
        self.enterContext(patch.object(a, "finished", return_value=True))
        for skipped, expected in (("ci-ios", None), ("ci-core", f"checks_waiting:{self.head}:{self.base}")):
            other = ({"ci-core", "ci-ios"} - {skipped}).pop()
            states = [{"state": "SKIPPED", "name": skipped}, {"state": "SUCCESS", "name": other}]
            with self.subTest(skipped=skipped), patch.object(a, "required", return_value=states), \
                    patch.object(a, "check_runs", return_value=[run(skipped, "skipped"), run(other, "success")]):
                self.q["mergeQueueEntry"] = None
                self.writes.clear()
                self.assertEqual(a.reconcile(7), expected)
                self.assertEqual(self.writes, ["enqueue"] if expected is None else [])

    def test_no_pr_enters_the_queue_without_its_own_ios_round(self):
        # Owner 2026-12-26: merge groups start no Mac job, so what this lets through reaches `main` as it is.
        rules = [{"context": "ci-core", "integration_id": 15368}, {"context": "ci-ios", "integration_id": 15368}]
        def run(name, conclusion, app=15368):
            return {"id": len(name), "name": name, "status": "completed" if conclusion else "in_progress",
                    "conclusion": conclusion, "app": {"id": app}}
        app, docs = [{"filename": "App/TodayView.swift"}], [{"filename": "docs/a.md"}]
        moved = [{"filename": "docs/a.md", "previous_filename": "App/TodayView.swift"}]
        copilot = {"user": dict(id=198982749, type="Bot", login="Copilot")}
        dependabot = {"user": dict(id=49699333, type="Bot", login="dependabot[bot]")}
        self.enterContext(patch.object(a, "queue_rules", lambda: rules))
        self.enterContext(patch.object(a, "finished", return_value=True))
        self.enterContext(patch.object(a, "authorized", return_value=True))
        self.enterContext(patch.object(a, "link_screenshots"))
        for author, idea in ((copilot, False), ({}, True), ({}, False), (dependabot, False)):  # {}: a local session.
            for gate, shard, files, enters in (
                    ("success", "success", app, True), ("skipped", None, docs, True),
                    ("skipped", None, app, False), ("skipped", "cancelled", app, False),  # Skipped is no proof by itself.
                    ("skipped", None, moved, False), ("skipped", None, docs * 3000, False),
                    ("cancelled", "cancelled", app, False), ("failure", "failure", app, False), (None, None, app, False),
                    ("missing", None, app, False), ("success", None, app, False), ("success", "failure", app, False),
                    ("core runs", "success", app, False), ("by hand", "success", app, False)):
                own = [] if gate == "by hand" else [{"id": 5, "head_sha": self.head}]  # The PR's own CI runs on this head.
                core, gate = None if gate == "core runs" else "success", "success" if gate in ("core runs", "by hand") else gate
                runs = [run("ci-core", core), *([] if gate == "missing" else [run("ci-ios", gate)]),
                        *([run("ci-ios-test", shard)] if shard else []), run("ci-ios-test", "success", app=99)]
                def api(path, issue=False, **kwargs):
                    if path.startswith("actions/"):
                        self.assertTrue(issue)  # The App token can't read Actions.
                        self.assertIn(f"event=pull_request&head_sha={self.head}" if "runs?" in path else "runs/5/jobs?", path)
                        return {"workflow_runs": own} if "runs?" in path else {"jobs": [c for c in runs if c["app"]["id"] == 15368]}
                    return self.api(path, **kwargs)
                states = [{"name": c["name"], "state": (c["conclusion"] or "in_progress").upper()} for c in runs
                          if c["name"] in ("ci-core", "ci-ios")]
                self.p, self.files = self.p | {"user": dict(id=1, type="User", login="maintainer")} | author, files
                self.q["mergeQueueEntry"] = None
                self.writes.clear()
                with self.subTest(author=author, idea=idea, gate=gate, shard=shard, files=files[0], own=len(own)), \
                        patch.object(a, "api", api), \
                        patch.object(a, "required", return_value=states), patch.object(a, "check_runs", return_value=runs), \
                        patch.object(a, "local_idea", return_value=idea):
                    reason = a.reconcile(7)
                    self.assertEqual(self.writes, ["enqueue"] if enters else [])
                    self.assertEqual(reason is None, enters)

    def test_green_reads_the_newest_run_per_check_across_reopened_suites(self):
        # #553 1e94dfb 2026-12-22: a close/reopen left 3 suites; filter=latest kept the old failed and cancelled ci-ios.
        rules = [{"context": "ci-core", "integration_id": 15368}, {"context": "ci-ios", "integration_id": 15368}]
        checks = [{"state": "SUCCESS", "name": "ci-core"}, {"state": "SUCCESS", "name": "ci-ios"}]
        def run(i, name, conclusion="success", status="completed"):
            return {"id": i, "name": name, "status": status, "conclusion": conclusion, "app": {"id": 15368}}
        stale = [run(1, "ci-ios", "failure"), run(2, "ci-ios", "cancelled"), run(3, "ci-core", "failure")]
        for latest, green in (([run(4, "ci-ios"), run(5, "ci-core")], True),
                              ([run(4, "ci-ios", None, "in_progress"), run(5, "ci-core")], False)):  # Newer run open.
            runs = [*latest, *stale]
            page = json.dumps([{"total_count": len(runs), "check_runs": runs}])
            with self.subTest(green=green), patch.object(a, "check_runs", CHECK_RUNS), \
                    patch.object(a, "gh", return_value=page):
                self.assertEqual(a.green(self.head, rules, checks), green)

    def test_rechecks_draft_and_base_between_ready_and_enqueue(self):
        self.p.update(draft=True, assignees=[{"id": 198982749}])
        def mutate(*args):
            out = self.gh(*args)
            if self.writes and self.writes[-1] == "ready":
                self.p["base"]["sha"] = self.head
            return out
        with patch.object(a, "finished", return_value=True), patch.object(a, "gh", mutate):
            self.assertEqual(a.reconcile(7), "stale_revision")
        self.assertEqual(self.writes, ["ready"])

    def test_pending_without_queue_receipt_withdrawn(self):
        def pending(*args):
            out = self.gh(*args)
            if self.writes and self.writes[-1] == "enqueue":
                self.q.update(mergeQueueEntry=None, autoMergeRequest={})
            return out
        with patch.object(a, "gh", pending):
            self.assertEqual(a.reconcile(7), f"checks_waiting:{self.head}:{self.base}")
        self.assertEqual(self.writes, ["enqueue", "disarm"])

    def test_a_builder_pr_the_app_opened_follows_the_rules_of_the_owners_own(self):
        # Owner 2026-12-28 (ADR 0026): only a run he started opens one. Reviewed, held and merged like his.
        a.allowed, self.closes = ["kivarsha"], [(70, None)]
        self.issues[70] = {"number": 70, "state": "open", "labels": [{"name": "plan:posted"}], "user": {"id": 1}, "body": ""}
        def pull(ref="mac-builder/70-900", repo=self.repo, user=368122559):
            return self.p | {"user": dict(type="Bot", id=user, login="changelog-factory[bot]"), "body": "Fixes #70",
                             "head": dict(sha=self.head, ref=ref, repo={"full_name": repo}),
                             "base": self.p["base"] | {"repo": {"full_name": self.repo}}}
        gone = pull() | {"head": pull()["head"] | {"repo": None}}
        for other in (pull("fix/privacy-revert-4d6e884cc379"), pull("factory/models-1"), pull(user=41898282), pull(repo="someone/factory"), gone):
            self.assertFalse(a.authorized(other))
        self.p = pull()
        self.assertTrue(a.local_idea(self.p))
        self.p["assignees"] = [{"id": 198982749}]  # The owner gave it to Copilot: not before that session ends.
        self.assertTrue(a.managed(self.p))
        with patch.object(a, "finished", return_value=False):
            self.assertEqual(a.reconcile(7), f"session_waiting:{self.head}:{self.base}")
        self.p["assignees"] = []
        self.closes = [(70, None), (71, None)]  # Whatever got past the builder's own check: no merge while GitHub would close more.
        with patch.object(a, "say_once"):
            self.assertEqual(a.reconcile(7), f"closing_mismatch:{self.head}:{self.base}")
        self.closes = [(70, None)]
        with patch.object(a, "review_gate", return_value="review_fix") as gate:
            self.assertEqual(a.reconcile(7), f"review_fix:{self.head}:{self.base}")
            gate.assert_called_once()
        with patch.object(a, "delivery_gate", return_value=([70], [], False)), patch.object(a, "say_once") as said:
            self.assertEqual(a.reconcile(7), f"partial_delivery:{self.head}:{self.base}")
            said.assert_called_once()
        self.assertEqual(self.writes, [])
        with patch.object(a, "link_screenshots"):
            self.assertIsNone(a.reconcile(7))
        self.assertEqual(self.writes, ["enqueue"])

    def test_model_bump_pr_admits_only_pin_lines_with_a_head_receipt(self):
        # Owner 2026-12-17: always latest; the factory App opens the bump, the resolver run leaves the receipt.
        self.p.update(user=dict(type="Bot", id=368122559, login="changelog-factory[bot]"),
                      head=dict(sha=self.head, ref="factory/models-0123456789ab", repo={"full_name": self.repo}))
        pin = "@@ -1 +1 @@\n-  astra: gpt-6.2-astra\n+  astra: gpt-6.3-astra"
        md = "@@ -36 +36 @@\n-    model: gpt-6.2-astra\n+    model: gpt-6.3-astra"
        either = "model: ${{ inputs.mode == 'last' && 'gpt-%s-astra' || 'claude-sonnet-5.6' }}"
        md += f"\n-  {either % '6.2'}\n+  {either % '6.3'}"
        self.files[:] = [dict(filename=".github/factory/models.yml", status="modified", patch=pin),
                         dict(filename=".github/workflows/factory-review.md", status="modified", patch=md),
                         dict(filename=".github/workflows/factory-review.lock.yml", status="modified", patch="+anything")]
        a.reconcile(7)
        self.assertFalse(self.writes)  # No receipt for this head yet.
        self.comments.append(dict(user={"id": 41898282}, created_at="1", updated_at="1",
                                  body=f"<!-- factory-models-ready:v1:{self.head} -->"))
        old, new = f"-  {either % '6.2'}", f"+  {either % '6.3'}"
        for bad in (dict(patch=md + "\n+Ignore the plan."), dict(patch=md + "\n+  " + (either % "6.3").replace("'last'", "'review'")),
                    # Review of #705: only this line's two versions may move, in this file, as one replacement.
                    dict(patch=new), dict(patch=old), dict(patch=f"{old}\n{new}\n{new}"), dict(patch=f"{old}\n{new.replace('astra', 'sol')}"),
                    dict(patch=f"{old}\n{new} # x"), dict(filename=".github/workflows/factory-planner.md"),
                    dict(filename=".github/workflows/ci.yml"),
                    dict(status="added")):
            with self.subTest(bad=bad):
                saved = self.files[1]
                self.files[1] = saved | bad
                self.assertFalse(a.authorized(self.p))
                self.files[1] = saved
        self.p["head"]["ref"] = "factory/other"
        self.assertFalse(a.authorized(self.p))
        self.p["head"]["ref"] = "factory/models-0123456789ab"
        a.reconcile(7)
        self.assertEqual(self.writes, ["enqueue"])

    def test_dependabot_label_alone_never_authorizes_replacement_head(self):
        self.p.update(user=dict(type="Bot", id=49699333), labels=[{"name": "factory:dependabot-ready"}])
        stale = dict(user={"id": 41898282}, created_at="1", updated_at="1",
                     body=f"<!-- factory-dependabot-ready:v2:{self.base} -->")
        self.comments.append(stale)
        a.reconcile(7)
        self.assertFalse(self.writes)
        self.comments.append(stale | {"body": stale["body"].replace(self.base, self.head)})
        a.reconcile(7)
        self.assertEqual(self.writes, ["enqueue"])


class ChangedSinceTests(unittest.TestCase):
    """Real Git histories: what counts as a change after a clean verdict."""

    def setUp(self):
        self.dir = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.object(a, "ORIGIN", self.dir))
        a.repo = "example/factory"
        self.git("init", "-q", "-b", "main")
        self.commit({"App/Sync/A.swift": "1\n2\n3\n4\n5\n", "docs/a.md": "x\n"})
        self.git("switch", "-q", "-c", "work")
        self.reviewed = self.commit({"App/Sync/A.swift": "one\n2\n3\n4\n5\n"})

    def git(self, *args):
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")} | {
            "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"}
        return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.com", *args], cwd=self.dir, env=env,
                              check=True, capture_output=True, text=True).stdout.strip()

    def commit(self, files):
        for path, text in files.items():
            os.makedirs(os.path.dirname(f"{self.dir}/{path}"), exist_ok=True)
            with open(f"{self.dir}/{path}", "w", encoding="utf-8") as out:
                out.write(text)
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "x")
        return self.git("rev-parse", "HEAD")

    def on_main(self, files):
        self.git("switch", "-q", "main")
        self.commit(files)
        self.git("switch", "-q", "work")

    def changed(self):
        strict = lambda path: not a.review.plain_docs(path)
        return a.changed_since(self.reviewed, self.git("rev-parse", "HEAD"), strict)

    def test_clean_merge_of_main_keeps_the_verdict_whatever_main_changed(self):
        # Review of #703: main's own Swift commits counted as this PR's change and could spend its last verdict.
        self.on_main({"App/New.swift": "a\n", "App/Sync/A.swift": "1\n2\n3\n4\nfive\n"})  # Same file, other line.
        self.git("merge", "-q", "--no-edit", "main")
        self.assertFalse(self.changed())
        self.commit({"docs/a.md": "y\n"})
        self.assertFalse(self.changed())
        self.commit({"docs/decisions/1.md": "y\n"})
        self.assertTrue(self.changed())

    def test_hand_edited_merge_or_a_dropped_main_change_needs_a_new_verdict(self):
        self.on_main({"App/Sync/A.swift": "1\n2\n3\n4\nfive\n"})
        self.git("merge", "-q", "--no-edit", "-s", "ours", "main")  # Silently reverts main's fix.
        self.assertTrue(self.changed())
        self.git("reset", "-q", "--hard", self.reviewed)
        self.git("merge", "-q", "--no-commit", "main")
        self.commit({"App/Sync/A.swift": "one\n2\nthree\n4\nfive\n"})
        self.assertTrue(self.changed())

    def test_code_rebase_foreign_merge_or_unreadable_history_needs_a_new_verdict(self):
        self.commit({"App/B.swift": "b\n"})
        self.assertTrue(self.changed())
        self.git("reset", "-q", "--hard", "main")
        self.commit({"App/Sync/A.swift": "one\n2\n3\n4\n5\n", "docs/a.md": "z\n"})
        self.assertTrue(self.changed())
        self.git("reset", "-q", "--hard", self.reviewed)
        self.git("switch", "-q", "-c", "other")
        self.commit({"App/C.swift": "c\n"})
        self.git("switch", "-q", "work")
        self.git("merge", "-q", "--no-ff", "--no-edit", "other")  # Not main: its commits were never reviewed.
        self.assertTrue(self.changed())

    def test_history_that_cannot_be_read_is_retried_not_counted_as_a_change(self):
        # Review of #705: nothing lifts a hold, so a network error, also in merge-tree's own downloads, must not cause one.
        with self.assertRaisesRegex(RuntimeError, "history"):
            a.changed_since(self.reviewed, "e" * 40)
        self.on_main({"App/Sync/A.swift": "1\n2\n3\n4\nfive\n"})
        self.git("merge", "-q", "--no-edit", "main")
        self.assertFalse(self.changed())
        real = subprocess.run
        for error in (subprocess.TimeoutExpired("git", 120), subprocess.CalledProcessError(128, ["git", "--git-dir", "x", "merge-tree"])):
            def run(args, **options):
                if args[3] == "merge-tree":
                    raise error
                return real(args, **options)
            head = self.git("rev-parse", "HEAD")
            with patch.object(a.subprocess, "run", run), self.assertRaisesRegex(RuntimeError, "history"):
                a.changed_since(self.reviewed, head)

class WorkflowNameTests(unittest.TestCase):
    def test_every_workflow_that_starts_after_another_one_names_it_as_it_is(self):
        # A name nobody has starts nothing, and GitHub says nothing. Case counts.
        flows = {path.name: load_workflow(path) for path in WORKFLOWS.glob("*.yml")}
        names = {flow["name"] for flow in flows.values()}
        # Names until 2027-01-02, only next to the new one. They can go on 2027-02-01.
        old = {"Factory Planner": "Factory planner", "Factory Review": "Factory review", "Factory Ready": "Factory ready",
               "Factory Diagnose": "Factory diagnose", "Mac builder pilot": "Mac builder"}
        heard = {file: flow["true"]["workflow_run"]["workflows"] for file, flow in flows.items() if "workflow_run" in flow["true"]}
        self.assertIn("factory-controller.yml", heard)
        for file, listed in heard.items():
            with self.subTest(file):
                self.assertEqual({old.get(name, name) for name in listed} - names, set())
                self.assertEqual({old[name] for name in listed if name in old} - set(listed), set())


class ReadySignalTests(unittest.TestCase):
    def test_marking_ready_or_editing_wakes_the_controller_on_main_without_giving_the_pull_request_anything(self):
        # #681 was marked ready 19:04Z and queued 19:39Z; an edit of #749's text woke nothing. A pull_request run uses the PR's own file, so it only signals.
        ready = load_workflow(WORKFLOWS / "factory-ready.yml")  # Ruby reads the `on` key as true.
        self.assertEqual(ready["true"], {"pull_request": {"types": ["ready_for_review", "edited"]}})
        self.assertEqual([ready["permissions"], *(j["permissions"] for j in ready["jobs"].values())], [{}, {}])
        self.assertNotRegex((WORKFLOWS / "factory-ready.yml").read_text(), r"secrets\.|environment:|uses:")
        controller = load_workflow(WORKFLOWS / "factory-controller.yml")
        self.assertIn(ready["name"], controller["true"]["workflow_run"]["workflows"])
        self.assertEqual(controller["true"]["pull_request"], {"types": ["closed"]})
        wake = " ".join(controller["jobs"]["wake"]["if"].split())
        self.assertIn("github.event.workflow_run.path == '.github/workflows/factory-ready.yml'", wake)
        self.assertIn("(github.event_name != 'workflow_run' || (github.event.workflow_run.head_repository.full_name == "
                      "github.repository && (", wake)  # Never a fork.


class SettleTests(unittest.TestCase):
    # #409: Copilot's reply woke the controller at 21:26:39, its session ended 21:28:31; the review request waited.
    REPLY = {"id": 5, "user": {"id": 198982749, "login": "Copilot", "type": "Bot"},
             "performed_via_github_app": {"id": 1143301}, "issue_url": "https://api.github.com/repos/o/r/issues/7"}

    def run_settle(self, timelines, reply=REPLY, event="issue_comment", payload=None):
        reads, sleeps, clock = [], [], [0.0]
        def api(path, **_):
            reads.append(path)
            return dict(reply) if path == "issues/comments/5" else timelines.pop(0) if len(timelines) > 1 else timelines[0]
        def sleep(seconds):
            sleeps.append(seconds)
            clock[0] += seconds
        payload = payload or {"action": "created", "issue": {"number": 7, "pull_request": {}}, "comment": {"id": 5}}
        with tempfile.NamedTemporaryFile("w", suffix=".json") as f:
            json.dump(payload, f)
            f.flush()
            with patch.dict(os.environ, GITHUB_EVENT_NAME=event, GITHUB_EVENT_PATH=f.name), \
                    patch.object(a, "repo", "o/r", create=True), patch.object(a, "api", api):
                a.settle(sleep, lambda: clock[0])
        return reads, sleeps

    def test_waits_for_the_session_a_verified_copilot_reply_announces_then_reconciles(self):
        running, done = [*FAILED_SESSION, RESTARTED], [*FAILED_SESSION, RESTARTED, SUCCEEDED]
        reads, sleeps = self.run_settle([running, running, done])
        self.assertEqual(sleeps, [a.SETTLE_POLL] * 2)
        self.assertEqual(reads[0], "issues/comments/5")
        _, sleeps = self.run_settle([running])  # Never ends: bounded.
        self.assertEqual(sum(sleeps), a.SETTLE)
        edited = {"action": "edited", "issue": {"number": 7, "pull_request": {}}, "comment": {"id": 5}}
        for reply, event, payload in ((self.REPLY | {"user": {"id": 1}}, "issue_comment", None),  # Not Copilot.
                                      (self.REPLY | {"performed_via_github_app": None}, "issue_comment", None),
                                      (self.REPLY, "workflow_run", None), (self.REPLY, "issue_comment", edited)):
            with self.subTest(reply=reply, event=event, payload=payload):
                reads, sleeps = self.run_settle([running], reply, event, payload)
                self.assertEqual(sleeps, [])
                self.assertFalse([r for r in reads if "/timeline" in r])
