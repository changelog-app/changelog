from datetime import datetime, timedelta, timezone
import json
import os
import subprocess
import unittest
from unittest.mock import mock_open, patch

from scripts.factory import parking, watchdog
from tests.test_assignment_isolation import WORKFLOWS, load_workflow


NOW = datetime(2026, 12, 11, 12, tzinfo=timezone.utc)
SHA = "a" * 40
BASE = "c" * 40


def ago(hours):
    return (NOW - timedelta(hours=hours)).isoformat()


def pull(**overrides):
    return {
        "number": 7, "state": "open", "draft": False, "updated_at": ago(5),
        "base": {"ref": "main", "sha": BASE}, "head": {"sha": SHA, "ref": "feature",
                                         "repo": {"full_name": "kivarsha/changelog"}},
        "labels": [], "auto_merge": None, "user": {"id": 1, "login": "kivarsha"},
    } | overrides


class WatchdogTests(unittest.TestCase):
    def test_schedule_health_warns_when_no_run_seen_in_24_hours(self):
        for event, total in (("schedule", 0), ("workflow_run", 1), ("workflow_run", 0)):
            with self.subTest(event=event, total=total), \
                 patch.object(watchdog, "api", return_value={"total_count": total}) as api, \
                 patch.object(watchdog, "metric") as metric, patch("builtins.print") as output:
                watchdog.check_schedule_health("kivarsha/changelog", event, NOW)
                if event == "schedule":
                    api.assert_not_called()
                else:
                    self.assertIn("event=schedule&created=%3E%3D2026-12-10", api.call_args.args[0])
                if event != "schedule" and not total:
                    metric.assert_called_once_with("schedule_missing_24h")
                    output.assert_called_once()
                else:
                    metric.assert_not_called()
                    output.assert_not_called()

    def test_cooldown_uses_successful_reconciliation_not_skips_or_parked_sweeps(self):
        def result(step, conclusion, minutes):
            return {"name": step, "conclusion": conclusion,
                    "completed_at": (NOW - timedelta(minutes=minutes)).isoformat()}

        runs = {"workflow_runs": [
            {"id": 2, "run_attempt": 1, "updated_at": NOW.isoformat()},
            {"id": 1, "run_attempt": 2, "updated_at": NOW.isoformat(), "conclusion": "failure"},
        ]}
        skipped = {"jobs": [{"name": "watchdog", "steps": [result("Reconcile stalled work", "skipped", 1),
                                       result("Run watchdog maintenance", "success", 1)]}]}
        for minutes, recent in ((24, True), (25, False)):
            with self.subTest(minutes=minutes), patch.object(
                watchdog, "api", side_effect=[runs, skipped, {"jobs": [{"name": "watchdog", "steps": [
                    result("Reconcile stalled work", "success", minutes),
                ]}]}],
            ) as api:
                self.assertEqual(watchdog.reconciled_recently("kivarsha/changelog", NOW), recent)
                self.assertIn("branch=main&status=completed", api.call_args_list[0].args[0])
                self.assertTrue(api.call_args.args[0].endswith("/runs/1/attempts/2/jobs"))

    def test_fallback_is_eligible_without_any_prior_runs(self):
        with patch.object(watchdog, "api", side_effect=[{"total_count": 0}, {"workflow_runs": []}]), \
             patch.dict(os.environ, {"GH_REPO": "kivarsha/changelog",
                                     "GITHUB_EVENT_NAME": "workflow_run",
                                     "GITHUB_OUTPUT": "/unused"}, clear=True), \
             patch("builtins.open", mock_open()) as output, patch("builtins.print"):
            watchdog.check_history()
            output().write.assert_called_once_with("run=true\n")

    def test_history_gate_preserves_daily_sweep_and_owner_probe(self):
        for extra, expected in (({}, "false"), ({"FACTORY_CHECK_PARKED": "true"}, "true"),
                                ({"FACTORY_PROBE_PR": "7"}, "true")):
            with self.subTest(extra=extra), patch.dict(os.environ, {
                "GH_REPO": "kivarsha/changelog", "GITHUB_EVENT_NAME": "workflow_run",
                "GITHUB_OUTPUT": "/unused",
            } | extra, clear=True), patch.object(watchdog, "check_schedule_health"), \
                 patch.object(watchdog, "reconciled_recently", return_value=True) as recent, \
                 patch("builtins.open", mock_open()) as output:
                watchdog.check_history()
                self.assertEqual(recent.called, not extra)
                output().write.assert_called_once_with(f"run={expected}\n")

    def test_check_permissions_cover_required_status_inspection(self):
        workflow = load_workflow(WORKFLOWS / "factory-watchdog.yml")
        key = "FACTORY_APP_PRIVATE_KEY"
        self.assertEqual(workflow["true"]["workflow_call"]["secrets"], {
            key: {"required": True}, "GH_AW_AGENT_TOKEN": {"required": True}})
        caller = load_workflow(WORKFLOWS / "factory-tick.yml")["jobs"]["watchdog"]
        self.assertEqual(caller["secrets"], {name: "${{ secrets." + name + " }}"
                                             for name in (key, "GH_AW_AGENT_TOKEN")})
        for phase in ("prepare", "arm"):
            self.assertEqual(workflow["jobs"][phase]["secrets"], {key: "${{ secrets.FACTORY_APP_PRIVATE_KEY }}"})
            self.assertEqual(workflow["jobs"][phase]["uses"], "./.github/workflows/factory-auto-merge.yml")
        permissions = workflow["jobs"]["watchdog"]["permissions"]
        self.assertEqual(permissions, {"actions": "write", "checks": "read", "contents": "read",
                                       "issues": "write", "pull-requests": "read", "statuses": "read"})

    def test_api_failure_reports_only_endpoint_and_http_status(self):
        def forbidden(*args, stdout, **kwargs):
            stdout.write(b"HTTP/2 403 Forbidden\r\n\r\nsecret response body")
            return subprocess.CompletedProcess([], 1, None, b"secret response body (HTTP 403)")
        with patch.object(watchdog.subprocess, "run", side_effect=forbidden), \
             patch.dict(os.environ, {"GH_REPO": "kivarsha/changelog"}):
            with self.assertRaises(watchdog.GitHubOperationError) as failure:
                watchdog.run("api", "repos/kivarsha/changelog/issues/27/comments?token=secret")
            self.assertEqual(str(failure.exception), "repos/kivarsha/changelog/issues/27/comments: HTTP 403")
            self.assertNotIn("secret", watchdog.error_description(failure.exception))
            error = watchdog.operation_error(
                ("api", "repos/kivarsha/changelog/branches/secret-branch"), "HTTP 404 secret body"
            )
            self.assertEqual(str(error), "repos/kivarsha/changelog/branches/{branch}: HTTP 404")
            self.assertEqual(watchdog.error_description(RuntimeError("secret")), "RuntimeError")

    def test_write_json_streams_large_body_on_stdin(self):
        body = {"body": "synthetic " * 100_000}
        result = subprocess.CompletedProcess([], 0, '{"number":42}', "")
        with patch.object(watchdog.subprocess, "run", return_value=result) as request:
            self.assertEqual(watchdog.write_json("repos/org/repo/issues", "POST", body), result.stdout)
        command = request.call_args.args[0]
        self.assertIn("--input", command)
        self.assertNotIn(json.dumps(body), command)
        self.assertEqual(request.call_args.kwargs["input"], json.dumps(body))

    def test_only_stale_red_or_draft_is_reported(self):
        self.assertTrue(watchdog.stalled(pull(), "red", ago(3), NOW))
        self.assertTrue(watchdog.stalled(pull(draft=True), "unknown", None, NOW))
        self.assertFalse(watchdog.stalled(pull(), "green", None, NOW))
        self.assertFalse(watchdog.stalled(pull(), "unknown", None, NOW))
        self.assertFalse(watchdog.stalled(pull(), "red", ago(1), NOW))
        self.assertFalse(watchdog.stalled(pull(updated_at=ago(1)), "red", ago(3), NOW))

    def test_owner_limit_is_repository_wide_and_rolling(self):
        ping = {"user": {"id": watchdog.BOT_ID}, "body": watchdog.OWNER_MARKER, "created_at": ago(23)}
        self.assertTrue(watchdog.owner_ping_recent([ping], NOW))
        self.assertFalse(watchdog.owner_ping_recent([ping | {"created_at": ago(25)}], NOW))
        self.assertFalse(watchdog.owner_ping_recent([ping | {"user": {"id": 123}}], NOW))

    def test_checks_fail_closed_and_track_failure_age(self):
        checks = [{"name": "ci-core", "state": "FAILURE", "completedAt": ago(3)},
                  {"name": "ci-ios", "state": "SUCCESS", "completedAt": ago(4)}]
        result = subprocess.CompletedProcess([], 1, json.dumps(checks), "")
        with patch.object(watchdog.subprocess, "run", return_value=result), \
             patch.dict(os.environ, {"GH_REPO": "kivarsha/changelog"}):
            self.assertEqual(watchdog.check_state(7), ("red", ago(3)))
            result.stdout = json.dumps(checks[:1])
            self.assertEqual(watchdog.check_state(7), ("unknown", None))
            result.stdout = json.dumps([checks[0] | {"state": "SUCCESS"}, checks[1]])
            self.assertEqual(watchdog.check_state(7), ("green", None))
            result.returncode = 2
            with self.assertRaises(RuntimeError):
                watchdog.check_state(7)
            result.returncode, result.stdout, result.stderr = 1, "", "secret response (HTTP 403)"
            with self.assertRaises(watchdog.GitHubOperationError) as failure:
                watchdog.check_state(7)
            self.assertEqual(str(failure.exception), "graphql/checks: HTTP 403")

    def test_trust_and_branch_limits(self):
        self.assertTrue(watchdog.trusted_pull(pull(), "kivarsha/changelog", {"kivarsha"}))
        self.assertFalse(watchdog.trusted_pull(pull(user={"id": 2, "login": "other"}),
                                               "kivarsha/changelog", {"kivarsha"}))
        self.assertFalse(watchdog.trusted_pull(pull(head={"sha": SHA, "ref": "x", "repo": None}),
                                               "kivarsha/changelog", {"kivarsha"}))
        for name in ("main", "factory-assets", "work`@owner", "-invalid"):
            self.assertFalse(watchdog.safe_branch(name))
        self.assertTrue(watchdog.safe_branch("copilot/fix-ci"))

    def test_existing_closed_pr_does_not_create_duplicate(self):
        repo = "kivarsha/changelog"
        branch = {"name": "old", "commit": {"sha": SHA}}
        closed = pull(state="closed", head={"sha": SHA, "ref": "old", "repo": {"full_name": repo}})
        with patch.object(watchdog, "api", side_effect=[[closed], [branch]]), \
             patch.object(watchdog, "run") as run:
            watchdog.process_branches(repo)
            run.assert_not_called()

    def test_old_ahead_branch_is_reported_without_creating_a_pr(self):
        repo = "kivarsha/changelog"
        branch = {"name": "work", "commit": {"sha": SHA}}
        with patch.object(watchdog, "api", side_effect=[[], [branch], {"ahead_by": 1}, branch]), \
             patch.object(watchdog, "run") as run:
            found = watchdog.process_branches(repo)
            self.assertEqual(found["branch:work"]["fingerprint"], SHA)
            run.assert_not_called()

    def test_green_pr_does_not_dispatch_a_second_queue_tick(self):
        repo = "kivarsha/changelog"
        with patch.object(watchdog, "api", side_effect=[[pull()]]), \
             patch.object(watchdog, "check_state", return_value=("green", None)), \
             patch.object(watchdog, "run") as run:
            watchdog.process_pulls(repo, {"kivarsha"}, NOW)
            run.assert_not_called()

    def test_halt_prevents_all_actions(self):
        repo = "kivarsha/changelog"
        with patch.object(watchdog, "api", side_effect=[[pull(labels=[{"name": "factory:halt"}])]]), \
             patch.object(watchdog, "check_state") as check, patch.object(watchdog, "write") as write, \
             patch.object(watchdog, "run") as run:
            watchdog.process_pulls(repo, {"kivarsha"}, NOW)
            check.assert_not_called()
            write.assert_not_called()
            run.assert_not_called()

    def test_update_attempt_is_sha_bound_and_never_retried(self):
        repo = "kivarsha/changelog"
        listed = pull(auto_merge={"merge_method": "merge"})
        behind = listed | {"mergeable": True, "mergeable_state": "behind"}
        for error in (None, watchdog.GitHubOperationError("HTTP 422")):
            with self.subTest(error=error), \
                 patch.object(watchdog, "api", side_effect=[behind, {"object": {"sha": BASE}}]) as api, \
                 patch.object(watchdog, "metric") as metric, \
                 patch.object(watchdog, "run") as run:
                def request(*args):
                    metric.assert_called_once_with("branch_update_attempted", 7)
                    if error:
                        raise error
                run.side_effect = request
                if error:
                    with self.assertRaises(watchdog.GitHubOperationError):
                        watchdog.update_behind(repo, {"kivarsha"}, "7", SHA, BASE)
                else:
                    watchdog.update_behind(repo, {"kivarsha"}, "7", SHA, BASE)
                self.assertEqual(api.call_count, 2)
                self.assertEqual(api.call_args_list[0].args, (f"repos/{repo}/pulls/7",))
                self.assertEqual(api.call_args.args, (f"repos/{repo}/git/ref/heads/main",))
                run.assert_called_once_with("api", "--method", "PUT", f"repos/{repo}/pulls/7/update-branch",
                                            "-f", f"expected_head_sha={SHA}")

    def test_updater_rechecks_all_live_gates(self):
        repo = "kivarsha/changelog"
        behind = pull(auto_merge={"merge_method": "merge"}, mergeable=True, mergeable_state="behind")
        for changes in (
            {"draft": True}, {"auto_merge": None}, {"mergeable": None}, {"mergeable": False},
            {"mergeable_state": "dirty"}, {"mergeable_state": "blocked"}, {"mergeable_state": "clean"},
            {"state": "closed"}, {"base": {"ref": "other"}}, {"base": {"ref": "main", "sha": SHA}},
            {"head": behind["head"] | {"sha": "b" * 40}},
            {"head": behind["head"] | {"repo": {"full_name": "other/changelog"}}},
            {"user": {"id": 2, "login": "outside"}}, {"user": {"id": watchdog.DEPENDABOT_ID, "login": "bot"}},
            {"title": "Blocked: storage", "user": {"id": watchdog.COPILOT_ID, "login": "copilot", "type": "Bot"}},
            {"title": "Blocked: storage", "user": behind["user"] | {"type": "User"},
             "assignees": [{"id": watchdog.COPILOT_ID}]},
            *({"labels": [{"name": label}]} for label in ("factory:halt", "factory:parked", "needs:decision",
                                                         "factory:major-pending", "factory:blocked")),
        ):
            with self.subTest(changes=changes), \
                 patch.object(watchdog, "api", return_value=behind | changes), \
                 patch.object(watchdog, "metric") as metric, patch.object(watchdog, "run") as run:
                watchdog.update_behind(repo, {"kivarsha"}, "7", SHA, BASE)
                metric.assert_not_called()
                run.assert_not_called()

    def test_updater_accepts_triaged_dependabot_only_on_live_base(self):
        behind = pull(user={"id": watchdog.DEPENDABOT_ID, "login": "dependabot[bot]"},
                      labels=[{"name": "factory:dependabot-ready"}], auto_merge={"merge_method": "merge"},
                      mergeable=True, mergeable_state="behind")
        for main in (SHA, BASE):
            with self.subTest(main=main), patch.object(watchdog, "api", side_effect=[behind, {"object": {"sha": main}}]), \
                 patch.object(watchdog, "metric") as metric, patch.object(watchdog, "run"):
                watchdog.update_behind("kivarsha/changelog", set(), "7", SHA, BASE)
                self.assertEqual(metric.called, main == BASE)

    def test_only_confirmed_non_submission_releases_update_reservation(self):
        env = {"GH_REPO": "kivarsha/changelog", "FACTORY_ALLOWED_AUTHORS": '["kivarsha"]',
               "CANDIDATE": "7", "CANDIDATE_HEAD": SHA, "CANDIDATE_BASE": BASE, "GITHUB_OUTPUT": "/unused"}
        for failure in ("read", "ineligible", "write", None):
            with self.subTest(failure=failure), patch.dict(os.environ, env, clear=True), \
                 patch.object(watchdog, "behind_revision", return_value=failure != "ineligible") as verify, \
                 patch.object(watchdog, "run") as request, patch.object(watchdog, "metric"), \
                 patch("builtins.open", mock_open()) as output:
                if failure in ("read", "write"):
                    operation = verify if failure == "read" else request
                    operation.side_effect = watchdog.GitHubOperationError("HTTP status unavailable")
                    with self.assertRaises(watchdog.GitHubOperationError):
                        watchdog.main(update_only=True)
                else:
                    watchdog.main(update_only=True)
                if failure in ("read", "ineligible"):
                    output().write.assert_called_once_with("unused=true\n")
                else:
                    output.assert_not_called()

    def test_token_warnings_survive_later_healthy_or_skipped_jobs(self):
        def attempt(number, **overrides):
            return {"id": number, "event": "schedule", "head_repository": {"full_name": "org/repo"}} | overrides

        for update in ("success", "skipped"):
            def job(name, conclusion):
                warning = "Report skipped branch update"
                return {"jobs": [{"name": name, "conclusion": "success", "steps": [
                    {"name": "Mint factory write token", "conclusion": "success"},
                    {"name": warning, "conclusion": conclusion}]}]}

            no_mint = job("update_behind", "skipped")
            no_mint["jobs"][0]["steps"][0]["conclusion"] = "skipped"
            no_mint["jobs"][0]["conclusion"] = "failure"
            responses = [{"workflow_runs": [attempt(9, event="push"), attempt(8, head_repository=None),
                                            attempt(4), attempt(3), attempt(2, event="workflow_run")]},
                         {"jobs": [{"name": "update_behind", "conclusion": "skipped"}]},
                         no_mint, job("watchdog / update_behind", update), {"workflow_runs": []}]
            with self.subTest(update=update), patch.object(watchdog, "api", side_effect=responses) as api:
                found = watchdog.token_fallbacks("org/repo", NOW)
                self.assertEqual("token:update_behind" in found, update == "success")
                if update == "success":
                    warning = found["token:update_behind"]
                    self.assertEqual(warning["fingerprint"], "mint-exhausted")
                    self.assertIn("skipped the branch update", warning["text"])
                    self.assertIn("/actions/runs/2)", warning["text"])
                    self.assertNotIn("github.token", warning["text"])
                self.assertIn("branch=main&status=completed&created=%3E%3D2026-12-11T11%3A00",
                              api.call_args_list[0].args[0])

    def test_stale_head_prevents_reporting(self):
        repo = "kivarsha/changelog"
        current = pull(head={"sha": "b" * 40, "ref": "feature", "repo": {"full_name": repo}})
        with patch.object(watchdog, "api", side_effect=[[pull()], current]), \
             patch.object(watchdog, "check_state", return_value=("red", ago(3))), \
             patch.object(watchdog, "write") as write:
            self.assertEqual(watchdog.process_pulls(repo, {"kivarsha"}, NOW), {})
            write.assert_not_called()

    def test_bad_pr_does_not_hide_later_stalls(self):
        issues = watchdog.Skipped()
        with patch.object(watchdog, "api", side_effect=[[pull(number=1), pull()], pull()]), \
             patch.object(watchdog, "check_state", side_effect=[RuntimeError(), ("red", ago(3))]):
            found = watchdog.process_pulls("kivarsha/changelog", {"kivarsha"}, NOW, issues)
        self.assertIn("pr:7", found)
        self.assertEqual(issues.items, {"1"})
        self.assertIn("pr:1", issues.preserve)

    def test_tick_parking_runs_once_per_day_without_dispatch(self):
        issue = {"number": 7, "labels": [{"name": "factory:parked"}], "user": {"id": 8}}
        report = {"number": 42, "user": {"id": watchdog.BOT_ID},
                  "body": watchdog.REPORT_MARKER + "\n" + watchdog.STATE_MARKER + "{} -->",
                  "labels": [{"name": "factory:stalled"}]}
        with patch.dict(os.environ, FACTORY_TICK="true", FACTORY_ALLOWED_AUTHORS='["owner"]', GITHUB_EVENT_NAME="issues"), \
             patch.object(watchdog, "api", return_value=[issue, report]), \
             patch.object(watchdog, "check_schedule_health"), \
             patch.object(watchdog, "token_fallbacks", return_value=watchdog.mint_warning("org/repo", 99)) as history, \
             patch.object(watchdog, "write_json") as put, patch.object(watchdog, "run") as dispatch, \
             patch.object(parking, "resume", return_value="decision") as resume:
            watchdog.process_report("org/repo", {}, NOW)
            report["body"] = put.call_args.args[2]["body"]
            watchdog.process_report("org/repo", {}, NOW)
            put.assert_called_once()
            resume.assert_called_once_with("org/repo", issue, {"owner"})
            history.assert_called_once_with("org/repo", NOW)
            self.assertIn("/actions/runs/99)", report["body"])
            dispatch.assert_not_called()

    def test_stale_pr_is_reported_without_a_copilot_request(self):
        repo = "kivarsha/changelog"
        with patch.object(watchdog, "api", side_effect=[[pull()], pull()]), \
             patch.object(watchdog, "check_state", return_value=("red", ago(3))), \
             patch.object(watchdog, "write") as write, patch.object(watchdog, "metric") as metric:
            self.assertTrue(watchdog.process_pulls(repo, {"kivarsha"}, NOW)["pr:7"]["inbox_alert"])
            write.assert_not_called()
            metric.assert_not_called()

    def test_report_creates_labeled_issue_without_ping(self):
        repo = "kivarsha/changelog"
        found = {"branch:work": {"fingerprint": SHA, "text": "- Branch: `work`"}}
        with patch.object(watchdog, "api", side_effect=[[], [{"name": "factory:stalled"}]]), \
             patch.object(watchdog, "write") as write, \
             patch.object(watchdog, "write_json", return_value='{"number":42}') as write_json, \
             patch.object(watchdog, "metric") as metric:
            watchdog.process_report(repo, found, NOW)
            self.assertEqual(write_json.call_args.args[:2], ("repos/kivarsha/changelog/issues", "POST"))
            self.assertEqual(write_json.call_args.args[2]["labels"], ["factory:stalled"])
            self.assertIn("No stalled work.", write_json.call_args.args[2]["body"])
            write.assert_not_called()
            metric.assert_called_once_with("report_created", 42)

    def test_report_lists_live_slot_holders_without_ping(self):
        repo = "kivarsha/changelog"
        agent = {"id": watchdog.COPILOT_ID, "login": "copilot-swe-agent[bot]"}
        assigned = {"state": "open", "labels": [], "assignees": [agent], "user": {"id": 1}}
        issues = [assigned | {"number": n} for n in (6, 8, 9)]
        issues.append(assigned | {"number": 7, "labels": [{"name": "factory:parked"}]})
        active = pull(number=10, user=agent, assignees=[], body="Fixes #8",
                      created_at="2026-12-11T10:00:00Z")
        linked = {"timelineItems": {"nodes": [{"createdAt": "2026-12-11T09:00:00Z", "assignee": agent}]},
                  "closedByPullRequestsReferences": {"nodes": []}}
        closed = {"number": 11, "state": "MERGED", "createdAt": "2026-12-11T10:00:00Z",
                  "repository": {"nameWithOwner": repo}, "author": agent}

        def graphql(*args):
            refs = {"nodes": [closed] if args[-1] == "number=9" else []}
            return json.dumps({"data": {"repository": {"issue": linked | {"closedByPullRequestsReferences": refs}}}})

        with patch.dict(os.environ, {"FACTORY_ASSIGN_ENABLED": "true"}, clear=True), \
             patch.object(watchdog, "api", side_effect=[issues, [active], [{"name": "factory:stalled"}]]), \
             patch.object(watchdog, "run", side_effect=graphql) as run, \
             patch.object(watchdog, "write") as write, \
             patch.object(watchdog, "write_json", return_value='{"number":42}') as write_json:
            watchdog.process_report(repo, {}, NOW)
            report = write_json.call_args.args[2]["body"]
            self.assertIn("Assignment slot holders: PR #10; issue #6.", report.splitlines())
            self.assertEqual([call.args[-1] for call in run.call_args_list], ["number=6", "number=8", "number=9"])
            write.assert_not_called()

    def test_slot_report_refreshes_after_unparking(self):
        repo = "kivarsha/changelog"
        issue = {"number": 7, "user": {"id": 1}, "labels": [{"name": "factory:parked"}]}
        with patch.dict(os.environ, {"FACTORY_TICK": "true", "FACTORY_ASSIGN_ENABLED": "true",
                                    "FACTORY_ALLOWED_AUTHORS": '["owner"]', "GITHUB_EVENT_NAME": "issues"},
                        clear=True), \
             patch.object(watchdog, "api", side_effect=[[issue], [issue | {"labels": []}],
                                                        [{"name": "factory:stalled"}]]), \
             patch.object(watchdog, "check_schedule_health"), \
             patch.object(watchdog, "token_fallbacks", return_value={}), \
             patch.object(parking, "resume", return_value="unparked"), \
             patch.object(watchdog, "assignment_slot_holders", return_value=["issue #7"]) as holders, \
             patch.object(watchdog, "write_json", return_value='{"number":42}') as write_json:
            watchdog.process_report(repo, {}, NOW)
            holders.assert_called_once_with(repo, [issue | {"labels": []}])
            self.assertIn("Assignment slot holders: issue #7.", write_json.call_args.args[2]["body"])

    def test_exhausted_repairs_replace_stall_report_without_owner_ping(self):
        repo = "kivarsha/changelog"
        pr = pull(user={"id": watchdog.COPILOT_ID, "type": "Bot", "login": "Copilot"})

        def comment(sha, login="kivarsha"):
            return {"user": {"login": login}, "body":
                    f"@copilot Repair the merge conflict or failed required checks on PR #7 at {sha}.\n\n"
                    f"<!-- factory-watchdog:nudge:v1:{sha} -->"}

        other = "b" * 40
        prior = [comment(SHA), comment(SHA), comment(other, "untrusted")]
        with patch.object(watchdog, "api", return_value=prior):
            self.assertFalse(watchdog.repair_limit_reached(repo, pr, set(), "red"))
        with patch.object(watchdog, "api", side_effect=[[pr], prior + [comment(other)],
                                                        pr | {"mergeable_state": "clean"}]), \
             patch.object(watchdog, "check_state", return_value=("red", ago(4))):
            found = watchdog.process_pulls(repo, set(), NOW)
            self.assertEqual(set(found), {"repair:7"})
            self.assertIn(SHA, found["repair:7"]["text"])
        state = {"repair:7": {"fingerprint": SHA, "since": ago(5)}}
        report = {"number": 42, "user": {"id": watchdog.BOT_ID},
                  "body": watchdog.REPORT_MARKER + "\n" + watchdog.STATE_MARKER + json.dumps(state) + " -->",
                  "labels": [{"name": "factory:stalled"}]}
        with patch.object(watchdog, "api", side_effect=[[report]]), patch.object(watchdog, "write_json") as write_json, \
             patch.object(watchdog, "write") as write:
            watchdog.process_report(repo, found, NOW)
            self.assertIn("two repair requests used", write_json.call_args.args[2]["body"])
            write.assert_not_called()

    def test_branch_requires_30_minutes_observed_without_progress(self):
        repo = "kivarsha/changelog"
        found = {"branch:work": {"fingerprint": SHA, "text": "- Branch: `work`"}}
        state = {"branch:work": {"fingerprint": SHA, "since": (NOW - timedelta(minutes=31)).isoformat()}}
        body = (watchdog.REPORT_MARKER + "\n" + watchdog.STATE_MARKER +
                json.dumps(state, sort_keys=True) + " -->\n\nNo stalled work.")
        report = {"number": 42, "user": {"id": watchdog.BOT_ID}, "body": body,
                  "labels": [{"name": "factory:stalled"}]}
        with patch.object(watchdog, "api", return_value=[report]), \
             patch.object(watchdog, "write_json") as write_json, patch.object(watchdog, "metric"):
            watchdog.process_report(repo, found, NOW)
            self.assertIn("- Branch: `work`", write_json.call_args.args[2]["body"])
        found["branch:work"]["fingerprint"] = "b" * 40
        with patch.object(watchdog, "api", return_value=[report]), \
             patch.object(watchdog, "write_json") as write_json, patch.object(watchdog, "metric"):
            watchdog.process_report(repo, found, NOW)
            self.assertIn("No stalled work.", write_json.call_args.args[2]["body"])

    def test_outage_report_cannot_clear_on_failed_read_or_racing_halt(self):
        state = {"runner:health": {"fingerprint": "runner-lost " + ago(1), "since": ago(1)}}
        report = {"number": 42, "state": "open", "user": {"id": watchdog.BOT_ID},
                  "body": watchdog.REPORT_MARKER + "\n" + watchdog.STATE_MARKER + json.dumps(state) + " -->",
                  "labels": [{"name": "factory:stalled"}]}
        env = {"FACTORY_RUNNER_RECOVERY": "true", "GITHUB_REF": "refs/heads/main", "GITHUB_RUN_ATTEMPT": "1",
               "FACTORY_ALLOWED_AUTHORS": '["owner"]'}
        with patch.dict(os.environ, env), patch("scripts.factory.runner_recovery.reconcile", side_effect=ValueError), \
             patch.object(watchdog, "api", side_effect=[[report], report]), patch.object(watchdog, "write_json") as put:
            self.assertFalse(watchdog.process_report("org/repo", {}, NOW))
            self.assertEqual(watchdog.report_state(put.call_args.args[2]["body"]), state)
        with patch.dict(os.environ, env), patch("scripts.factory.runner_recovery.reconcile", return_value=({}, False)), \
             patch.object(watchdog, "api", side_effect=[[report], report | {"labels": [{"name": "factory:halt"}]}]), \
             patch.object(watchdog, "write_json") as put:
            self.assertFalse(watchdog.process_report("org/repo", {}, NOW))
            put.assert_not_called()

    def test_outage_clearance_follows_persisted_report(self):
        from scripts.factory.runner_recovery import Health

        report = {"number": 42, "state": "open", "user": {"id": watchdog.BOT_ID},
                  "body": watchdog.REPORT_MARKER + "\n" + watchdog.STATE_MARKER + "{} -->",
                  "labels": [{"name": "factory:stalled"}]}
        env = {"FACTORY_RUNNER_RECOVERY": "true", "GITHUB_REF": "refs/heads/main", "GITHUB_RUN_ATTEMPT": "1",
               "FACTORY_ALLOWED_AUTHORS": '["owner"]'}
        for status, clear in (("timeout", False), ("clear", True)):
            found = Health(status, NOW).report()
            with patch.dict(os.environ, env), patch("scripts.factory.runner_recovery.reconcile",
                    return_value=(found, not clear)), patch.object(watchdog, "api", side_effect=[[report], report]), \
                 patch.object(watchdog, "write_json") as put:
                self.assertEqual(watchdog.process_report("org/repo", {}, NOW), clear)
                report["body"] = put.call_args.args[2]["body"]
                self.assertIn(found["runner:health"]["text"], report["body"])

    def test_digest_links_waiting_issues_and_the_bot_inbox(self):
        issues = [
            {"number": 12, "user": {"id": watchdog.BOT_ID}, "title": "Decisions",
             "body": "<!-- factory-decisions-inbox:v1 -->"},
            {"number": 14, "user": {"id": 1}, "labels": [{"name": "needs:decision"}]},
            {"number": 16, "user": {"id": 1}, "labels": [{"name": "decision:made"}]},
        ]
        with patch.object(watchdog, "api", side_effect=[issues, [{"name": "factory:stalled"}]]), \
             patch.object(watchdog, "write_json", return_value='{"number":42}') as write_json:
            watchdog.process_report("kivarsha/changelog", {"pr:7": {"fingerprint": SHA, "text": "#7"}}, NOW)
            body = write_json.call_args.args[2]["body"]
            self.assertIn("[Decisions inbox](https://github.com/kivarsha/changelog/issues/12)", body)
            self.assertIn("Waiting: #14", body)
            self.assertNotIn("#16", body)

    def test_planner_exhaustion_reports_only_verified_codes_without_owner_ping(self):
        state = {"planner:7": {"fingerprint": "99", "since": ago(3)}}
        body = (watchdog.REPORT_MARKER + "\n" + watchdog.STATE_MARKER +
                json.dumps(state, sort_keys=True) + " -->\n\nNo stalled work.")
        report = {"number": 42, "user": {"id": watchdog.BOT_ID}, "body": body,
                  "labels": [{"name": "factory:stalled"}]}
        issue = {"number": 7, "user": {"id": 1}, "labels": [{"name": "factory:plan-failed"}]}
        marker = {"id": 99, "user": {"id": watchdog.BOT_ID}, "created_at": ago(3), "updated_at": ago(3),
                  "body": "<!-- factory-plan-failed:v1:bad_json -->"}
        comments = [marker, marker | {"body": "<!-- factory-plan-failed:v1:untrusted_text -->"},
                    marker | {"user": {"id": 1}}, marker | {"updated_at": ago(1)}]
        with patch.object(watchdog, "api", side_effect=[[report, issue], comments]) as api, \
             patch.object(watchdog, "write_json") as write_json, patch.object(watchdog, "write") as write:
            watchdog.process_report("kivarsha/changelog", {}, NOW)
            body = write_json.call_args.args[2]["body"]
            self.assertIn("#7: planner retry failed (`bad_json`)", body)
            self.assertNotIn("untrusted_text", body)
            self.assertEqual(api.call_count, 2)
            write.assert_not_called()
        issue["labels"].append({"name": "plan:posted"})
        with patch.object(watchdog, "api", return_value=[report, issue]) as api, \
             patch.object(watchdog, "write_json") as write_json:
            watchdog.process_report("kivarsha/changelog", {}, NOW)
            self.assertNotIn("planner retry failed", write_json.call_args.args[2]["body"])
            api.assert_called_once()

    def test_rolling_ping_names_only_nonoverlapping_stalls(self):
        repo = "kivarsha/changelog"
        found = {"pr:7": {"fingerprint": SHA, "text": "- #7: red checks", "inbox_alert": True}}
        state = {"pr:7": {"fingerprint": SHA, "since": ago(5)}}
        body = (watchdog.REPORT_MARKER + "\n" + watchdog.STATE_MARKER +
                json.dumps(state, sort_keys=True) + " -->\n\n- #7: red checks")
        report = {"number": 42, "user": {"id": watchdog.BOT_ID}, "body": body,
                  "labels": [{"name": "factory:stalled"}]}
        with patch.object(watchdog, "api", side_effect=[[report]]), patch.object(watchdog, "write") as write:
            watchdog.process_report(repo, found, NOW)
            write.assert_not_called()
        found["branch:work"] = {"fingerprint": SHA, "text": "- Branch: `work`"}
        state["branch:work"] = {"fingerprint": SHA, "since": ago(3)}
        report["body"] = (watchdog.REPORT_MARKER + "\n" + watchdog.STATE_MARKER +
                          json.dumps(state, sort_keys=True) + " -->\n\n- Branch: `work`\n- #7: red checks")
        with patch.object(watchdog, "api", side_effect=[[report], []]), \
             patch.object(watchdog, "write") as write, patch.object(watchdog, "metric") as metric:
            watchdog.process_report(repo, found, NOW)
            self.assertIn(watchdog.OWNER_MARKER, write.call_args.args[-1])
            self.assertIn("Branch: `work`", write.call_args.args[-1])
            self.assertNotIn("#7", write.call_args.args[-1])
            metric.assert_called_once_with("owner_notified", 42)
        recent = [{"user": {"id": watchdog.BOT_ID}, "body": watchdog.OWNER_MARKER, "created_at": ago(1)}]
        with patch.object(watchdog, "api", side_effect=[[report], recent]), \
             patch.object(watchdog, "write") as write:
            watchdog.process_report(repo, found, NOW)
            write.assert_not_called()
        del found["branch:work"]
        found["pr:7"]["fingerprint"] = "b" * 40
        with patch.object(watchdog, "api", return_value=[report]), \
             patch.object(watchdog, "write") as write, patch.object(watchdog, "write_json") as write_json, \
             patch.object(watchdog, "metric"):
            watchdog.process_report(repo, found, NOW)
            self.assertIn(NOW.isoformat(), write_json.call_args.args[2]["body"])
            write.assert_not_called()

    def test_report_clears_resolved_work_and_rejects_duplicate_reports(self):
        repo = "kivarsha/changelog"
        state = {"branch:work": {"fingerprint": SHA, "since": ago(3)}}
        body = (watchdog.REPORT_MARKER + "\n" + watchdog.STATE_MARKER +
                json.dumps(state, sort_keys=True) + " -->\n\n- Branch: `work`")
        report = {"number": 42, "user": {"id": watchdog.BOT_ID}, "body": body,
                  "labels": [{"name": "factory:stalled"}]}
        with patch.object(watchdog, "api", return_value=[report]), \
             patch.object(watchdog, "write_json") as write_json, patch.object(watchdog, "write") as write, \
             patch.object(watchdog, "metric"):
            watchdog.process_report(repo, {}, NOW)
            self.assertIn("No stalled work.", write_json.call_args.args[2]["body"])
            write.assert_not_called()
        with patch.object(watchdog, "api", return_value=[report, report]):
            with self.assertRaises(ValueError):
                watchdog.process_report(repo, {}, NOW)

    def test_assignment_dispatch_only_after_switch_and_plan_age(self):
        repo = "kivarsha/changelog"
        issue = {"number": 4, "labels": [{"name": "plan:posted"}], "assignees": []}
        with patch.object(watchdog, "api", side_effect=[[issue], []]), \
             patch.object(watchdog, "label_since", return_value=ago(2)), \
             patch.object(watchdog, "run") as run, patch.object(watchdog, "metric"):
            watchdog.process_issues(repo, NOW, True)
            run.assert_called_once_with("workflow", "run", "factory-assign.yml", "--repo", repo, "--ref", "main")
        with patch.object(watchdog, "api", return_value=[]), patch.object(watchdog, "run") as run:
            watchdog.process_issues(repo, NOW, False)
            run.assert_not_called()

    def test_parked_issue_does_not_block_another_assignment(self):
        issue = {"number": 4, "labels": [{"name": "plan:posted"}], "assignees": []}
        parked = issue | {"number": 3, "labels": issue["labels"] + [{"name": "factory:parked"}]}
        with patch.object(watchdog, "api", side_effect=[[parked, issue], []]), \
             patch.object(watchdog, "label_since", return_value=ago(2)) as since, \
             patch.object(watchdog, "run") as run, patch.object(watchdog, "metric"):
            watchdog.process_issues("org/repo", NOW, True)
            since.assert_called_once_with("org/repo", 4, "plan:posted")
            run.assert_called_once()

    def test_daily_check_requires_live_completed_dependency(self):
        repo = "org/repo"
        issue = {"number": 4, "state": "open", "updated_at": ago(1), "user": {"login": "owner"},
                 "labels": [{"name": "factory:parked"}]}
        event = {"event": "labeled", "id": 33, "actor": {"id": watchdog.COPILOT_ID},
                 "created_at": ago(1), "label": issue["labels"][0]}
        notice = {"user": event["actor"], "created_at": ago(1), "updated_at": ago(1),
                  "body": "Parked: Waiting for storage.\nResume when: issue #7 is completed.\n"
                          "<!-- factory-parked:v1:33 -->"}
        completed = {"state": "closed", "state_reason": "completed", "number": 7,
                     "repository_url": "https://api.github.com/repos/org/repo"}
        halted = issue | {"labels": issue["labels"] + [{"name": "factory:halt"}]}
        for dependency, live, remove in (
            (completed, issue, True), (completed, halted, False),
            (completed | {"state_reason": "not_planned"}, issue, False),
            (completed | {"state": "open"}, issue, False),
            (completed | {"pull_request": {}}, issue, False),
            (completed | {"repository_url": "https://api.github.com/repos/org/elsewhere"}, issue, False),
        ):
            with self.subTest(dependency=dependency, live=live), \
                 patch.dict(os.environ, {"GH_REPO": repo, "FACTORY_ALLOWED_AUTHORS": '["Owner"]',
                                         "FACTORY_CHECK_PARKED": "true"}), \
                 patch.object(parking, "api", side_effect=[[issue], [notice], [event], dependency, live]) as api, \
                 patch.object(parking, "run") as run, patch.object(parking, "metric"):
                watchdog.main()
                self.assertEqual(api.call_args_list[3].args, ("repos/org/repo/issues/7",))
                if remove:
                    run.assert_called_once_with("api", "--method", "DELETE", "repos/org/repo/issues/4/labels/factory%3Aparked")
                else:
                    run.assert_not_called()

    def test_decision_condition_requires_one_current_trusted_notice(self):
        event = {"event": "labeled", "id": 33, "actor": {"id": watchdog.BOT_ID},
                 "created_at": ago(1), "label": {"name": "factory:parked"}}
        notice = {"user": event["actor"], "created_at": ago(1), "updated_at": ago(1),
                  "body": "Parked: Waiting for a decision.\nResume when: the owner answers plan comment 42.\n"
                          "<!-- factory-parked:v1:33 -->"}
        with patch.object(parking, "api", return_value=[event]):
            self.assertTrue(parking.decision_matches("org/repo", 4, [notice], 42))
            self.assertTrue(parking.decision_matches("org/repo", 4, [notice], 42, event_id=33))
            self.assertFalse(parking.decision_matches("org/repo", 4, [notice], 42, event_id=32))
            self.assertFalse(parking.decision_matches("org/repo", 4, [notice], 43))
            for notices in ([], [notice, notice], [notice | {"user": {"id": 123}}], [notice | {"user": None}],
                            [notice | {"created_at": ago(2), "updated_at": ago(2)}],
                            [notice | {"updated_at": ago(0)}],
                            [notice | {"body": notice["body"].replace(":33", ":32")}],
                            [notice | {"body": notice["body"].replace("comment 42", "comment 42 or 43")}]):
                with self.subTest(notices=notices):
                    self.assertFalse(parking.decision_matches("org/repo", 4, notices, 42))

    def test_daily_decision_parks_share_one_serialized_recheck(self):
        labels = [{"name": "factory:parked"}]
        issues = [{"number": n, "user": {"login": "owner"}, "labels": labels} for n in (4, 5)]
        with patch.object(parking, "api", side_effect=[issues, [], []]), \
             patch.object(parking, "condition", return_value=("decision", 42)), patch.object(parking, "run") as run:
            parking.sweep("org/repo", {"owner"})
            run.assert_called_once_with("workflow", "run", "factory-decisions.yml", "--repo", "org/repo", "--ref", "main")

    def test_unavailable_evidence_leaves_issue_parked_without_stopping_sweep(self):
        labels = [{"name": "factory:parked"}]
        issue = {"number": 4, "user": {"login": "owner"}, "labels": labels}
        issues = [issue, issue | {"number": 5}, issue | {"number": 6, "user": {"login": "outside"}},
                  issue | {"number": 7, "labels": labels + [{"name": "factory:halt"}]}]
        with patch.object(parking, "api", side_effect=[issues, RuntimeError(), [], []]) as api, \
             patch.object(parking, "run") as run:
            with self.assertRaises(RuntimeError):
                parking.sweep("org/repo", {"owner"})
            self.assertEqual(api.call_args_list[-1].args, ("repos/org/repo/issues/5/events?per_page=100",))
            run.assert_not_called()

    def test_branch_failure_does_not_block_other_controllers(self):
        with patch.dict(os.environ, {"GH_REPO": "kivarsha/changelog", "FACTORY_ALLOWED_AUTHORS": '["kivarsha"]'}), \
             patch.object(watchdog, "process_branches", side_effect=RuntimeError), \
             patch.object(watchdog, "process_pulls", return_value={}) as pulls, \
             patch.object(watchdog, "token_fallbacks", return_value={}), \
             patch.object(watchdog, "process_issues") as issues, \
             patch.object(watchdog, "process_report") as report:
            with self.assertRaises(RuntimeError):
                watchdog.main()
            pulls.assert_called_once()
            issues.assert_called_once()
            report.assert_not_called()

    def test_probe_only_comments_on_marked_halted_owner_draft(self):
        repo = "kivarsha/changelog"
        target = pull(draft=True, body=watchdog.PROBE_MARKER,
                      labels=[{"name": "factory:halt"}])
        with patch.dict(os.environ, {"GITHUB_ACTOR": "kivarsha"}), \
             patch.object(watchdog, "api", side_effect=[target, []]), \
             patch.object(watchdog, "write") as write, patch.object(watchdog, "metric") as metric:
            watchdog.probe_copilot(repo, "7")
            self.assertIn("@copilot", write.call_args.args[-1])
            metric.assert_called_once_with("copilot_probe", 7)
        with patch.dict(os.environ, {"GITHUB_ACTOR": "kivarsha"}), \
             patch.object(watchdog, "api", return_value=target | {"labels": []}), \
             patch.object(watchdog, "write") as write:
            with self.assertRaises(ValueError):
                watchdog.probe_copilot(repo, "7")
            write.assert_not_called()
        with patch.dict(os.environ, {"GITHUB_ACTOR": "other"}), \
             patch.object(watchdog, "api") as api:
            with self.assertRaises(ValueError):
                watchdog.probe_copilot(repo, "7")
            api.assert_not_called()

    def test_probe_is_idempotent(self):
        target = pull(draft=True, body=watchdog.PROBE_MARKER,
                      labels=[{"name": "factory:halt"}])
        comment = {"user": {"id": watchdog.BOT_ID}, "body": watchdog.PROBE_MARKER}
        with patch.dict(os.environ, {"GITHUB_ACTOR": "kivarsha"}), \
             patch.object(watchdog, "api", side_effect=[target, [comment]]), \
             patch.object(watchdog, "write") as write:
            watchdog.probe_copilot("kivarsha/changelog", "7")
            write.assert_not_called()
