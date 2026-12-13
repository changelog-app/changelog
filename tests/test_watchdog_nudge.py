import json
import os
from pathlib import Path
import subprocess
import unittest
from unittest.mock import mock_open, patch

from tests.test_assignment_isolation import load_workflow

WORKFLOW = Path(__file__).resolve().parents[1] / ".github/workflows/factory-watchdog.yml"
REPO = "owner/changelog"
ROOT = f"repos/{REPO}"
SHA = "a" * 40
BASE = "b" * 40
OWNER = {"type": "User", "id": 10, "login": "factory-lead"}
COPILOT = {"type": "Bot", "id": 198982749, "login": "copilot-swe-agent[bot]"}
PR = {"number": 7, "head": {"repo": {"full_name": REPO}, "sha": SHA},
      "base": {"ref": "main", "sha": BASE}, "user": COPILOT, "assignees": [], "state": "open",
      "title": "Synthetic $(echo unsafe) title", "labels": [], "mergeable_state": "dirty"}
CI = {"name": "ci-core", "head_sha": SHA, "app": {"id": 15368},
      "status": "completed", "conclusion": "failure"}
START = {"event": "copilot_work_started", "created_at": "2026-01-01T00:00:00Z",
         "performed_via_github_app": {"id": 1143301}}
FINISH = START | {"event": "copilot_work_finished", "created_at": "2026-01-01T00:01:00Z"}


def body(sha, *, queue=False, checks="", trusted=""):
    problem = "failed merge-group checks" if queue else "merge conflict or failed required checks"
    if trusted:
        problem = f"trusted factory check ({trusted})"
    if checks:
        problem += f" ({checks})"
    return (f"@copilot Repair the {problem} on PR #7 at {sha}.\n\n"
            f"<!-- factory-watchdog:nudge:v1:{sha} -->")


def comment(sha, user=OWNER):
    return {"body": body(sha), "user": user}


class WatchdogNudgeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.workflow = load_workflow(WORKFLOW)
        cls.job = cls.workflow["jobs"]["nudge"]
        cls.script = cls.job["steps"][0]["run"]

    def test_ci_completion_enables_only_main_nudges(self):
        self.assertNotIn("workflow_run", self.workflow["true"])
        self.assertEqual(self.job["needs"], ["watchdog", "merge"])
        self.assertEqual(self.job["steps"][0]["env"]["MERGE_REASONS"], "${{ needs.merge.outputs.reasons }}")
        self.assertEqual(self.job["if"], "!cancelled() && needs.watchdog.result == 'success' && "
                         "needs.watchdog.outputs.recovery_clear == 'true' && github.run_attempt == 1 && "
                         "vars.FACTORY_ASSIGN_ENABLED == 'true' && github.ref == 'refs/heads/main' "
                         "&& !inputs.probe_pr && !inputs.merge_only && (inputs.tick == true || github.event_name == 'workflow_dispatch') && "
                         "!(github.event_name == 'workflow_run' && github.event.workflow_run.name == 'CI iOS')")

    def execute(self, *, pr=PR, live=None, final=None, timeline=(), comments=(), principal=OWNER,
                runs=(), broken_route=None, first_bad=False, event=None, queued=False, observations="",
                merge="", armed=False):
        writes = []
        live_pulls = iter([live or pr, final or live or pr])
        responses = {
            f"{ROOT}/pulls?state=open&base=main&per_page=100": [[*([{"number": 8}] if first_bad else []), pr]],
            f"{ROOT}/commits/{SHA}/check-runs?filter=latest&per_page=100": [
                {"check_runs": runs[:100]}, {"check_runs": runs[100:]}],
            f"{ROOT}/issues/7/timeline?per_page=100": [[], timeline],
            f"{ROOT}/issues/7/comments?per_page=100": [[], comments],
            f"{ROOT}/rules/branches/main": [[{"type": "required_status_checks", "parameters": {
                "required_status_checks": [{"context": "ci-core", "integration_id": 15368}]
            }}]],
        }

        def gh(args, **kwargs):
            cmd, api, path, *flags = args
            self.assertEqual((cmd, api), ("gh", "api"))
            self.assertNotIn("COMMENT_TOKEN", kwargs["env"])
            uses_pat = path == "user" or flags[:2] == ["--method", "POST"]
            self.assertEqual(kwargs["env"]["GH_TOKEN"], "comment" if uses_pat else "read")
            if path in ("user", "users/factory-lead"):
                self.assertEqual(flags, [])
                value = principal if path == "user" else OWNER
            elif path == "graphql":
                self.assertEqual(flags[0], "-f")
                self.assertIn("timelineItems(last:1", flags[1])
                self.assertEqual(flags[-1], "number=7")
                value = {"data": {"repository": {"pullRequest": {
                    "headRefOid": SHA, "mergeQueueEntry": {"id": "entry"} if queued else None,
                    "autoMergeRequest": {"enabledAt": "now"} if armed else None,
                    "timelineItems": {"nodes": [event] if event else []},
                }}}}
            elif path == f"{ROOT}/issues/7/comments":
                self.assertEqual(flags[:-1], ["--method", "POST", "-f"])
                writes.append(flags[-1])
                value = {"user": principal, "body": flags[-1].removeprefix("body=")}
            elif path == f"{ROOT}/pulls/7":
                self.assertEqual(flags, [])
                value = next(live_pulls)
            else:
                self.assertEqual(flags, ["--paginate", "--slurp"])
                value = responses[path]
            return subprocess.CompletedProcess(args, int(path == broken_route), json.dumps(value), "")

        with patch.dict(os.environ, {"GH_REPO": REPO, "ALLOWED_AUTHORS": '["factory-lead"]',
                                     "FACTORY_OWNER_LOGIN": "Factory-Lead", "WATCHDOG_REASONS": observations,
                                     "MERGE_REASONS": merge,
                                     "GH_TOKEN": "read", "COMMENT_TOKEN": "comment", "GITHUB_OUTPUT": "output"}), \
             patch("subprocess.run", side_effect=gh), patch("builtins.open", mock_open()) as output:
            exec(self.script, {})
            values = dict(line.split("=", 1) for line in
                          "".join(call.args[0] for call in output().write.call_args_list).splitlines())
            self.assertGreater(int(values["gh_operations"]), 0)
            self.skipped = values.get("skipped", "")
            self.reasons = values.get("reasons", "")
            self.retries = values.get("retries", "")
        return writes

    def test_posts_only_fixed_request_for_same_head_conflict_or_required_failure(self):
        for pr, checks in ((PR, []), (PR | {"user": OWNER, "assignees": [OWNER, COPILOT],
                                            "mergeable_state": "clean"}, [CI])):
            with self.subTest(pr=pr):
                self.assertEqual(self.execute(pr=pr, runs=checks, timeline=[START, FINISH]), ["body=" + body(SHA)])
        for check in (CI | {"app": {"id": 99}}, CI | {"name": "optional"}, CI | {"head_sha": "b" * 40},
                      CI | {"status": "in_progress"}, CI | {"conclusion": "success"}):
            with self.subTest(check=check):
                self.assertEqual(self.execute(pr=PR | {"mergeable_state": "clean"}, runs=[check]), [])
        runs = [CI | {"name": "optional"}] * 100 + [CI]
        self.assertEqual(self.execute(pr=PR | {"mergeable_state": "clean"}, runs=runs), ["body=" + body(SHA)])
        self.assertEqual(self.execute(live=PR | {"mergeable_state": "clean"}, runs=[]), [])
        self.assertEqual(self.execute(live=PR | {"mergeable_state": "clean"}, runs=runs,
                                      final=PR | {"head": PR["head"] | {"sha": "c" * 40}}), [])

    def test_revalidates_eligibility_head_and_conflict_before_post(self):
        changes = [{"labels": [{"name": label}]} for label in (
            "factory:halt", "factory:parked", "factory:blocked", "needs:decision", "factory:rejected",
            "factory:major-pending", "blocked", "new-label")]
        changes += [{"base": {"ref": "other"}}, {"head": PR["head"] | {"repo": {"full_name": "fork/changelog"}}},
                    {"head": PR["head"] | {"sha": "b" * 40}}, {"title": "Blocked: decision"},
                    {"user": OWNER}, {"user": OWNER | {"login": "outsider"}, "assignees": [COPILOT]},
                    {"user": COPILOT | {"type": "User"}}, {"state": "closed"}, {"mergeable_state": "clean"}]
        for change in changes:
            with self.subTest(change=change):
                self.assertEqual(self.execute(final=PR | change), [])
                self.assertEqual(self.reasons, "7:stale_revision")
        self.assertEqual(self.execute(pr=PR | {"head": PR["head"] | {"sha": "$(echo unsafe)"}}), [])
        self.assertEqual(self.execute(pr=PR | {"number": "7 $(echo unsafe)"}), [])

    def test_failed_merge_group_requests_one_repair_even_when_pr_checks_pass(self):
        removal = {"__typename": "RemovedFromMergeQueueEvent", "reason": "failed_checks",
                   "beforeCommit": {"oid": "d" * 40, "parents": {"nodes": [{"oid": "b" * 40}, {"oid": SHA}]}}}
        opts = {"pr": PR | {"mergeable_state": "clean"}, "event": removal,
                "observations": f"7:queue_failed:{SHA}"}
        self.assertEqual(self.execute(**opts), ["body=" + body(SHA, queue=True)])
        self.assertEqual(self.reasons, f"7:queue_repair_sent:{SHA}")
        group = removal["beforeCommit"]["oid"]
        details = f" 7:queue_ci-ios:{SHA}:{group} 7:queue_ci-core:{SHA}:{'c' * 40}"
        self.assertEqual(self.execute(**(opts | {"observations": opts["observations"] + details})),
                         ["body=" + body(SHA, queue=True, checks="ci-ios")])
        sent = {"user": OWNER, "body": body(SHA, queue=True, checks="ci-ios")}
        self.assertEqual(self.execute(**opts, comments=[sent]), [])
        self.assertEqual(self.reasons, f"7:queue_repair_sent:{SHA}")
        self.assertEqual(self.execute(**opts, comments=[comment("b" * 40), comment("c" * 40)]), [])
        self.assertEqual(self.reasons, f"7:queue_repair_limit:{SHA}")
        for change in ({"queued": True}, {"event": {"__typename": "AddedToMergeQueueEvent"}},
                       {"timeline": [START]}, {"final": PR | {"labels": [{"name": "factory:halt"}]}},
                       {"event": removal | {"beforeCommit": {"parents": {"nodes": [{"oid": SHA}, {"oid": "b"*40}]}}}},
                       *({"event": removal | {"reason": r}} for r in ("manual", "merge_conflict", None))):
            with self.subTest(change=change):
                self.assertEqual(self.execute(**(opts | change)), [])
        self.assertEqual(self.execute(event=removal | {"reason": "manual"}), [])

    def test_unpaired_or_ambiguous_work_events_block(self):
        for timeline in ([START], [FINISH], [START, FINISH, START | {"created_at": "2026-01-01T00:02:00Z"}],
                         [START, FINISH | {"performed_via_github_app": {"id": 12}}]):
            with self.subTest(timeline=timeline):
                self.assertEqual(self.execute(timeline=timeline), [])
                self.assertEqual(self.reasons, "7:session_waiting")
        self.assertEqual(self.execute(broken_route=f"{ROOT}/issues/7/timeline?per_page=100"), [])
        self.assertEqual(self.skipped, "7")
        self.assertEqual(self.reasons, "7:watchdog_error")
        self.assertEqual(self.execute(first_bad=True), ["body=" + body(SHA)])
        self.assertEqual(self.skipped, "8")

    def test_trusted_gate_repair_rechecks_context_revision_queue_and_shared_budget(self):
        red = CI | {"id": 20, "app": {"id": 6187041}, "name": "factory/review",
                    "external_id": f"factory:v1:7:{BASE}:{SHA}"}
        clean = PR | {"mergeable_state": "clean"}
        actor = {"login": "changelog-factory[bot]", "databaseId": 368122559}
        removal = {"__typename": "RemovedFromMergeQueueEvent", "reason": "MANUAL", "actor": actor, "beforeCommit": None}
        failed = f"7:trusted_blocked_review:tree_incomplete:{SHA}:{BASE}"
        opts = {"pr": clean, "event": removal, "runs": [red], "merge": f"8:merge_error {failed}"}
        text = body(SHA, trusted="factory/review")
        self.assertEqual(self.execute(**opts, comments=[comment("c" * 40)]), ["body=" + text])
        self.assertEqual(self.retries, "7:repair:0")
        for change in (
            {"runs": [red, red | {"id": 21, "conclusion": "success"}]},
            {"runs": [red | {"app": {"id": 999}}]}, {"runs": [red | {"external_id": ""}]},
            {"runs": [red | {"head_sha": BASE}]}, {"runs": [red | {"status": "in_progress"}]},
            {"queued": True}, {"armed": True},
            {"merge": failed.replace(BASE, "c" * 40)}, {"merge": failed.replace("review", "unsafe")},
            {"merge": failed.replace("blocked", "warned")},
            {"merge": "", "observations": failed}, {"merge": f"7:merge_error {failed.replace('7:', '8:', 1)}"},
            {"timeline": [START]},
            {"final": clean | {"base": {"ref": "main", "sha": "c" * 40}}},
            {"final": clean | {"labels": [{"name": "factory:halt"}]}},
            {"event": removal | {"actor": actor | {"databaseId": 9}}},
            {"comments": [{"user": OWNER, "body": text}]},
            {"comments": [comment("c" * 40), comment("d" * 40)]},
        ):
            with self.subTest(change=change):
                self.assertEqual(self.execute(**(opts | change)), [])

    def test_missing_or_stale_trusted_check_waits_for_publisher(self):
        core = CI | {"id": 3, "conclusion": "success", "completed_at": "2026-01-01T10:00:00Z"}
        stale = CI | {"id": 4, "name": "factory/privacy", "app": {"id": 6187041},
                      "external_id": f"factory:v1:7:{'c' * 40}:{SHA}"}
        opts = {"pr": PR | {"mergeable_state": "clean"}, "merge": f"7:trusted_blocked_privacy:check_unverified:{SHA}:{BASE}"}
        for evidence in ([core], [stale, core], [stale | {"app": {"id": 1}}, core]):
            self.assertEqual(self.execute(**opts, runs=evidence), ["body=" + body(SHA, trusted="factory/privacy")])
        self.assertEqual(self.execute(**(opts | {"merge": opts["merge"].replace("check_unverified", "check_pending")}),
                                      runs=[core]), ["body=" + body(SHA, trusted="factory/privacy")])
        for evidence in ([], [core | {"status": "in_progress"}], [core | {"completed_at": "2099-01-01T00:00:00Z"}],
                         [core, stale | {"status": "in_progress", "external_id": f"factory:v1:7:{BASE}:{SHA}"}]):
            self.assertEqual(self.execute(**opts, runs=evidence), [])

    def test_only_exact_owner_requests_consume_per_head_and_per_pr_budget(self):
        old = comment("b" * 40)
        fake = [comment(SHA, OWNER | {"id": 77}), comment(SHA, COPILOT),
                old | {"body": "copied: " + body(SHA)}, old | {"body": body(SHA).replace("#7", "#8")},
                old | {"body": body(SHA).replace(SHA, "b" * 40, 1)}]
        self.assertEqual(self.execute(comments=[old, old, *fake]), ["body=" + body(SHA)])
        self.assertEqual(self.retries, "7:repair:0")
        for comments, code in (([comment(SHA)], "repair_sent"), ([old, comment("c" * 40)], "repair_limit")):
            self.assertEqual(self.execute(comments=comments), [])
            self.assertEqual(self.reasons, f"7:{code}")
            self.assertEqual(self.retries, f"7:repair:{2 - len(comments)}")
        with self.assertRaises(SystemExit):
            self.execute(principal=OWNER | {"id": 11})
