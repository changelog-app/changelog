import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from scripts.factory import admission as a


class Ledger:
    """In-memory stand-in for the PR #154 rollout comment."""

    def __init__(self, mode="block"):
        self.state = "block" if mode == "block" else a.initial()
        self.calls = []

    def record(self, n, base, head, passed, real):
        self.calls.append((n, passed, real))
        if real and passed is not None:
            self.state = a.observe(self.state, n, base, head, passed)
        return self.mode

    def save(self, state):
        self.state = state

    @property
    def mode(self):
        return "block" if self.state == "block" else "warn"


class AdmissionTests(unittest.TestCase):
    head, base, repo = "a" * 40, "b" * 40, "example/factory"

    def setUp(self):
        a.repo, a.allowed = self.repo, ["maintainer"]
        self.q = dict(id="PR", headRefOid=self.head, isMergeQueueEnabled=True, mergeQueueEntry=None,
                      autoMergeRequest=None, timelineItems={"nodes": []}, closingIssuesReferences={"nodes": [], "totalCount": 0})
        self.p = dict(number=7, state="open", draft=False, title="", labels=[], assignees=[], changed_files=2,
                      head=dict(sha=self.head, ref="feat/sample", repo={"full_name": self.repo}),
                      base=dict(sha=self.base, ref="main"), user=dict(id=1, type="User", login="maintainer"))
        self.runs = [dict(id=i, name=n, app={"id": 6187041}, head_sha=self.head, status="completed",
                          conclusion="success", external_id=f"factory:v1:7:{self.base}:{self.head}")
                     for i, n in enumerate(sorted(a.trusted))]
        self.comments, self.writes, self.files = [], [], []
        self.ledger = Ledger()
        for key, value in dict(store=self.ledger, mode="block", observations={}, candidates={}).items():
            self.enterContext(patch.object(a, key, value))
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
        if path.startswith("pulls/7/files?"):
            return self.files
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
        bound = f"trusted_warned_privacy:policy_privacy:{self.head}:{self.base}"
        self.assertEqual(a.public_reason(self.p, bound), bound)
        for reason in (bound + "\nother=value", f"queue_failed:{self.base}", "synthetic diagnostic",
                       bound.replace("policy_privacy", "private-text"), bound.replace("privacy", "review")):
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
            self.assertTrue(a.reconcile(7).startswith("trusted_blocked_invariants:check_unverified:"))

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

    def test_warn_admits_with_fixed_codes_but_holds_still_win(self):
        a.mode, self.ledger.state = "warn", a.initial()
        self.runs[0].update(conclusion="failure", output={"summary": "private text"})
        self.runs[1].update(conclusion="failure", output={"summary": "plan_missing"})
        self.assertIsNone(a.reconcile(7))
        self.assertEqual(self.writes, ["enqueue"])
        self.assertEqual(a.observations[7], [f"trusted_warned_invariants:check_unverified:{self.head}:{self.base}",
                                             f"trusted_warned_plan-scope:plan_missing:{self.head}:{self.base}"])
        self.assertEqual(self.ledger.state["streak"], 0)
        self.p["labels"] = [{"name": "factory:halt"}]
        a.reconcile(7)
        self.assertEqual(self.writes, ["enqueue", "dequeue"])

    def test_canary_deviation_withdraws_even_in_warn_mode(self):
        a.mode, self.ledger.state = "warn", a.initial()
        self.q.update(mergeQueueEntry={"id": "Q"}, closingIssuesReferences={"totalCount": 1, "nodes": [
            {"author": {"login": "github-actions"}, "title": "Daily factory canary: 2026-12-14", "body": ""}]})
        self.runs[1].update(conclusion="failure", output={"summary": "plan_missing"})
        self.assertIn("plan-scope:plan_missing", a.reconcile(7))
        self.assertEqual(self.writes, ["dequeue"])
        self.q["closingIssuesReferences"]["nodes"][0]["title"] = "Unrelated bot issue"
        self.assertIsNone(a.reconcile(7))
        self.assertEqual(self.writes, ["dequeue", "enqueue"])

    def test_only_real_current_passes_credit_rollout(self):
        a.mode, self.ledger.state = "warn", a.initial()
        for change in ({"changed_files": 0}, {"user": dict(id=368122559, type="Bot", login="changelog-factory[bot]")},
                       {"labels": [{"name": "factory:canary"}]}, {"changed_files": 1}):
            with self.subTest(change=change):
                self.files[:] = [{"filename": "docs/factory-canary.md"}]
                with patch.dict(self.p, change):
                    a.inspect_trusted(7, self.p)
                self.assertFalse(self.ledger.calls[-1][2])
        self.files[:] = [{"filename": "App/Example.swift"}]
        self.runs[-1]["status"] = "in_progress"
        a.inspect_trusted(7, self.p)
        self.assertEqual(self.ledger.calls[-1], (7, None, True))
        self.runs[-1]["status"] = "completed"
        a.inspect_trusted(7, self.p)
        a.inspect_trusted(7, self.p)
        self.assertEqual(self.ledger.state, {"credited": [7], "failed": {}, "streak": 1})

    def test_ledger_resets_on_failure_and_latches_after_three_distinct_passes(self):
        sha = lambda c: c * 40
        state = a.observe(a.initial(), 1, sha("b"), sha("a"), True)
        state = a.observe(state, 1, sha("b"), sha("c"), True)
        state = a.observe(state, 2, sha("b"), sha("a"), False)
        self.assertEqual(state, {"credited": [1], "failed": {"2": sha("b") + sha("a")}, "streak": 0})
        for n in (2, 3, 4):
            state = a.observe(state, n, sha("b"), sha("a"), True)
        self.assertEqual(state, "block")
        self.assertEqual(a.observe(state, 5, sha("b"), sha("a"), False), "block")
        self.assertEqual(a.decode(a.encode(state)), "block")
        for body in ('{"credited":[7],"failed":{},"streak":2}', '{"credited":[],"failed":{},"streak":0} ', '"warn"'):
            with self.subTest(body=body), self.assertRaises(ValueError):
                a.decode(a.HEADER + body)

    def test_ledger_record_must_be_writer_authored_on_merged_pr_and_single_anchor(self):
        anchor = {"event": "labeled", "actor": {"id": a.WRITER_BOT}, "label": {"name": a.PREFIX + "IC_synthetic"}}
        bot = {"__typename": "Bot", "databaseId": a.WRITER_BOT}
        good = dict(body=a.encode(a.initial()), lastEditedAt=None, editor=None, author=bot,
                    repository={"nameWithOwner": self.repo}, pullRequest={"number": 154, "merged": True})
        for events, node in (([anchor], good), ([anchor, anchor], good), ([anchor | {"event": "unlabeled"}], good),
                             ([anchor | {"actor": {"id": 41898282}}], good), ([anchor], good | {"author": bot | {"databaseId": 1}}),
                             ([anchor], good | {"lastEditedAt": "t", "editor": {"__typename": "User"}}),
                             ([anchor], good | {"pullRequest": {"number": 155, "merged": True}})):
            with self.subTest(events=events, node=node), \
                    patch.object(a, "api", lambda *_, **__: events), \
                    patch.object(a, "gh", lambda *_: json.dumps({"data": {"node": node}})):
                if events == [anchor] and node is good:
                    self.assertEqual(a.Store().state, a.initial())
                else:
                    self.assertRaises(ValueError, a.Store)

    def test_unverified_ledger_withdraws_every_candidate(self):
        self.q["mergeQueueEntry"] = {"id": "Q"}
        output = Path(self.enterContext(tempfile.TemporaryDirectory())) / "output"
        env = dict(GH_REPO=self.repo, GH_TOKEN="t", ISSUE_TOKEN="i", ALLOWED_AUTHORS='["maintainer"]', GITHUB_OUTPUT=str(output))
        api = lambda path, **kw: [self.p] if path.startswith("pulls?") else self.api(path, **kw)
        with patch.dict(os.environ, env), patch.object(a, "api", api), patch.object(a, "Store", side_effect=ValueError):
            a.main()
        self.assertEqual(self.writes, ["dequeue"])
        self.assertEqual(output.read_text().splitlines(), [
            f"reasons=7:trusted_blocked_evidence:state_unverified:{self.head}:{self.base}", "trusted_mode=unverified"])
