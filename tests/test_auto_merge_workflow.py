import os
import unittest
from unittest.mock import patch

from scripts.factory import admission as a


class AdmissionTests(unittest.TestCase):
    head, base, repo = "a" * 40, "b" * 40, "example/factory"

    def setUp(self):
        a.repo, a.allowed = self.repo, ["maintainer"]
        self.q = dict(id="PR", headRefOid=self.head, isMergeQueueEnabled=True, mergeQueueEntry=None,
                      autoMergeRequest=None, timelineItems={"nodes": []})
        self.p = dict(number=7, state="open", draft=False, title="", labels=[], assignees=[],
                      head=dict(sha=self.head, ref="feat/sample", repo={"full_name": self.repo}),
                      base=dict(sha=self.base, ref="main"), user=dict(id=1, type="User", login="maintainer"))
        self.runs = [dict(id=i, name=n, app={"id": 6187041}, head_sha=self.head, status="completed",
                          conclusion="success", external_id=f"factory:v1:7:{self.base}:{self.head}")
                     for i, n in enumerate(sorted(a.trusted))]
        self.comments, self.writes = [], []
        self.enterContext(patch.dict(os.environ, FACTORY_CHECKS_APP_ID="6187041", FACTORY_APP_ID="123"))
        for key, value in dict(queue=lambda _: self.q, api=self.api, check_runs=lambda _: self.runs,
                               gh=self.gh, required=lambda _: [{"state": "SUCCESS", "name": "ci-core"}],
                               queue_rules=lambda: [{"context": "ci-core"}]).items():
            self.enterContext(patch.object(a, key, value))

    def api(self, path, **_):
        if path == "pulls/7":
            return self.p
        if path.startswith("issues/7/comments?"):
            return self.comments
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
        else:
            self.assertEqual(args, ("pr", "merge", "7", "--repo", self.repo, "--auto", "--match-head-commit", self.head))
            self.q["mergeQueueEntry"] = {"id": "Q"}
            self.writes.append("enqueue")

    def test_green_duplicate_wake_and_hold_withdrawal(self):
        a.reconcile(7)
        a.reconcile(7)
        self.assertEqual(self.writes, ["enqueue"])
        self.q["autoMergeRequest"] = {}
        self.p["labels"] = [{"name": "factory:halt"}]
        a.reconcile(7)
        self.assertEqual(self.writes, ["enqueue", "dequeue", "disarm"])

    def test_public_status_never_forwards_diagnostics_or_mismatched_revisions(self):
        bound = f"trusted_failed_privacy:{self.head}:{self.base}"
        self.assertEqual(a.public_reason(self.p, bound), bound)
        for reason in (bound + "\nother=value", f"queue_failed:{self.base}", "synthetic diagnostic"):
            self.assertEqual(a.public_reason(self.p, reason), "stale_revision")

    def test_failed_missing_stale_spoofed_or_pending_issuer_proof(self):
        latest = self.runs.pop()
        for change in (None, {"head_sha": self.base}, {"external_id": f"factory:v1:7:{self.head}:{self.head}"},
                       {"conclusion": "failure"}, {"app": {"id": 123}}, {"status": "in_progress"}):
            with self.subTest(change=change):
                self.runs[:] = self.runs[:3] + ([latest | change] if change else [])
                self.q["mergeQueueEntry"], self.q["autoMergeRequest"] = {}, {}
                self.writes.clear()
                reason = a.reconcile(7)
                self.assertTrue(reason.startswith("trusted_") and reason.endswith(f":{self.head}:{self.base}"))
                self.assertEqual(self.writes, ["dequeue", "disarm"])
        self.runs.append(latest | {"id": 100})
        self.assertIsNone(a.reconcile(7))
        with patch.dict(os.environ, FACTORY_APP_ID="6187041"):
            self.assertTrue(a.reconcile(7).startswith("trusted_unverified:"))

    def test_rechecks_draft_and_base_between_ready_and_enqueue(self):
        self.p.update(draft=True, assignees=[{"id": 198982749}])
        def mutate(*args):
            self.gh(*args)
            if self.writes[-1] == "ready":
                self.p["base"]["sha"] = self.head
        with patch.object(a, "finished", return_value=True), patch.object(a, "gh", mutate):
            self.assertEqual(a.reconcile(7), "stale_revision")
        self.assertEqual(self.writes, ["ready"])

    def test_pending_without_queue_receipt_withdrawn(self):
        def pending(*args):
            self.gh(*args)
            if self.writes[-1] == "enqueue":
                self.q.update(mergeQueueEntry=None, autoMergeRequest={})
        with patch.object(a, "gh", pending):
            self.assertEqual(a.reconcile(7), f"checks_waiting:{self.head}:{self.base}")
        self.assertEqual(self.writes, ["enqueue", "disarm"])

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
