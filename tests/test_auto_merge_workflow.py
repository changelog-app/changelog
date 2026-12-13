import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from urllib.parse import unquote

from tests.factory_fixtures import REPO
from scripts.factory.trusted_reasons import CHECK_REASONS


WORKFLOW = Path(__file__).resolve().parents[1] / ".github/workflows/factory-auto-merge.yml"
HEAD = "a" * 40
BASE = "b" * 40
OLDER = "c" * 40
START = "2026-01-01T10:00:00Z"
FINISH = "2026-01-01T10:05:00Z"
LATER = "2026-01-01T10:15:00Z"
APP = "changelog-factory[bot]"
CHECKS_APP = 6187041
CONTEXTS = ("factory/invariants", "factory/privacy", "factory/plan-scope", "factory/review")
OWNER = "synthetic-owner"
LINK = {"number": 9, "repository": {"owner": {"login": REPO.split("/")[0]}, "name": REPO.split("/")[1]}}
STATE_PREFIX = "factory:trusted-state-"
STATE_HEADER = "<!-- factory-trusted-rollout:v1 -->\n"
CHOICE = "<!-- factory-answer:v1:7681900192:7681957931:reaction:503529326:A -->"
BOT = 368122559


class AutoMergeWorkflowTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        source = subprocess.check_output(["ruby", "-ryaml", "-rjson", "-e",
                                         "puts JSON.generate(YAML.safe_load(File.read(ARGV[0])))", str(WORKFLOW)])
        cls.workflow = json.loads(source)
        cls.job = cls.workflow["jobs"]["enable"]
        cls.steps = {s["name"]: s for s in cls.job["steps"]}
        cls.script = compile(cls.steps["Reconcile native auto-merge"]["run"], str(WORKFLOW), "exec")

    def setUp(self):
        self.pulls, self.queue, self.last, self.writes = {}, {}, {}, []
        self.trusted = {}
        self.checks_app_id = str(CHECKS_APP)
        self.writer_app_id = "123"
        self.node = "IC_synthetic"
        self.anchor_events = [{"event": "labeled", "actor": {"id": BOT},
                               "label": {"name": STATE_PREFIX + self.node}}]
        self.state_comment = {
            "body": STATE_HEADER + '"block"', "lastEditedAt": None, "editor": None,
            "author": {"__typename": "Bot", "databaseId": BOT},
            "repository": {"nameWithOwner": REPO}, "pullRequest": {"number": 154, "merged": True},
        }
        self.add(7)
        self.rules = [{"type": "merge_queue"}, {"type": "required_status_checks", "parameters": {
            "required_status_checks": [{"context": n, "integration_id": 1} for n in ("ci-core", "ci-ios")]}}]
        self.checks = [{"name": n, "state": "SUCCESS"} for n in ("ci-core", "ci-ios")]
        self.no_checks = False
        self.runs = [{"name": c["name"], "app": {"id": 1}, "status": "completed", "conclusion": "success"}
                     for c in self.checks]
        self.work = [{"event": e, "created_at": t, "performed_via_github_app": {"id": 1143301}}
                     for e, t in zip(("copilot_work_started", "copilot_work_finished"), (START, FINISH))]
        self.inline = []
        self.push = START
        self.files, self.links, self.comments = [], [], []
        self.issue = {"state": "open", "labels": []}
        self.recovery = True
        self.verified = False
        self.token = "writer-test"
        self.pending_after_arm = False
        self.hook = lambda args: None
        self.fail_call = lambda args: False
        self.truncated = False

    def add(self, n, *, head=None, queued=False, armed=False, **change):
        head = head or (HEAD if n == 7 else f"{n:040x}")
        self.pulls[n] = {"number": n, "state": "open", "draft": False, "labels": [], "title": "Synthetic change",
                         "assignees": [], "user": {"id": 17, "login": OWNER, "type": "User"},
                         "head": {"ref": f"feat/test-{n}", "sha": head, "repo": {"full_name": REPO}},
                         "base": {"sha": BASE, "ref": "main"}, "changed_files": 0, "auto_merge": None} | change
        self.queue[n] = {"id": f"PR_{n}", "headRefOid": head, "isMergeQueueEnabled": True,
                         "mergeQueueEntry": {"id": f"Q_{n}"} if queued else None,
                         "autoMergeRequest": {"enabledBy": {"login": APP}} if armed else None}
        self.last[n] = []
        self.trusted[head] = [
            {"id": 100 + i, "name": name, "app": {"id": CHECKS_APP}, "status": "completed", "conclusion": "success",
             "head_sha": head, "external_id": f"factory:v1:{n}:{self.pulls[n]['base']['sha']}:{head}",
             "output": {"summary": "evaluation_incomplete"}}
            for i, name in enumerate(CONTEXTS)
        ]
        return self.pulls[n]

    def fixture(self, cmd, *, env, capture_output, text):
        tool, *args = cmd
        self.assertEqual(tool, "gh")
        route = next((a.removeprefix(f"repos/{REPO}/") for a in args if a.startswith(f"repos/{REPO}/")), "")
        state_read = args[:2] == ["api", "graphql"] and any("... on IssueComment" in arg for arg in args)
        state_write = args[:2] == ["api", "graphql"] and any("updateIssueComment" in arg for arg in args)
        issue_only = route.startswith(("issues/9", "issues/comments/7681966839", "labels/")) or args[0] == "label"
        self.assertEqual(env["GH_TOKEN"], "issue-test" if issue_only else self.token)
        self.hook(args)
        if self.fail_call(args):
            return subprocess.CompletedProcess(cmd, 1, "", "")
        result = None
        if state_write:
            self.assertEqual(args[-3], "id=" + self.node)
            self.state_comment["body"] = args[-1].removeprefix("body=")
        elif state_read:
            self.assertEqual(args[-1], "id=" + self.node)
            result = {"data": {"node": self.state_comment}}
        elif args[:2] == ["api", "graphql"]:
            query = next(a for a in args if a.startswith("query="))
            if "query=mutation" in query:
                self.assertIn("dequeuePullRequest(input:{id:$id})", query)
                n = int(args[-1].removeprefix("id=PR_"))
                self.queue[n]["mergeQueueEntry"] = None
                self.writes.append((n, "dequeue"))
            else:
                self.assertIn("ADDED_TO_MERGE_QUEUE_EVENT,REMOVED_FROM_MERGE_QUEUE_EVENT", query)
                self.assertIn("isMergeQueueEnabled", query)
                n = int(args[-1].removeprefix("n="))
                result = {"data": {"repository": {"pullRequest": self.queue[n] | {"timelineItems": {"nodes": self.last[n]}}}}}
        elif args[0] == "api":
            pages = "--slurp" in args
            if route.startswith("issues/154/events?"):
                result = self.anchor_events
            elif route == "issues/comments/7681966839":
                result = {"id": 7681966839, "issue_url": f"https://api.github.com/repos/{REPO}/issues/161",
                          "user": {"id": 41898282}, "created_at": START, "updated_at": START, "body": CHOICE}
            elif route == "issues/154/comments":
                self.state_comment["body"] = args[-1].removeprefix("body=")
                result = {"user": {"id": BOT}, "node_id": self.node}
            elif route == "issues/154/labels":
                self.anchor_events.append({"event": "labeled", "actor": {"id": BOT},
                                           "label": {"name": args[-1].removeprefix("labels[]=")}})
            elif route == "labels":
                self.assertEqual(args[-3], "name=" + STATE_PREFIX + self.node)
            elif "--method" in args:
                self.writes.append((int(route.split("/")[1]), route.split("/")[2]))
            elif route.startswith("pulls?"):
                result = list(self.pulls.values())
            elif route == "rules/branches/main":
                result = self.rules
            elif route.startswith("commits/") and "/check-runs?" in route:
                head = route.split("/")[1]
                result = {"check_runs": [c | {"id": i, "head_sha": head, "external_id": ""}
                                         for i, c in enumerate(self.runs, 1)] + self.trusted.get(head, [])}
                result["total_count"] = len(result["check_runs"]) + int(self.truncated)
            elif route.startswith("activity?"):
                ref = unquote(route.split("ref=")[1])
                head = next(p["head"] for p in self.pulls.values() if ref == "refs/heads/" + p["head"]["ref"])
                result = [{"ref": ref, "after": head["sha"], "timestamp": self.push}]
            elif "/files?" in route:
                result = self.files
            elif "/timeline?" in route:
                result = self.work
            elif "/comments?" in route:
                result = self.inline if route.startswith("pulls/") else self.comments
            elif route.startswith("pulls/"):
                result = self.pulls[int(route.split("/")[1])]
            elif route == "issues/9":
                result = self.issue
            elif route != "labels/factory%3Aparked":
                self.fail(f"Unexpected gh call: {args}")
            if pages:
                result = [result]
        elif args[0] == "label":
            self.writes.append((9, "label-create"))
        elif args[0] == "pr":
            action, n = args[1], int(args[2])
            if action == "view":
                result = {"closingIssuesReferences": self.links}
            elif action == "checks":
                if self.no_checks:
                    return subprocess.CompletedProcess(cmd, 1, "", "no required checks reported on the branch\n")
                result = self.checks
            elif action == "merge":
                if "--disable-auto" in args:
                    self.writes.append((n, "disarm"))
                    self.queue[n]["autoMergeRequest"] = None
                else:
                    self.assertEqual(args[3:], ["--repo", REPO, "--auto", "--match-head-commit", self.pulls[n]["head"]["sha"]])
                    self.writes.append((n, "arm"))
                    if self.pending_after_arm:
                        self.queue[n]["autoMergeRequest"] = {"enabledBy": {"login": APP}}
                    else:
                        self.queue[n]["mergeQueueEntry"] = {"id": f"Q_{n}"}
            elif action == "ready":
                self.pulls[n]["draft"] = "--undo" in args
                self.writes.append((n, "draft" if "--undo" in args else "ready"))
            elif action == "close":
                self.writes.append((n, "close"))
            else:
                self.fail(f"Unexpected gh call: {args}")
        else:
            self.fail(f"Unexpected gh call: {args}")
        return subprocess.CompletedProcess(cmd, 0, json.dumps(result), "")

    def sweep(self, *, error=False):
        self.writes.clear()
        with tempfile.TemporaryDirectory(dir=Path.cwd()) as directory:
            output = Path(directory) / "output"
            env = {"GH_REPO": REPO, "GH_TOKEN": self.token, "ISSUE_TOKEN": "issue-test",
                   "GITHUB_OUTPUT": str(output), "FACTORY_APP_ID": self.writer_app_id,
                   "FACTORY_CHECKS_APP_ID": self.checks_app_id, "ALLOWED_AUTHORS": json.dumps([OWNER]),
                   "MIGRATION_VERIFIED": str(self.verified).lower(), "RECOVERY_CLEAR": str(self.recovery).lower()}
            with patch.dict(os.environ, env), patch.object(subprocess, "run", self.fixture):
                self.scope = {}
                if error:
                    with self.assertRaises(SystemExit):
                        exec(self.script, self.scope)
                else:
                    exec(self.script, self.scope)
            self.outputs = dict(line.split("=", 1) for line in output.read_text().splitlines()) if output.exists() else {}
        return self.writes

    def test_independent_admissions_preserve_other_entries_and_do_not_repeat(self):
        self.add(8, head=OLDER)
        self.add(9, queued=True)
        self.assertEqual(self.sweep(), [(7, "arm"), (8, "arm")])
        self.assertEqual(self.sweep(), [])
        self.assertGreater(int(self.outputs["gh_operations"]), 3)

    def test_rollout_persists_distinct_passes_resets_and_latches(self):
        self.anchor_events.clear()
        self.add(7, changed_files=2)
        self.add(8, changed_files=2)
        self.assertEqual(self.sweep(), [(7, "arm"), (8, "arm")])
        self.assertEqual(self.outputs["trusted_mode"], "warn")
        self.assertEqual(self.sweep(), [])
        self.assertEqual(json.loads(self.state_comment["body"].removeprefix(STATE_HEADER))["streak"], 2)

        self.add(9, changed_files=2)
        self.trusted[self.pulls[9]["head"]["sha"]][-1]["conclusion"] = "failure"
        self.assertEqual(self.sweep(), [(9, "arm")])
        self.assertIn("9:trusted_warned_review:evaluation_incomplete:", self.outputs["reasons"])
        self.add(7, head=OLDER, changed_files=2)
        self.assertEqual(self.sweep(), [(7, "arm")])
        self.assertEqual(json.loads(self.state_comment["body"].removeprefix(STATE_HEADER))["streak"], 0)
        for n in (10, 11):
            self.add(n, changed_files=2)
            self.assertEqual(self.sweep(), [(n, "arm")])
            self.assertEqual(self.outputs["trusted_mode"], "warn")
        self.add(12, changed_files=2)
        self.assertEqual(self.sweep(), [(12, "arm"), (9, "dequeue")])
        self.assertEqual(self.outputs["trusted_mode"], "block")
        self.assertIn("9:trusted_blocked_review:evaluation_incomplete:", self.outputs["reasons"])
        self.trusted[OLDER].pop()
        self.assertEqual(self.sweep(), [(7, "dequeue")])
        self.assertEqual(self.outputs["trusted_mode"], "block")
        self.assertEqual(self.state_comment["body"], STATE_HEADER + '"block"')

    def test_warn_reports_current_failures_without_relaxing_native_holds(self):
        self.anchor_events.clear()
        self.draft(changed_files=2)
        self.add(8, queued=True, labels=[{"name": "factory:halt"}], changed_files=2)
        self.trusted[HEAD][1].update(conclusion="failure", output={"summary": "private text"})
        self.trusted[HEAD][2].update(conclusion="failure", output={"summary": "plan_missing"})
        other = self.pulls[8]["head"]["sha"]
        self.trusted[other][-1].update(conclusion="failure", output={"summary": "policy_halted"})
        self.assertEqual(self.sweep(), [(7, "ready"), (7, "arm"), (8, "dequeue")])
        self.assertEqual(set(self.outputs["reasons"].split()), {
            f"7:trusted_warned_privacy:check_unverified:{HEAD}:{BASE}",
            f"7:trusted_warned_plan-scope:plan_missing:{HEAD}:{BASE}",
            f"8:trusted_warned_review:policy_halted:{other}:{BASE}",
        })
        self.assertEqual(self.sweep(), [])
        self.assertEqual(self.scope["allowlist"], CHECK_REASONS)

    def test_wrong_issuer_and_stale_bindings_never_count_in_warn_mode(self):
        self.anchor_events.clear()
        for n in (7, 8, 9):
            self.add(n, changed_files=2)
        self.trusted[HEAD][0]["app"] = {"id": 123}
        self.trusted[self.pulls[8]["head"]["sha"]][0]["head_sha"] = OLDER
        self.trusted[self.pulls[9]["head"]["sha"]][0]["external_id"] = f"factory:v1:9:{OLDER}:{HEAD}"
        self.assertEqual(self.sweep(), [(7, "arm"), (8, "arm"), (9, "arm")])
        self.assertEqual(self.outputs["trusted_mode"], "warn")
        self.assertEqual(json.loads(self.state_comment["body"].removeprefix(STATE_HEADER))["credited"], [])

    def test_partial_run_pagination_cannot_restore_blocking(self):
        self.anchor_events.clear()
        self.truncated = True
        for n in (7, 8, 9):
            self.add(n, changed_files=2)
        self.assertEqual(self.sweep(), [(7, "arm"), (8, "arm"), (9, "arm")])
        self.assertEqual(self.outputs["trusted_mode"], "warn")
        self.assertEqual(json.loads(self.state_comment["body"].removeprefix(STATE_HEADER))["credited"], [])

    def test_sequential_pending_to_green_real_prs_reach_block(self):
        self.anchor_events.clear()
        for i, n in enumerate((7, 8, 9), 1):
            p = self.add(n, changed_files=2)
            runs = self.trusted[p["head"]["sha"]]
            review = runs.pop()
            self.assertEqual(self.sweep(), [(n, "arm")])
            self.assertEqual(self.outputs["trusted_mode"], "warn")
            self.assertIn(f"{n}:trusted_warned_review:check_pending:", self.outputs["reasons"])
            runs.append(review | {"status": "in_progress", "conclusion": None})
            self.assertEqual(self.sweep(), [])
            self.assertEqual(json.loads(self.state_comment["body"].removeprefix(STATE_HEADER))["streak"], i - 1)
            runs[-1] = review
            self.assertEqual(self.sweep(), [])
            self.assertEqual(self.outputs["trusted_mode"], "warn" if i < 3 else "block")
            del self.pulls[n]

    def test_prunes_closed_failures_but_keeps_open_receipts(self):
        self.anchor_events.clear()
        for n in (7, 8):
            self.add(n, changed_files=2)
            self.trusted[self.pulls[n]["head"]["sha"]][-1]["conclusion"] = "failure"
        self.assertEqual(self.sweep(), [(7, "arm"), (8, "arm")])
        self.assertEqual(set(json.loads(self.state_comment["body"].removeprefix(STATE_HEADER))["failed"]), {"7", "8"})
        del self.pulls[7]
        self.assertEqual(self.sweep(), [])
        self.assertEqual(set(json.loads(self.state_comment["body"].removeprefix(STATE_HEADER))["failed"]), {"8"})

    def test_rollout_excludes_daily_canary_empty_pr_and_smoke_recovery(self):
        self.anchor_events.clear()
        self.add(7, changed_files=1)
        self.files = [{"filename": "docs/factory-canary.md", "status": "modified"}]
        self.add(8, changed_files=0)
        p = self.add(9, changed_files=1, user={"id": 368122559, "type": "Bot", "login": APP},
                     labels=[{"name": t} for t in ("factory:revert", "factory:unblocker")])
        p["head"]["ref"] = "fix/smoke-revert-123"
        self.assertEqual(self.sweep(), [(7, "arm"), (8, "arm"), (9, "arm")])
        self.assertEqual(json.loads(self.state_comment["body"].removeprefix(STATE_HEADER))["credited"], [])

    def test_duplicate_anchor_or_missing_edited_or_corrupt_state_blocks_even_green(self):
        for defect in ("duplicate", "unlabeled", "spoofed_anchor", "missing", "edited", "spoofed_author",
                       "corrupt", "wrong_issue", "wrong_repo"):
            with self.subTest(defect=defect):
                self.setUp()
                self.add(7, queued=True, armed=True)
                if defect == "duplicate":
                    self.anchor_events *= 2
                elif defect == "unlabeled":
                    self.anchor_events.append(self.anchor_events[0] | {"event": "unlabeled"})
                elif defect == "spoofed_anchor":
                    self.anchor_events[0]["actor"]["id"] = 41898282
                elif defect == "missing":
                    self.state_comment = None
                elif defect == "edited":
                    self.state_comment.update(editor={"__typename": "User"}, lastEditedAt=FINISH)
                elif defect == "spoofed_author":
                    self.state_comment["author"]["databaseId"] = 41898282
                elif defect == "corrupt":
                    self.state_comment["body"] = STATE_HEADER + '{"credited":[7],"failed":{},"streak":2}'
                elif defect == "wrong_issue":
                    self.state_comment["pullRequest"]["number"] += 1
                elif defect == "wrong_repo":
                    self.state_comment["repository"]["nameWithOwner"] = "outside/repo"
                self.assertEqual(self.sweep(), [(7, "dequeue"), (7, "disarm")])
                self.assertEqual(self.outputs["trusted_mode"], "unverified")
                self.assertEqual(self.outputs["reasons"], f"7:trusted_blocked_evidence:state_unverified:{HEAD}:{BASE}")

    def test_unverified_state_write_never_readies_or_admits(self):
        self.anchor_events.clear()
        self.draft(changed_files=2)
        self.fail_call = lambda args: any("updateIssueComment" in arg for arg in args)
        self.assertEqual(self.sweep(), [])
        self.assertEqual(self.outputs["trusted_mode"], "unverified")
        self.assertEqual(self.outputs["reasons"], f"7:trusted_blocked_evidence:state_unverified:{HEAD}:{BASE}")

    def test_mid_sweep_state_loss_withdraws_previously_admitted_green_pr(self):
        self.add(8, queued=True)
        def lose_record(args):
            if args[:2] == ["api", f"repos/{REPO}/pulls/8"]:
                self.state_comment = None
        self.hook = lose_record
        self.assertEqual(self.sweep(), [(7, "arm"), (8, "dequeue"), (7, "dequeue")])
        self.assertEqual(self.outputs["trusted_mode"], "unverified")
        self.assertEqual(len(self.outputs["reasons"].split()), 2)

    def test_receipt_unreadable_is_not_fresh_warn_state(self):
        self.anchor_events.clear()
        self.add(7, queued=True)
        self.fail_call = lambda args: any("issues/comments/7681966839" in arg for arg in args)
        self.assertEqual(self.sweep(), [(7, "dequeue")])
        self.assertEqual(self.outputs["trusted_mode"], "unverified")

    def test_each_hold_withdraws_both_states_without_disturbing_peer(self):
        self.add(8, queued=True)
        for label in ("factory:halt", "factory:parked", "needs:decision", "factory:major-pending", "factory:rejected",
                      "blocked", "factory:blocked"):
            for queued, armed, expected in ((True, False, ["dequeue"]), (False, True, ["disarm"]),
                                           (True, True, ["dequeue", "disarm"]), (False, False, [])):
                with self.subTest(label=label, queued=queued, armed=armed):
                    self.add(7, queued=queued, armed=armed, labels=[{"name": label}])
                    self.assertEqual(self.sweep(), [(7, op) for op in expected])

    def test_failure_isolated_per_pr(self):
        self.add(8)
        self.fail_call = lambda a: a[:2] == ["api", f"repos/{REPO}/pulls/7"]
        self.assertEqual(self.sweep(error=True), [(8, "arm")])
        self.assertEqual((self.outputs["skipped"], self.outputs["reasons"]), ("7", "7:merge_error"))

    def test_queue_rules_verified_before_request_no_direct_merge_fallback(self):
        for bad in ([], self.rules[:1], self.rules + [{"type": "required_status_checks", "parameters": {
                    "required_status_checks": [{"context": "factory/review", "integration_id": 123}]}}]):
            with self.subTest(bad=bad):
                self.rules = bad
                self.add(7, armed=True)
                self.assertEqual(self.sweep(error=True), [(7, "disarm")])
        self.rules = [{"type": "merge_queue"}, {"type": "required_status_checks", "parameters": {
            "required_status_checks": [{"context": n} for n in ("ci-core", "ci-ios")]}}]
        def drop_rule(args):
            if args[:2] == ["api", f"repos/{REPO}/pulls/7"] and getattr(self, "seen", False):
                self.queue[7]["isMergeQueueEnabled"] = False
            if args[:2] == ["api", f"repos/{REPO}/pulls/7"]:
                self.seen = True
        self.hook = drop_rule
        self.assertEqual(self.sweep(error=True), [])

    def test_classic_merge_queue_needs_no_duplicate_ruleset_queue(self):
        self.rules = self.rules[1:]
        self.assertEqual(self.sweep(), [(7, "arm")])
        self.queue[7]["isMergeQueueEnabled"] = False
        self.assertEqual(self.sweep(error=True), [(7, "dequeue")])

    def test_native_entries_need_neither_clean_nor_base_update(self):
        self.add(7, mergeable_state="behind")
        self.assertEqual(self.sweep(), [(7, "arm")])

    def test_existing_writer_request_with_green_evidence_needs_fresh_admission(self):
        self.add(7, armed=True)
        self.assertEqual(self.sweep(), [(7, "disarm")])
        self.assertEqual(self.sweep(), [(7, "arm")])

    def test_writer_request_appearing_before_enqueue_is_withdrawn(self):
        reads = 0
        def arm_during_recheck(args):
            nonlocal reads
            if args[:2] == ["pr", "checks"]:
                reads += 1
                if reads == 2:
                    self.queue[7]["autoMergeRequest"] = {"enabledBy": {"login": APP}}
        self.hook = arm_during_recheck
        self.assertEqual(self.sweep(), [(7, "disarm")])

    def test_red_head_disarms_or_dequeues_but_pending_head_stays_queued(self):
        self.add(7, queued=True)
        self.add(8, armed=True)
        self.checks[-1]["state"] = "IN_PROGRESS"
        self.assertEqual(self.sweep(), [(8, "disarm")])
        self.add(8, armed=True)
        self.checks[-1]["state"] = "FAILURE"
        self.assertEqual(self.sweep(), [(7, "dequeue"), (8, "disarm")])
        self.assertEqual(self.outputs["reasons"], "7:checks_failed 8:checks_failed")

    def test_missing_trusted_context_withdraws_only_affected_pr(self):
        self.add(8, queued=True)
        for context in CONTEXTS:
            with self.subTest(context=context):
                self.add(7, queued=True, armed=True)
                self.trusted[HEAD] = [r for r in self.trusted[HEAD] if r["name"] != context]
                self.assertEqual(self.sweep(), [(7, "dequeue"), (7, "disarm")])
                self.assertEqual(self.outputs["reasons"], f"7:trusted_blocked_{context.split('/')[1]}:check_pending:{HEAD}:{BASE}")
                self.assertEqual(self.sweep(), [])

    def test_only_newest_id_from_trusted_issuer_counts(self):
        self.add(7, queued=True)
        runs = self.trusted[HEAD]
        green = runs[-1]
        red = green | {"id": green["id"] + 1, "conclusion": "failure"}
        runs.insert(0, red)
        runs.append(green | {"id": red["id"] + 5, "app": {"id": int(self.writer_app_id)}})
        self.assertEqual(self.sweep(), [(7, "dequeue")])
        self.assertEqual(self.outputs["reasons"], f"7:trusted_blocked_review:evaluation_incomplete:{HEAD}:{BASE}")
        runs.insert(1, green | {"id": red["id"] + 1})
        self.assertEqual(self.sweep(), [(7, "arm")])

    def test_unbound_or_incomplete_evidence_cannot_reuse_previous_success(self):
        for change in ({"head_sha": OLDER}, {"external_id": f"factory:v1:7:{BASE}:{OLDER}"},
                       {"external_id": f"factory:v1:7:{OLDER}:{HEAD}"},
                       {"external_id": f"factory:v1:8:{BASE}:{HEAD}"},
                       {"external_id": None}, {"status": "in_progress", "conclusion": None}):
            with self.subTest(change=change):
                self.draft()
                run = self.trusted[HEAD][-1]
                self.trusted[HEAD].append(run | {"id": run["id"] + 1} | change)
                self.assertEqual(self.sweep(), [])
                code = "check_pending" if "status" in change else "check_unverified"
                self.assertEqual(self.outputs["reasons"], f"7:trusted_blocked_review:{code}:{HEAD}:{BASE}")

    def test_trusted_issuer_must_be_numeric_checks_app(self):
        for issuer in (int(self.writer_app_id), str(CHECKS_APP)):
            with self.subTest(issuer=issuer):
                self.add(7, armed=True)
                self.trusted[HEAD][-1]["app"] = {"id": issuer}
                self.assertEqual(self.sweep(), [(7, "disarm")])
                self.assertEqual(self.outputs["reasons"], f"7:trusted_blocked_review:check_unverified:{HEAD}:{BASE}")

    def test_writer_cannot_serve_as_trusted_issuer(self):
        self.writer_app_id = self.checks_app_id
        self.add(7, queued=True, armed=True)
        self.assertEqual(self.sweep(), [(7, "dequeue"), (7, "disarm")])
        self.assertEqual(set(self.outputs["reasons"].split()), {
            f"7:trusted_blocked_{name.split('/')[1]}:check_unverified:{HEAD}:{BASE}" for name in CONTEXTS})

    def test_changed_trusted_result_blocks_ready_and_enqueue(self):
        for before_ready in (True, False):
            with self.subTest(before_ready=before_ready):
                self.draft()
                seen_pr = False
                def change(args):
                    nonlocal seen_pr
                    reread = args[:2] == ["api", f"repos/{REPO}/pulls/7"]
                    if (before_ready and reread and seen_pr) or (not before_ready and args[:2] == ["pr", "ready"]):
                        self.trusted[HEAD][-1]["conclusion"] = "failure"
                    seen_pr |= reread
                self.hook = change
                self.assertEqual(self.sweep(), [] if before_ready else [(7, "ready")])
                self.assertEqual(self.outputs["reasons"], f"7:trusted_blocked_review:evaluation_incomplete:{HEAD}:{BASE}")

    def test_base_change_after_ready_invalidates_green_proof_before_enqueue(self):
        p = self.draft()
        def move_base(args):
            if args[:2] == ["pr", "ready"]:
                p["base"]["sha"] = OLDER
        self.hook = move_base
        self.assertEqual(self.sweep(), [(7, "ready")])

    def test_unavailable_session_evidence_withdraws_known_requests(self):
        for path in ("/activity?", "/timeline?", "/pulls/7/comments?"):
            with self.subTest(path=path):
                self.add(7, queued=True, armed=True, assignees=[{"id": 198982749}])
                self.fail_call = lambda args: path in " ".join(args)
                self.assertEqual(self.sweep(error=True), [(7, "dequeue"), (7, "disarm")])
                self.assertEqual(self.outputs["reasons"], "7:merge_error")

    def test_scope_and_exact_revert_identity(self):
        bot = {"id": 368122559, "type": "Bot", "login": APP}
        p = self.add(7, user=bot, labels=[{"name": t} for t in ("factory:revert", "factory:unblocker")])
        p["head"]["ref"] = "fix/smoke-revert-123"
        self.assertEqual(self.sweep(), [(7, "arm")])
        for change in ({"user": bot | {"id": 17}}, {"user": bot | {"login": "stranger"}},
                       {"head": p["head"] | {"ref": "other"}}, {"head": p["head"] | {"repo": {"full_name": "org/fork"}}},
                       {"labels": p["labels"][:1]}, {"user": {"id": 17, "login": "stranger", "type": "User"}}):
            with self.subTest(change=change):
                self.pulls[7] = p | change
                self.queue[7]["mergeQueueEntry"] = None
                self.assertEqual(self.sweep(), [])
        self.add(7, user={"id": 49699333, "type": "Bot", "login": "dependabot[bot]"})
        self.assertEqual(self.sweep(), [])
        self.pulls[7]["labels"] = [{"name": "factory:dependabot-ready"}]
        self.assertEqual(self.sweep(), [(7, "arm")])

    def test_legacy_migration_requires_verified_app_and_fresh_reconciliation(self):
        self.add(7, armed=True)
        self.queue[7]["autoMergeRequest"]["enabledBy"]["login"] = "github-actions[bot]"
        self.assertEqual(self.sweep(), [])
        self.verified = True
        self.assertEqual(self.sweep(), [(7, "disarm")])
        self.assertEqual(self.sweep(), [(7, "arm")])

    def test_unverified_legacy_request_cannot_keep_failed_evidence(self):
        self.add(7, armed=True)
        self.queue[7]["autoMergeRequest"]["enabledBy"]["login"] = "github-actions[bot]"
        self.trusted[HEAD][-1]["conclusion"] = "failure"
        self.assertEqual(self.sweep(), [(7, "disarm")])
        self.assertEqual(self.outputs["reasons"], f"7:trusted_blocked_review:evaluation_incomplete:{HEAD}:{BASE}")

    def draft(self, **changes):
        return self.add(7, draft=True, assignees=[{"id": 198982749}], **changes)

    def test_finished_current_head_marks_ready_and_arms(self):
        self.draft()
        self.assertEqual(self.sweep(), [(7, "ready"), (7, "arm")])
        self.draft()["assignees"] = []
        self.assertEqual(self.sweep(), [])
        self.draft()
        self.push = LATER
        self.assertEqual(self.sweep(), [])
        self.assertEqual(self.outputs["reasons"], "7:session_waiting")
        self.push = FINISH
        self.assertEqual(self.sweep(), [])

    def test_managed_head_never_leaves_a_pending_auto_merge_request(self):
        self.add(7, assignees=[{"id": 198982749}])
        self.checks[-1]["state"] = "IN_PROGRESS"
        self.assertEqual(self.sweep(), [])
        self.checks[-1]["state"] = "SUCCESS"
        self.pending_after_arm = True
        self.assertEqual(self.sweep(), [(7, "arm"), (7, "disarm")])
        self.add(7, head=OLDER, armed=True, assignees=[{"id": 198982749}])
        self.push = LATER
        self.assertEqual(self.sweep(), [(7, "disarm")])
        self.assertEqual(self.outputs["reasons"], "7:session_waiting")

    def test_owner_request_without_queue_receipt_withdraws_pending_auto_merge(self):
        self.pending_after_arm = True
        self.assertEqual(self.sweep(), [(7, "arm"), (7, "disarm")])
        self.assertIsNone(self.queue[7]["autoMergeRequest"])

    def test_managed_postwrite_read_failure_attempts_both_withdrawals(self):
        self.add(7, assignees=[{"id": 198982749}])
        self.fail_call = lambda args: (7, "arm") in self.writes and args[:2] == ["api", "graphql"] and "mutation" not in args[3]
        self.assertEqual(self.sweep(error=True), [(7, "arm"), (7, "dequeue"), (7, "disarm")])

    def test_failed_merge_request_ignored_only_when_closed_or_confirmed_queued(self):
        self.fail_call = lambda args: args[:2] == ["pr", "merge"]
        self.assertEqual(self.sweep(error=True), [])
        self.hook = lambda args: self.pulls[7].update(state="closed") if self.fail_call(args) else None
        self.assertEqual(self.sweep(), [])

    def test_ambiguous_finish_or_new_request_never_readies_or_keeps_entry(self):
        original = self.work
        for work, inline in (([], []), (original[:1], []), (original[::-1] + original, []),
                             (original[:1] + [original[1] | {"performed_via_github_app": {"id": 1}}], []),
                             (original + [{"event": "convert_to_draft", "created_at": FINISH}], []),
                             (original + [{"event": "reviewed", "body": "@Copilot change", "submitted_at": FINISH}], []),
                             (original, [{"body": "@copilot change", "updated_at": LATER}])):
            with self.subTest(work=work, inline=inline):
                self.work, self.inline = work, inline
                self.draft()
                self.assertEqual(self.sweep(), [])
                self.pulls[7]["draft"] = False
                self.queue[7]["mergeQueueEntry"] = {"id": "Q_7"}
                self.assertEqual(self.sweep(), [(7, "dequeue")])

    def test_draft_requires_current_success_for_all_required_contexts(self):
        self.draft()
        self.no_checks = True
        self.assertEqual(self.sweep(), [])
        self.assertEqual(self.outputs["reasons"], "7:checks_waiting")
        self.no_checks = False
        self.checks.pop()
        self.assertEqual(self.sweep(), [])
        self.checks.append({"name": "ci-ios", "state": "PENDING"})
        self.assertEqual(self.sweep(), [])
        self.checks[-1]["state"] = "SUCCESS"
        self.runs[-1]["app"]["id"] = 2
        self.assertEqual(self.sweep(), [])
        self.assertEqual(self.outputs["reasons"], "7:checks_waiting")

    def test_completed_pr_without_reported_checks_requests_native_auto_merge(self):
        self.no_checks = True
        self.assertEqual(self.sweep(), [(7, "arm")])

    def test_mid_sweep_change_prevents_ready_or_arm(self):
        for during, expected in (("checks", []), ("ready", [(7, "ready")])):
            with self.subTest(during=during):
                p = self.draft()
                def change(args):
                    if args[:2] == ["pr", during]:
                        p["labels"] = [{"name": "factory:halt"}]
                self.hook = change
                self.assertEqual(self.sweep(), expected)

    def removal(self, *, parent=HEAD, reason="failed_checks", actor="github", time=FINISH):
        return {"__typename": "RemovedFromMergeQueueEvent", "reason": reason, "createdAt": time,
                "actor": {"login": actor}, "beforeCommit": {"oid": "d" * 40, "parents": {
                    "totalCount": 2, "nodes": [{"oid": BASE}, {"oid": parent}]}}}

    def test_repeated_discovery_of_failed_group_blocks_same_head_only(self):
        self.last[7] = [self.removal()]
        self.add(8)
        self.assertEqual(self.sweep(), [(8, "arm")])
        self.assertEqual(self.outputs["reasons"], f"7:queue_failed:{HEAD}")
        self.assertEqual(self.sweep(), [])
        self.add(7, head=OLDER)
        self.last[7] = [self.removal()]
        self.push = LATER
        self.assertEqual(self.sweep(), [(7, "arm")])

    def test_ambiguous_group_history_not_permission_to_enqueue(self):
        self.last[7] = [self.removal(parent=OLDER)]
        self.assertEqual(self.sweep(), [])
        self.push = LATER
        self.last[7][0]["beforeCommit"] = None
        self.assertEqual(self.sweep(), [])

    def test_hold_release_does_not_classify_own_manual_dequeue_as_failure(self):
        self.last[7] = [self.removal(reason="manual", actor=APP)]
        self.assertEqual(self.sweep(), [(7, "arm")])
        self.queue[7]["mergeQueueEntry"] = None
        self.last[7] = [self.removal(reason="manual", actor=OWNER)]
        self.assertEqual(self.sweep(), [])

    def test_blocked_real_changes_park_issue_keep_draft_and_comment_once(self):
        self.draft(title="Blocked: synthetic", changed_files=1)
        self.pulls[7]["draft"] = False
        self.files = [{"filename": ".swift-version", "previous_filename": "App/Feature.swift", "status": "renamed"}]
        self.links = [LINK]
        self.assertEqual(self.sweep(), [(7, "draft"), (9, "labels"), (9, "comments"), (7, "comments")])
        self.issue["labels"] = [{"name": "factory:parked"}]
        self.comments = [{"user": {"id": 41898282}, "body": s} for s in (
            "Copilot reported blocked work in #7. The issue stays open for manual review.",
            "Keeping this draft open because it contains changes beyond toolchain pins. The blocker needs manual review.")]
        self.assertEqual(self.sweep(), [])

    def test_blocked_placeholder_only_closes_with_complete_verified_diff(self):
        self.draft(title="Blocked: synthetic", changed_files=1)
        self.links = [LINK]
        self.recovery = False
        self.assertEqual(self.sweep(), [])
        self.recovery = True
        self.assertEqual(self.sweep(error=True), [])
        self.files = [{"filename": ".swift-version", "status": "renamed"}]
        self.assertEqual(self.sweep(error=True), [])
        self.files = [{"filename": ".swift-version", "status": "added"}]
        self.fail_call = lambda args: "labels/factory%3Aparked" in " ".join(args)
        self.assertEqual(self.sweep(), [(9, "label-create"), (9, "labels"), (9, "comments"), (7, "close")])
        self.pulls[7]["labels"] = [{"name": "factory:halt"}]
        self.assertEqual(self.sweep(), [])

    def test_blocked_placeholder_never_parks_ambiguous_or_halted_target(self):
        self.draft(title="Blocked: synthetic")
        for links, issue in (([LINK, LINK | {"number": 12}], self.issue),
                             ([LINK | {"repository": {"owner": {"login": "outside"}, "name": "repo"}}], self.issue),
                             ([LINK], self.issue | {"labels": [{"name": "factory:halt"}]}),
                             ([LINK], self.issue | {"state": "closed"})):
            self.links, self.issue = links, issue
            self.assertEqual(self.sweep(), [(7, "close")])
        self.hook = lambda args: self.pulls[7]["head"].update(sha=OLDER) if "/files?" in " ".join(args) else None
        self.assertEqual(self.sweep(), [])

    def test_trusted_triggers_and_writer_mint_only(self):
        self.assertEqual(set(self.workflow.get("on", self.workflow.get("true"))), {"workflow_call", "workflow_dispatch"})
        self.assertNotIn("actions/checkout", WORKFLOW.read_text())
        self.assertIn("github.run_attempt == 1", self.job["if"])
        self.assertIn("refs/heads/main", self.job["if"])
        self.assertEqual(self.job["environment"], "factory-write")
        step = self.steps["Reconcile native auto-merge"]
        self.assertEqual(step["if"], "${{ !inputs.dry_run }}")
        self.assertEqual(step["env"]["GH_TOKEN"], "${{ steps.app-token.outputs.token }}")
        self.assertEqual(step["env"]["FACTORY_CHECKS_APP_ID"], "${{ vars.FACTORY_CHECKS_APP_ID || '6187041' }}")
        self.assertEqual(self.steps["Read merge queue with the writer token"]["if"], "inputs.dry_run")
        self.assertNotIn("continue-on-error", self.steps["Mint factory write token"])
        self.token = ""
        self.assertEqual(self.sweep(error=True), [])


if __name__ == "__main__":
    unittest.main()
