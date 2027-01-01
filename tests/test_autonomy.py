from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from scripts.factory import autonomy as a, canary as c, flakes
from tests.test_assignment_isolation import WORKFLOWS, load_workflow

NOW = datetime(2026, 12, 16, 12, 0, tzinfo=timezone.utc)
DAY = "2026-12-16"
REPO = "example/factory"
APP = {"id": c.APP_ID, "login": c.APP_LOGIN, "type": "Bot"}


def note(body, when="2026-12-16T10:00:00Z", user=a.BOT_ID):
    return {"user": {"id": user}, "body": body, "created_at": when, "updated_at": when, "html_url": "synthetic"}


SHA_A, SHA_B, SHA_C = "a" * 40, "b" * 40, "c" * 40


def red_idea(sha=SHA_B, run=2, jobs=("ci-ios-test",), since=SHA_A, **change):
    return {"number": 30, "state": "open", "user": APP, "labels": [{"name": c.UNBLOCKER}], "title": c.red_title(sha),
            "body": c.red_body(sha, run, list(jobs), since)} | change


def ci_run(n, sha, event="workflow_dispatch", **change):
    return {"id": n, "run_attempt": 1, "head_sha": sha, "path": ".github/workflows/ci.yml", "head_branch": "main",
            "event": event, "created_at": "2026-12-16T11:00:00Z", "status": "completed",
            "display_title": "CI full suite"} | change


def job(name, conclusion, n=1, step="Build and test simulator"):
    steps = [] if conclusion == "cancelled" and not step else [{"name": step, "conclusion": conclusion}]
    return {"name": name, "id": n, "conclusion": conclusion, "steps": steps}


class RedMainTests(unittest.TestCase):
    """Owner test-time plan A (coordinator 2026-12-19): red `main` CI opens one top-priority fix idea; owner 2026-12-20:
    the full suite runs every 2 h and the idea names the commits since the last green run."""

    def test_only_exact_app_red_main_idea_qualifies_and_reaches_planner(self):
        from scripts.factory.planner import admitted_issue

        self.assertEqual(c.main_red(red_idea()), (SHA_B, 2))
        self.assertEqual(c.main_red(red_idea(since=None)), (SHA_B, 2))
        self.assertIn(f"Commits since the last green run: `{SHA_A}...{SHA_B}`.", red_idea()["body"])
        self.assertTrue(admitted_issue(c.APP_LOGIN, red_idea(), frozenset({"owner"})))
        body = red_idea()["body"]
        for spoof in ({"user": {"id": 1, "login": "x", "type": "User"}}, {"labels": [{"name": "factory:canary"}]},
                      {"title": "Fix red main CI"}, {"body": body + "\nextra"}, {"pull_request": {}},
                      {"body": body.replace("run 2.", "run 3.")}, {"body": body.replace(f"`{SHA_A}...", f"`{SHA_C}...")},
                      {"body": c.red_body(SHA_B, 2, ["ci-ios-test", "ci-core"])},
                      {"body": c.red_body(SHA_B, 2, ["deploy"])}):
            with self.subTest(spoof=spoof):
                self.assertIsNone(c.main_red(red_idea(**spoof)))
                self.assertFalse(admitted_issue(c.APP_LOGIN, red_idea(**spoof), frozenset({"owner"})))

    def test_its_plan_is_requested_in_the_apps_name_and_the_planner_lets_that_in(self):
        import io
        from scripts.factory import planner_followup as followup, planner_recovery as recovery

        idea, writes, out = red_idea(assignees=[]), [], io.StringIO()
        with patch.dict(os.environ, GITHUB_REPOSITORY=REPO, ISSUE_NUMBER="30", FACTORY_ALLOWED_AUTHORS='["owner"]'), \
                patch.object(followup, "api", return_value=idea), patch.object(followup, "output") as told:
            self.assertTrue(recovery.eligible(idea, frozenset({"owner"})))
            recovery.retry(REPO, idea, [], "missing_plan", lambda path, method, body: writes.append(body))
            event = {"inputs": writes[-1]["inputs"], "sender": {"id": a.BOT_ID}}
            with patch.object(followup, "event_payload", return_value=event):
                followup.check_retry()
        self.assertTrue(told.called)
        self.assertEqual(json.loads(event["inputs"]["aw_context"])["actor"], c.APP_LOGIN)
        planner = load_workflow(WORKFLOWS / "factory-planner.lock.yml")["jobs"]
        allowed = next(step["env"]["GH_AW_ALLOWED_BOTS"] for step in planner["pre_activation"]["steps"] if step.get("id") == "check_membership")
        self.assertEqual(allowed, c.APP_LOGIN)  # gh-aw refuses the plan without it.
        supply = next(step for step in planner["deduplicate"]["steps"] if step.get("id") == "canary")
        self.assertIn("github.event_name == 'workflow_dispatch'", supply["if"])
        self.assertEqual(c.planner_output(idea, out), 0)
        self.assertIn(idea["title"], out.getvalue())

    def check(self, runs, jobs, notes=(), issues=(), halt=False):
        def api(path, **_):
            if "/workflows/ci.yml/runs?" in path:
                self.assertIn("branch=main&status=completed", path)
                return {"workflow_runs": list(runs)}
            if "/attempts/" in path:
                return {"jobs": jobs[int(path.split("/runs/")[1].split("/")[0])]}
            if "/annotations" in path:
                return list(notes)
            if "factory%3Ahalt" in path:
                return [{"number": 1}] if halt else []
            if "factory%3Aunblocker" in path:
                self.assertIn("state=all", path)
                return list(issues)
            raise AssertionError(path)
        posted = []
        def create(args, **kw):
            payload = json.loads(kw["input"])
            posted.append(payload)
            return type("R", (), {"returncode": 0, "stdout": json.dumps(payload | {
                "number": 31, "user": APP, "labels": [{"name": n} for n in payload["labels"]]})})
        with patch.object(a, "api", api), patch.object(a.subprocess, "run", create), \
                patch.object(a, "post", lambda repo, n, text: posted.append((n, text))), \
                patch.dict(os.environ, CANARY_TOKEN="synthetic"):
            return a.open_red_main(REPO), posted

    def test_newest_verdict_per_job_decides_and_names_the_commits_since_green(self):
        runs = [ci_run(5, SHA_C, "push"), ci_run(4, SHA_C, "pull_request"), ci_run(3, SHA_C), ci_run(2, SHA_B),
                ci_run(1, SHA_A)]
        superseded = [job("ci-ios-test", "cancelled", step=None), job("ci-ios-screens", "cancelled", step=None)]
        jobs = {5: [job("ci-core", "success"), job("ci-ios-test", "skipped")], 3: superseded,
                2: [job("ci-ios-test", "failure", 7), job("ci-ios-screens", "success")],
                1: [job("ci-ios-test", "success"), job("ci-ios-screens", "success")]}
        opened, posted = self.check(runs, jobs)
        self.assertEqual(opened, 31)
        issue = posted[0] | {"user": APP, "labels": [{"name": c.UNBLOCKER}]}
        self.assertEqual((c.main_red(issue), issue["body"]), ((SHA_B, 2), c.red_body(SHA_B, 2, ["ci-ios-test"], SHA_A)))
        self.assertEqual(posted[1], (84, f"`main` CI red at bbbbbbb (ci-ios-test, run 2; since aaaaaaa): opened "
                                          f"top-priority fix idea #31.\n\n<!-- factory-main-red:v1:{SHA_B} -->"))
        self.assertIn("No green run in the last 20.", self.check(runs[:4], jobs)[1][0]["body"])
        jobs[3] = [job("ci-ios-test", "success"), job("ci-ios-screens", "success")]
        self.assertEqual(self.check(runs, jobs), (None, []))

    def test_red_nightly_codeql_compile_opens_its_own_idea_and_findings_do_not(self):
        # Coordinator 2026-12-21: nightly `build` (Xcode 26.6 pin) was red 2 nights with no idea (run 50700065840).
        runs = [ci_run(3, SHA_C, "push"), ci_run(2, SHA_B, display_title="CI"), ci_run(1, SHA_A, display_title="CI")]
        jobs = {3: [job("ci-core", "success")], 2: [job("build", "failure", 7, step="Build unsigned iPhone app")],
                1: [job("build", "success", step="Build unsigned iPhone app")]}
        opened, posted = self.check(runs, jobs)
        issue = posted[0] | {"user": APP, "labels": [{"name": c.UNBLOCKER}]}
        self.assertEqual((opened, c.main_red(issue)), (31, (SHA_B, 2)))
        self.assertEqual(issue["title"], "Fix red CodeQL build (Xcode 26.6) at bbbbbbb")
        self.assertIn("fix Xcode 26.6 compatibility only", issue["body"])
        self.assertEqual(c.red_title(SHA_B, ["ci-core"]), "Fix red main CI at bbbbbbb")
        jobs[2] = [job("build", "failure", 7, step=a.FINDINGS_STEP)]  # A finding gets a line (`scan_notices`).
        self.assertEqual(self.check(runs, jobs), (None, []))
        steps = {step.get("name") for step in load_workflow(WORKFLOWS / "ci.yml")["jobs"]["build"]["steps"]}
        self.assertLessEqual(set(a.CODEQL_COMPILE) | {a.FINDINGS_STEP}, steps)

    def test_a_testflight_build_error_opens_a_fix_idea_and_signing_upload_or_a_lost_mac_does_not(self):
        # Owner 2026-12-26: merge groups build nothing, so two PRs that don't fit together first fail here.
        step = "Archive, cloud-sign and upload to TestFlight"
        runs = [ci_run(2, SHA_B, "push"), ci_run(1, SHA_A, "push")]
        green = [job("ci-core", "success"), job("testflight", "success", step=step)]
        failed = {2: [job("ci-core", "success"), job("testflight", "failure", 7, step=step)], 1: green}
        broken = "2026-12-26T01:00:00.1Z /Users/runner/work/changelog/changelog/App/A.swift:24:9: error: 'x' is inaccessible\n"
        for log, opens in ((broken, True), ("2026-12-26T01:00:00.1Z ** ARCHIVE FAILED **\n", True),
                           ("Stack dump:\n** ARCHIVE FAILED **\n", True),  # A compiler crash names no line (#735).
                           ("error: exportArchive No profiles for 'x' were found\n** EXPORT FAILED **\n", False),
                           ('/w/Changelog.xcodeproj: error: Signing for "Changelog" requires a development team.\n'
                            "** ARCHIVE FAILED **\n", False),
                           ('error: "ChangelogWidgets" requires a provisioning profile with the App Groups feature.\n'
                            "** ARCHIVE FAILED **\n", False),
                           ("error: No Accounts: Add a new account in Accounts settings.\n** ARCHIVE FAILED **\n", False),
                           ("error: Unable to log in with account 'x'.\n** ARCHIVE FAILED **\n", False),
                           ("error: Your session has expired. Please log in.\n** ARCHIVE FAILED **\n", False),
                           ("error: Authentication failed\n** ARCHIVE FAILED **\n", False),
                           ("error: Build input file cannot be found: '/w/App/AccountScreen.swift'\n** ARCHIVE FAILED **\n", True),
                           (broken + 'error: Signing for "Changelog" requires a development team.\n** ARCHIVE FAILED **\n', True),
                           ("xcodebuild: error: Could not resolve package dependencies\n", False), ("", False)):
            with self.subTest(log=log), patch.object(a, "read", return_value=log) as read:
                opened, posted = self.check(runs, failed)
                self.assertEqual(opened, 31 if opens else None)
                self.assertEqual(read.call_args.args, ("--allow-escape-sequences", f"repos/{REPO}/actions/jobs/7/logs"))
                if opens:
                    issue = posted[0] | {"user": APP, "labels": [{"name": c.UNBLOCKER}]}
                    self.assertEqual(c.main_red(issue), (SHA_B, 2))
                    self.assertIn("two merged changes that don't fit together", issue["body"])
        with patch.object(a, "read", side_effect=AssertionError):
            lost = {2: [job("ci-core", "success"), job("testflight", "cancelled", 7, step=None)], 1: green}
            self.assertEqual(self.check(runs, lost), (None, []))
        with patch.object(a, "read", side_effect=a.GitHubOperationError("HTTP 404")):  # A Mac lost at work leaves no log.
            self.assertEqual(self.check(runs, failed), (None, []))
        with patch.object(a, "read", return_value=broken):  # A newer upload: fixed.
            self.assertEqual(self.check([ci_run(3, SHA_C, "push"), *runs], failed | {3: green}), (None, []))

    def test_timeout_counts_and_infra_or_known_idea_or_halt_opens_nothing(self):
        runs = [ci_run(3, SHA_C)]
        timeout = {"annotation_level": "failure", "message": "The job has exceeded the maximum execution time of 75m"}
        jobs = {3: [job("ci-core", "success"), job("ci-ios-test", "cancelled", 7)]}
        self.assertEqual(self.check(runs, jobs, [timeout])[0], 31)
        self.assertEqual(self.check(runs, jobs, [])[0], None)  # Cancelled mid-run without a timeout: no verdict.
        setup = {3: [job("ci-ios-test", "failure", 7, step="Require Xcode 27.2")]}
        self.assertEqual(self.check(runs, setup)[0], None)
        red = {3: [job("ci-ios-test", "failure", 7)]}
        self.assertEqual(self.check(runs, red, issues=[red_idea()])[0], None)  # One open at a time.
        self.assertEqual(self.check(runs, red, issues=[red_idea(SHA_C, 3, state="closed", since=None)])[0], None)
        self.assertEqual(self.check(runs, red, issues=[red_idea(state="closed")])[0], 31)
        self.assertEqual(self.check(runs, red, halt=True)[0], None)

    def test_a_fix_idea_closes_once_all_its_jobs_are_green_again(self):
        # #963: green in run 53072798601, closed by hand. Open, it would have hidden the next red `main`.
        both = ("ci-ios-screens", "ci-ios-test")
        idea, fix = red_idea(jobs=both), {"number": 31, "head": {"repo": {"full_name": REPO}}, "body": "Fixes #30"}
        build = {"id": 9, "status": "in_progress", "head_branch": "main", "display_title": "Mac builder pilot, idea 30"}

        def closed(*results, issue=idea, pulls=(), builds=(), halt=False):
            """`results` of both jobs in full-suite runs 2, 3, ..."""
            def api(path, **_):
                if "factory%3Ahalt" in path:
                    return [{"number": 1}] if halt else []
                if "labels=factory%3Aunblocker&state=open" in path:
                    return [issue]
                if "/workflows/ci.yml/runs?" in path:
                    return {"workflow_runs": [ci_run(n, SHA_C) for n in range(2, 2 + len(results))] if "event=workflow_dispatch" in path else []}
                if "/attempts/" in path:
                    return {"jobs": [job(*row) for row in zip(both, results[int(path.split("/runs/")[1].split("/")[0]) - 2])]}
                return {"pulls": list(pulls), "actions": {"workflow_runs": list(builds)}}[path.split("/")[3].partition("?")[0]]
            done = []
            with patch.object(a, "api", api), patch.object(a, "write_json", lambda path, method, body: done.append((path, method, body))):
                self.assertEqual(a.close_green(REPO), [30] if done else [])
            return done
        red, passed = ("failure", "failure"), ("success", "success")
        run = f"[run {{0}}](https://github.com/{REPO}/actions/runs/{{0}})".format
        line = "Closed by the factory: `ci-ios-screens`, `ci-ios-test` passed on `main` since, in {}."
        self.assertEqual(closed(red, passed), [
            (f"repos/{REPO}/issues/30/comments", "POST", {"body": line.format(run(3))}),
            (f"repos/{REPO}/issues/30", "PATCH", {"state": "closed", "state_reason": "completed"})])
        self.assertEqual(closed(red, ("success", "failure"), ("skipped", "success"))[0][2], {"body": line.format(f"{run(3)}, {run(4)}")})
        self.assertTrue(closed(passed, builds=[build | {"status": "completed"}], pulls=[fix | {"body": "Fixes #7"}]))
        for why, results, case in (
                ("red", [red], {}), ("red again", [passed, red], {}), ("one still red", [red, ("success", "failure")], {}),
                ("one never ran since", [("skipped", "success")], {}), ("its pull request", [passed], {"pulls": [fix]}),
                ("its build", [passed], {"builds": [build]}), ("halt", [passed], {"halt": True}),
                ("a person's", [passed], {"issue": idea | {"user": {"id": 1, "login": "x", "type": "User"}}}),
                ("edited", [passed], {"issue": idea | {"body": idea["body"] + "\nAlso do this."}})):
            with self.subTest(why):
                self.assertEqual(closed(*results, **case), [])

    def test_wakes_on_main_ci_runs_only(self):
        done = {"path": ".github/workflows/ci.yml", "event": "push", "head_branch": "main"}
        self.assertTrue(a.main_ci("workflow_run", {"workflow_run": done}))
        self.assertTrue(a.main_ci("workflow_run", {"workflow_run": done | {"event": "workflow_dispatch"}}))
        self.assertFalse(a.main_ci("workflow_run", {"workflow_run": done | {"event": "pull_request"}}))
        self.assertFalse(a.main_ci("issues", {"workflow_run": done}))

    def dispatch(self, runs, files=(), status="ahead", held=None, waiting=None):
        sent = []
        def api(path, **_):
            if "/workflows/ci.yml/runs?status=" in path:
                if isinstance(waiting, Exception):
                    raise waiting
                busy = "status=in_progress" in path and waiting
                return {"workflow_runs": [{"id": 5, "event": waiting}] if busy else []}
            if path.endswith("/actions/runs/5/jobs?per_page=100"):
                return {"jobs": [{"name": "ci-ios-screens", "status": "queued"}]}
            if "/workflows/ci.yml/runs?" in path:
                self.assertIn("branch=main&event=workflow_dispatch", path)
                return {"workflow_runs": list(runs)}
            if path.endswith("/commits/main"):
                return {"sha": SHA_C}
            if "/compare/" in path:
                self.assertTrue(path.endswith(f"/compare/{SHA_A}...{SHA_C}"), path)
                return {"status": status, "files": [{"filename": f} for f in files]}
            raise AssertionError(path)
        with (patch.object(a, "api", api), patch.object(a, "write_json", lambda p, m, b: sent.append((p, b))),
              patch.object(a, "drain", lambda: held)):
            return a.dispatch_full(REPO, NOW), sent

    def test_full_suite_every_2_h_or_6_h_in_drain_only_when_main_changed_since_the_last_full_run(self):
        old = "2026-12-16T09:30:00Z"  # 2.5 h before NOW.
        dispatched = (SHA_C, [(f"repos/{REPO}/actions/workflows/ci.yml/dispatches",
                               {"ref": "main", "inputs": {"suite": "full"}})])
        self.assertEqual(self.dispatch([]), dispatched)  # Never ran.
        self.assertEqual(self.dispatch([ci_run(1, SHA_A, created_at=old)], ["App/QuickLogView.swift"]), dispatched)
        self.assertEqual(self.dispatch([ci_run(1, SHA_A, created_at=old)], ["docs/PRODUCT.md"]), (None, []))
        self.assertEqual(self.dispatch([ci_run(1, SHA_A, created_at=old)], ["docs/a.md"], "diverged"), dispatched)
        self.assertEqual(self.dispatch([ci_run(1, SHA_A)], ["App/QuickLogView.swift"]), (None, []))  # 1 h ago.
        self.assertEqual(self.dispatch([ci_run(1, SHA_A, created_at=old, status="in_progress")]), (None, []))
        self.assertEqual(self.dispatch([ci_run(1, SHA_C, created_at=old, conclusion="failure")]), (None, []))
        # Owner B (#79 comment 7925401172): every 12 h during drain mode.
        held = {"since": "2026-12-20", "why": "owner drain"}
        changed = (["App/QuickLogView.swift"], "ahead", held)
        self.assertEqual(self.dispatch([ci_run(1, SHA_A, created_at=old)], *changed), (None, []))
        self.assertEqual(self.dispatch([ci_run(1, SHA_A, created_at="2026-12-16T05:59:00Z")], *changed), (None, []))
        self.assertEqual(self.dispatch([ci_run(1, SHA_A, created_at="2026-12-15T23:59:00Z")], *changed), dispatched)
        nightly = ci_run(2, SHA_C, display_title="CI")
        self.assertEqual(self.dispatch([nightly, ci_run(1, SHA_A, created_at=old)], ["App/A.swift"]), dispatched)
        # Coordinator 2026-12-21 (Mac queue): a due run yields while PR shards wait for a Mac, ≤ 6 h.
        app = ["App/QuickLogView.swift"]
        self.assertEqual(self.dispatch([ci_run(1, SHA_A, created_at=old)], app, waiting="pull_request"), (None, []))
        self.assertEqual(self.dispatch([ci_run(1, SHA_A, created_at=old)], app, waiting="push"), dispatched)
        late = "2026-12-16T03:59:00Z"  # 8 h before NOW: gap 2 h + FULL_YIELD 6 h.
        self.assertEqual(self.dispatch([ci_run(1, SHA_A, created_at=late)], app, waiting="pull_request"), dispatched)
        self.assertEqual(self.dispatch([], waiting="pull_request"), dispatched)  # Never ran.
        self.assertEqual(self.dispatch([ci_run(1, SHA_A, created_at=old)], app, waiting=OSError("api")), dispatched)
        workflow = load_workflow(WORKFLOWS / "ci.yml")
        self.assertEqual(workflow["true"]["workflow_dispatch"]["inputs"]["suite"]["options"], ["nightly", "full"])
        self.assertEqual(workflow["run-name"], f"${{{{ inputs.suite == 'full' && '{a.FULL_TITLE}' || '' }}}}")


def error(message, path="App/QuickLogStore.swift", line=42):
    return {"annotation_level": "failure", "path": path, "start_line": line, "message": message}


class SwiftFindingTests(unittest.TestCase):
    """Owner 2026-12-29 (ADR 0010): a Swift finding on `main` opens no idea, but nobody misses it."""
    path_rule, log_rule = "swift/path-injection: Synthetic `flow` reaches a file", "swift/cleartext-logging: Synthetic value logged"

    def setUp(self):
        self.nights, self.log, self.down, self.text = [], [], False, None

    def night(self, *said, step=None, title="CI", **change):
        """The next CI run on `main`, newest first as GitHub lists them. `said` = annotations of a red scan."""
        n = len(self.nights) + 1
        step = step or (a.FINDINGS_STEP, "failure" if said else "success")
        exit_code = {"annotation_level": "failure", "path": ".github", "start_line": 1, "message": "Process completed with exit code 1."}
        self.nights.insert(0, (ci_run(n, SHA_A, display_title=title, conclusion="success" if step[1] in ("success", "skipped") else "failure") | change, [
            {"name": "ci-core", "id": 1, "conclusion": "success", "steps": []},
            {"name": "build", "id": n, "conclusion": step[1], "steps": [{"name": step[0], "conclusion": step[1]}]}], [*said[:10], exit_code]))
        self.text = "\n".join(f"2026-12-29T01:28:32.5Z ##[error]{one['message']}" for one in [*said, exit_code])
        return n

    def wake(self):
        """Runs new lines were posted for. Only the App token could open an idea, and none is there."""
        def api(path, **_):
            if "/workflows/ci.yml/runs?" in path:
                self.assertIn("branch=main&event=workflow_dispatch&status=completed&per_page=100", path)
                return {"workflow_runs": [run for run, *_ in self.nights]}
            if path.endswith("/jobs?filter=all&per_page=100"):
                return {"jobs": next(jobs for run, jobs, _ in self.nights if f"/runs/{run['id']}/" in path)}
            if "/annotations" in path:
                return next(said for run, _, said in self.nights if f"/check-runs/{run['id']}/" in path)
            if "/issues/84/comments" in path:
                return list(self.log)
            raise AssertionError(path)

        def write(path, method, body):
            self.assertEqual((path, method), (f"repos/{REPO}/issues/84/comments", "POST"))
            if self.down:
                raise RuntimeError("HTTP 502")
            self.log.append(note(body["body"]))
        with patch.object(a, "api", api), patch.object(a, "write_json", write), patch.dict(os.environ), \
                patch.object(a, "read", side_effect=[self.text or RuntimeError("HTTP 410")] * 9), \
                patch.object(a.subprocess, "run", side_effect=AssertionError("no write but the line")):
            os.environ.pop("CANARY_TOKEN", None)
            return a.scan_notices(REPO)

    def test_one_line_per_finding_with_the_run_and_without_its_text(self):
        first = self.night(error(self.path_rule), error(self.log_rule, "Widgets/CareWidget.swift"))
        self.assertEqual(self.wake(), [first, first])
        for line in self.log:
            self.assertIn(f"https://github.com/{REPO}/actions/runs/{first})", line["body"])
            for told in ("swift/", ".swift", "Synthetic", "42"):
                self.assertNotIn(told, line["body"])
        self.assertEqual(self.wake(), [])
        self.night(title=a.FULL_TITLE, step=(a.FINDINGS_STEP, "skipped"))  # Green, but it didn't scan.
        self.night(error(self.path_rule, line=57), error(self.log_rule, "Widgets/CareWidget.swift"))
        self.assertEqual(self.wake(), [])  # Another night, another line of the file: the same two.
        twice = self.night(error(self.path_rule, line=57), error(self.path_rule, line=90),
                           error(self.log_rule, "Widgets/CareWidget.swift"))
        self.assertEqual(self.wake(), [twice])  # The same mistake a second time in that file.

    def test_a_lost_wake_or_a_failed_post_only_delays_the_line(self):
        self.night()
        red = self.night(error(self.path_rule))
        # Nobody woke that night. Since then: the full suite, a night that didn't compile, one that lost its Mac.
        self.night(title=a.FULL_TITLE, step=(a.FINDINGS_STEP, "skipped"))
        self.night(step=("Build unsigned iPhone app", "failure"))
        self.night(step=("Set up job", "cancelled"))
        self.down = True
        self.assertRaises(RuntimeError, self.wake)
        self.assertEqual(self.log, [])
        self.down = False
        self.assertEqual(self.wake(), [red])
        self.assertEqual(self.wake(), [])
        self.night()
        self.assertEqual(self.wake(), [])  # Fixed.
        back = self.night(error(self.path_rule))
        self.assertEqual(self.wake(), [back])

    def test_a_finding_fixed_before_anyone_woke_is_told_too_and_an_unreadable_red_scan_counts_as_one(self):
        red = self.night(error(self.path_rule))
        self.night()
        self.assertEqual(self.wake(), [red])
        blank = self.night(step=(a.FINDINGS_STEP, "failure"))  # GitHub lost the annotations.
        self.assertEqual(self.wake(), [blank])
        self.night(step=(a.FINDINGS_STEP, "failure"))
        self.assertEqual(self.wake(), [])

    def test_a_scan_nobody_can_read_is_no_proof_that_a_finding_is_gone(self):
        self.night(error(self.path_rule))
        self.wake()
        blank = self.night(step=(a.FINDINGS_STEP, "failure"))
        self.assertEqual(self.wake(), [blank])
        self.night(error(self.path_rule))
        self.assertEqual(self.wake(), [])

    def test_more_findings_than_github_annotates_get_their_line_too(self):
        first = self.night(*(error(self.path_rule, f"App/{n}.swift") for n in range(10)), error(self.log_rule), error(self.log_rule))
        log, self.text = self.text, None
        self.assertEqual(self.wake(), [first] * 10)  # The log can't be read yet.
        self.text = log
        self.assertEqual(self.wake(), [first] * 2)
        self.assertEqual(self.wake(), [])

    def test_a_week_that_never_got_to_scan_and_a_rerun_cut_short_hide_nothing(self):
        def broken():
            for _ in range(a.SCANS):
                self.night(step=("Build unsigned iPhone app", "failure"))
        red = self.night(error(self.path_rule))
        rerun = {"name": "build", "id": 99, "conclusion": "cancelled", "steps": [{"name": "Set up job", "conclusion": "cancelled"}]}
        self.nights[0][1].append(rerun)
        broken()
        self.assertEqual(self.wake(), [red])
        self.night(conclusion="failure")  # The scan was clean, a tour failed.
        broken()
        back = self.night(error(self.path_rule))
        self.assertEqual(self.wake(), [back])
        for _ in range(2 * a.SCANS):  # Unfixed for weeks: still one line. The nightly alarm repeats itself.
            self.night(error(self.path_rule))
            self.assertEqual(self.wake(), [])

    def test_every_pass_looks_and_a_failed_look_does_not_stop_the_rest(self):
        def step(name, **how):
            return patch.object(a, name, **how)
        with patch.dict(os.environ, GH_REPO=REPO, SWEEP="false", EVENT="schedule", GITHUB_EVENT_PATH=os.devnull), \
                step("scan_notices", side_effect=RuntimeError) as look, patch.object(a.parts, "tell", return_value=[]), \
                step("nightly", return_value="ok") as alarm, patch("builtins.print"):
            a.main(["daily"])
        look.assert_called_once_with(REPO)
        alarm.assert_called_once()  # Its daily "has not passed since" line is the second notice.
        with tempfile.NamedTemporaryFile("w") as event, patch.dict(os.environ, GH_REPO=REPO, SWEEP="true", EVENT="schedule", GITHUB_EVENT_PATH=event.name), \
                step("close_green", side_effect=RuntimeError) as close, step("open_red_main") as opened, patch("builtins.print"), \
                step("dispatch_full") as full, step("api", side_effect=RuntimeError):
            event.write("{}")
            event.flush()
            a.main(["daily"])
        for one in (close, opened, full):
            one.assert_called_once()


class NightlyTests(unittest.TestCase):
    """Owner 2026-12-18 Mac budget: Swift CodeQL build and qa-tour nightly on main tip, with a missed-run alarm."""

    def run_nightly(self, now, runs, jobs=(), sweep=True, comments=(), drain=None):
        writes = []
        def api(path, **_):
            if "/workflows/ci.yml/runs?" in path:
                self.assertIn("branch=main&event=workflow_dispatch", path)
                return {"workflow_runs": list(runs)}
            if "/attempts/" in path:
                return {"jobs": list(jobs)}
            if "/issues/84/comments" in path:
                return list(comments)
            self.fail(path)
        with patch.object(a, "api", api), patch.object(a, "write_json", lambda p, m, b: writes.append((p, b))), \
                patch.object(a, "drain", lambda: drain):
            return a.nightly(REPO, now, sweep), writes

    def test_dispatches_once_a_day_and_alarms_after_26_h_without_both_jobs_passing(self):
        day = datetime(2026, 12, 19, 1, tzinfo=timezone.utc)
        ran = [{"name": "build", "conclusion": "success"}, {"name": "qa-tour", "conclusion": "success"}]
        today = {"id": 2, "run_attempt": 1, "status": "in_progress", "created_at": "2026-12-19T00:13:00Z"}
        yesterday = {"id": 1, "run_attempt": 1, "status": "completed", "created_at": "2026-12-18T00:13:00Z",
                     "updated_at": "2026-12-18T01:20:00Z"}
        result, writes = self.run_nightly(day, [yesterday], ran)
        self.assertEqual((result, [p for p, _ in writes]), ("dispatched", [f"repos/{REPO}/actions/workflows/ci.yml/dispatches"]))
        self.assertEqual(self.run_nightly(day, [today, yesterday], ran), ("ok", []))  # Already dispatched today.
        self.assertEqual(self.run_nightly(day, [], sweep=False), ("ok", []))  # First 26 h after the switch: quiet.
        late = day + timedelta(hours=26)
        for tour in ("skipped", "failure", "cancelled"):  # Run 50267891174: 60-min cancel, unvalidated upload.
            result, writes = self.run_nightly(late, [yesterday], [{"name": "build", "conclusion": "success"},
                                                                {"name": "qa-tour", "conclusion": tour}], sweep=False)
            self.assertEqual(result, "missed", tour)
        [(path, body)] = writes
        self.assertEqual(path, f"repos/{REPO}/issues/84/comments")  # Bot log (#147 retired 2026-12-22).
        self.assertTrue(body["body"].startswith("Nightly CodeQL build and qa-tour have not both passed since the switch"))
        posted = {"user": {"id": a.BOT_ID}, "created_at": "x", "updated_at": "x", "body": body["body"]}
        self.assertEqual(self.run_nightly(late, [yesterday], [], sweep=False, comments=[posted]), ("ok", []))  # Once a day.
        recent = yesterday | {"updated_at": "2026-12-20T01:30:00Z"}
        self.assertEqual(self.run_nightly(late, [recent], ran, sweep=False), ("ok", []))

    def test_owner_drain_needs_only_codeql_build_and_never_alarms_on_the_tour(self):
        # Owner drain 2026-12-19: qa-tour paused; CodeQL build stays nightly.
        held = {"since": "2026-12-20", "why": "owner drain 2026-12-19"}
        late = datetime(2026, 12, 20, 3, tzinfo=timezone.utc)
        done = {"id": 1, "run_attempt": 1, "status": "completed", "created_at": "2026-12-20T00:13:00Z",
                "updated_at": "2026-12-20T01:20:00Z"}
        build = [{"name": "build", "conclusion": "success"}, {"name": "qa-tour", "conclusion": "skipped"}]
        self.assertEqual(self.run_nightly(late + timedelta(hours=20), [done], build, sweep=False, drain=held), ("ok", []))
        result, [(_, body)] = self.run_nightly(late + timedelta(hours=30), [done], build[1:], sweep=False, drain=held)
        self.assertEqual(result, "missed")
        self.assertTrue(body["body"].startswith("Nightly CodeQL build has not passed since the switch to nightly. "
                                                "QA tour paused (owner drain)."))
        self.assertTrue(json.loads(a.DRAIN.read_text())["why"].startswith("owner drain"))
        gate = load_workflow(WORKFLOWS / "ci.yml")["jobs"]["release-gate"]["steps"][-1]["run"]
        self.assertIn("qa_tour=false qa_tour_shipped=false qa_tour_light=false qa_tour_ax5=false", gate)


class FirstAttemptTests(unittest.TestCase):
    # #390 screens job 155494168015: Dark failed iteration 1 at TodayLayoutEvidence.swift:100, passed on retry.
    LOG = "\n".join([
        "2026-12-18T22:38:13.1Z Test Case '-[QuickLogUITests.QuickLogScreenshotTests testSyntheticQuickLogDark]' started.",
        "2026-12-18T22:45:14.1Z /Users/runner/work/changelog/changelog/QuickLogUITests/TodayLayoutEvidence.swift:100: "
        "error: -[QuickLogUITests.QuickLogScreenshotTests testSyntheticQuickLogDark] : Failed to terminate",
        "2026-12-18T22:45:14.2Z /Users/runner/work/changelog/changelog/QuickLogUITests/SyntheticJournal.swift:9: "
        "error: -[QuickLogUITests.QuickLogScreenshotTests testSyntheticQuickLogDark] : later error",
        "2026-12-18T22:45:20.1Z Test Case '-[QuickLogUITests.QuickLogScreenshotTests testSyntheticQuickLogDark]' failed (426.290 seconds).",
        "2026-12-18T22:45:21.1Z Test Case '-[QuickLogUITests.QuickLogScreenshotTests testSyntheticQuickLogDark]' started.",
        "2026-12-18T22:55:53.1Z Test Case '-[QuickLogUITests.QuickLogScreenshotTests testSyntheticQuickLogDark]' passed (633.054 seconds).",
        "2026-12-18T22:56:00.1Z Test Case '-[QuickLogUITests.QuickLogScreenshotTests testSyntheticQuickLogDarkAX]' started.",
        "2026-12-18T22:59:00.1Z Test Case '-[QuickLogUITests.QuickLogScreenshotTests testSyntheticQuickLogDarkAX]' failed (180.000 seconds).",
    ])

    def test_records_each_failed_attempt_with_its_first_error_site_even_when_the_retry_passed(self):
        self.assertEqual(flakes.attempts(self.LOG), [("testSyntheticQuickLogDark", 426.29, "TodayLayoutEvidence.swift:100"),
                                                     ("testSyntheticQuickLogDarkAX", 180.0, "unknown site")])
        run = {"id": 9, "head_sha": "a" * 40, "event": "pull_request"}
        jobs = [{"id": 1, "name": "ci-ios-screens", "runner_name": "r", "conclusion": "success"},
                {"id": 2, "name": "ci-ios-test", "runner_name": "", "conclusion": "cancelled"},  # Never got a runner.
                {"id": 3, "name": "ci-core", "runner_name": "r", "conclusion": "success"},
                {"id": 4, "name": "ci-ios-test", "runner_name": "r", "conclusion": "cancelled"}]  # Log 404 (run 51004991336).
        logs, missing = [], flakes.GitHubOperationError("HTTP 404")
        def read(*args):
            if "/jobs/4/logs" in args[-1]:
                raise missing
            if "/logs" in args[-1]:
                logs.append(args[-1])
                return self.LOG
            self.assertIn("ci.yml/runs?created=%3E%3D2026-12-18T00:00:00Z", args[-1])
            return json.dumps([{"workflow_runs": [run]}])
        with patch.object(flakes, "read", read), patch.object(flakes, "api", return_value={"jobs": jobs}):
            rows, count = flakes.collect("example/changelog", datetime(2026, 12, 19, tzinfo=timezone.utc))
        self.assertEqual((count, logs), (1, ["repos/example/changelog/actions/jobs/1/logs"]))
        missing = flakes.GitHubOperationError("HTTP 500")  # Only a missing log is skipped.
        with patch.object(flakes, "read", read), patch.object(flakes, "api", return_value={"jobs": jobs}), \
                self.assertRaises(flakes.GitHubOperationError):
            flakes.collect("example/changelog", datetime(2026, 12, 19, tzinfo=timezone.utc))
        self.assertEqual(rows[0] | {"seconds": 0}, {"test": "testSyntheticQuickLogDark", "seconds": 0,
                         "site": "TodayLayoutEvidence.swift:100", "sha": "aaaaaaa", "run": 9, "event": "pull_request"})
        self.assertEqual(flakes.line(rows + rows[:1], 3, "2026-12-19"), (
            "First-attempt XCTest failures, 24 h: 3 in 3 ci-ios shard jobs, 17 test-min. Costliest: "
            "`TodayLayoutEvidence.swift:100` testSyntheticQuickLogDark ×2, 14 min; `unknown site` testSyntheticQuickLogDarkAX"
            " ×1, 3 min.\n\n<!-- factory-flakes:v1:2026-12-19 -->"))


class QaAgeTests(unittest.TestCase):
    def test_one_daily_line_with_the_last_passing_tour(self):
        now = datetime(2026, 12, 19, 1, tzinfo=timezone.utc)
        runs = [{"id": 2, "run_attempt": 1, "updated_at": "2026-12-19T00:40:00Z"},
                {"id": 1, "run_attempt": 1, "updated_at": "2026-12-18T00:50:00Z"}]
        jobs = {2: [{"name": "qa-tour", "conclusion": "cancelled"}], 1: [{"name": "qa-tour", "conclusion": "success"}]}
        posts, comments = [], []
        def api(path, **_):
            if "/workflows/ci.yml/runs?" in path:
                return {"workflow_runs": runs}
            return {"jobs": jobs[int(path.split("/runs/")[1].split("/")[0])]}
        held = None
        with patch.object(a, "api", api), patch.object(a, "bot_comments", lambda *_: comments), \
                patch.object(a, "post", lambda repo, n, text: posts.append((n, text))), patch.object(a, "drain", lambda: held):
            self.assertEqual(a.qa_age(REPO, now), "posted")
            comments.append({"body": posts[0][1]})
            self.assertEqual(a.qa_age(REPO, now), "ok")  # Once a UTC day.
            comments.clear()
            held = {"since": "2026-12-20"}
            a.qa_age(REPO, now)
        paused = json.loads(Path(".github/factory/qa-tour.json").read_text())["paused"]
        line = (f"QA evidence: last passing QA tour 2026-12-18T00:50Z (run 1). Tour modes {'/'.join(paused['modes'])} paused: "
                f"{paused['why']} (#{paused['until']}).\n\n<!-- factory-qa-age:v1:2026-12-19 -->")
        self.assertEqual(posts, [(84, line), (84, "QA paused (owner drain since 2026-12-20). " + line)])


class DrillTests(unittest.TestCase):
    def setUp(self):
        self.comments = []
        self.enterContext(patch.object(a, "bot_comments", lambda *_: list(self.comments)))
        self.enterContext(patch.object(a, "post", lambda repo, n, text: self.comments.append(note(text, self.when))))

    def wake(self, event, minutes):
        self.when = (NOW + timedelta(minutes=minutes)).strftime("%Y-%m-%dT%H:%M:%SZ")
        return a.wake(REPO, event, "1", NOW + timedelta(minutes=minutes))

    def test_one_skip_per_week_then_recovery_and_replay_is_inert(self):
        self.assertTrue(self.wake("issue_comment", 0))
        self.assertTrue(self.wake("schedule", 1))
        self.assertTrue(self.wake("workflow_dispatch", 2))
        self.assertFalse(self.wake("issue_comment", 3))
        self.assertTrue(self.wake("schedule", 20))
        for event in ("issue_comment", "workflow_run"):
            self.assertTrue(self.wake(event, 30))
        stages = [a.DRILL.search(x["body"])[2] for x in self.comments]
        self.assertEqual(stages, ["armed", "skipped", "recovered"])
        entry = a.drill_log(REPO)[a.week(NOW)]
        self.assertEqual(entry["recovered"][1:3], ("1020", "schedule"))

    def test_bot_dispatched_wake_recovers_automatically_and_sweeps(self):
        # #213: review and planner-retry runs wake the controller with the Actions token.
        bot = {"sender": {"id": a.BOT_ID}}
        self.wake("schedule", 0)
        self.wake("issue_comment", 1)
        self.when = (NOW + timedelta(minutes=9)).strftime("%Y-%m-%dT%H:%M:%SZ")
        self.assertTrue(a.wake(REPO, "workflow_dispatch", "3", NOW + timedelta(minutes=9), bot))
        log = a.drill_log(REPO)
        self.assertEqual(log[a.week(NOW)]["recovered"][2], "bot_dispatch")
        for payload in (bot, {"sender": {"id": 1}}):
            with self.subTest(payload=payload), tempfile.TemporaryDirectory() as directory, \
                    patch.object(a, "wake", return_value=True):
                event_path, output = Path(directory, "event.json"), Path(directory, "out")
                event_path.write_text(json.dumps(payload))
                with patch.dict(os.environ, GH_REPO=REPO, EVENT="workflow_dispatch", RUN_ID="1",
                                GITHUB_EVENT_PATH=str(event_path), GITHUB_OUTPUT=str(output)):
                    a.main(["wake"])
                self.assertEqual(output.read_text(), "proceed=true\nsweep=true\n")

    def test_owner_heartbeat_on_status_is_the_backup_wake(self):
        owner = {"login": "Lead", "type": "User"}
        beat = {"action": "edited", "issue": {"number": a.HEARTBEAT_ISSUE},  # Closed #147 keeps the heartbeat.
                "comment": {"user": owner, "body": a.HEARTBEAT + "\nHeartbeat 2026-12-16T14:00:00Z"}}
        with patch.dict(os.environ, FACTORY_OWNER_LOGIN="lead"):
            self.assertTrue(a.heartbeat("issue_comment", beat))
            self.assertTrue(a.heartbeat("issue_comment", beat | {"action": "created"}))
            for event, payload in (("issues", beat), ("issue_comment", beat | {"action": "deleted"}),
                                   ("issue_comment", beat | {"issue": {"number": 84}}),
                                   ("issue_comment", beat | {"issue": {"number": a.HEARTBEAT_ISSUE, "pull_request": {}}}),
                                   ("issue_comment", beat | {"comment": beat["comment"] | {"user": {"login": "other", "type": "User"}}}),
                                   ("issue_comment", beat | {"comment": beat["comment"] | {"user": owner | {"type": "Bot"}}}),
                                   ("issue_comment", beat | {"comment": beat["comment"] | {"body": "Heartbeat " + a.HEARTBEAT}})):
                with self.subTest(event=event, payload=payload):
                    self.assertFalse(a.heartbeat(event, payload))
            self.when = NOW.strftime("%Y-%m-%dT%H:%M:%SZ")
            self.assertTrue(a.wake(REPO, "issue_comment", "1", NOW, beat))
            self.assertFalse(self.wake("issue_comment", 1))
            self.when = (NOW + timedelta(hours=24)).strftime("%Y-%m-%dT%H:%M:%SZ")
            self.assertTrue(a.wake(REPO, "issue_comment", "1", NOW + timedelta(hours=24), beat))
            self.assertEqual(a.drill_log(REPO)[a.week(NOW)]["recovered"][2], "heartbeat")
            for event, payload, sweep in (("issue_comment", beat, "true"), ("issue_comment", {}, "false"),
                                          ("workflow_dispatch", {}, "true")):
                with self.subTest(sweep=event), tempfile.TemporaryDirectory() as directory, \
                        patch.object(a, "wake", return_value=True):
                    event_path, output = Path(directory, "event.json"), Path(directory, "out")
                    event_path.write_text(json.dumps(payload))
                    with patch.dict(os.environ, GH_REPO=REPO, EVENT=event, RUN_ID="1", GITHUB_EVENT_PATH=str(event_path),
                                    GITHUB_OUTPUT=str(output)):
                        a.main(["wake"])
                    self.assertEqual(output.read_text(), f"proceed=true\nsweep={sweep}\n")
