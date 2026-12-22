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


def idea(day=DAY, **change):
    return {"number": 9, "user": APP, "labels": [{"name": c.LABEL}], "title": c.title(day), "body": c.body(day),
            "created_at": f"{day}T00:07:00Z"} | change


def note(body, when="2026-12-16T10:00:00Z", user=a.BOT_ID):
    return {"user": {"id": user}, "body": body, "created_at": when, "updated_at": when, "html_url": "synthetic"}


class CanaryTests(unittest.TestCase):
    def test_only_exact_app_idea_with_label_and_matching_day_qualifies(self):
        self.assertEqual(c.canary_day(idea()), DAY)
        for spoof in ({"user": {"id": 1, "login": c.APP_LOGIN, "type": "Bot"}}, {"user": {"id": 1, "login": "x", "type": "User"}},
                      {"labels": []}, {"title": c.title("2026-12-15")}, {"body": c.body(DAY) + "\nextra"},
                      {"body": c.body(DAY).replace(c.PATH, "App/Main.swift")}, {"created_at": "2026-12-15T23:59:00Z"},
                      {"pull_request": {}}):
            with self.subTest(spoof=spoof):
                self.assertIsNone(c.canary_day(idea(**spoof)))

    def test_planner_gets_text_only_for_verified_app_idea(self):
        import io

        out = io.StringIO()
        self.assertEqual(c.planner_output(idea(), out), 0)
        self.assertEqual(out.getvalue(), f"text<<EOF_CANARY\n{c.title(DAY)}\n\n{c.body(DAY)}\nEOF_CANARY\n")
        out = io.StringIO()
        self.assertEqual(c.planner_output(idea(user={"id": 7, "login": "owner", "type": "User"}), out), 0)
        self.assertEqual(c.planner_output(idea(labels=[]), out), 1)
        self.assertEqual(out.getvalue(), "")

    def test_template_passes_idea_form_without_decision(self):
        from scripts.factory.planner import admitted_issue, form_requires_decision

        self.assertFalse(form_requires_decision(c.body(DAY)))
        self.assertTrue(admitted_issue(c.APP_LOGIN, idea(), frozenset({"owner"})))
        self.assertFalse(admitted_issue(c.APP_LOGIN, idea(labels=[]), frozenset({"owner"})))
        self.assertFalse(admitted_issue("owner", idea(), frozenset({"owner"})))

    def test_replay_opens_one_idea_per_day_and_halt_opens_none(self):
        listed, posted, labels = [], [], []

        def api(path, **_):
            return [] if "factory%3Ahalt" in path else labels if "/labels?" in path else listed

        def create(args, **kw):
            payload = json.loads(kw["input"])
            posted.append((args[4].rsplit("/", 1)[1], payload))
            if args[4].endswith("/labels"):
                labels.append(payload)
                return type("R", (), {"returncode": 0, "stdout": "{}"})
            listed.append(idea(labels=[]))  # A dropped label must not allow a second idea.
            return type("R", (), {"returncode": 0, "stdout": json.dumps(idea())})

        with patch.object(a, "api", api), patch.object(a.subprocess, "run", create), \
                patch.dict(os.environ, CANARY_TOKEN="synthetic"):
            self.assertEqual(a.open_canary(REPO, NOW), 9)
            self.assertIsNone(a.open_canary(REPO, NOW))
        self.assertEqual([kind for kind, _ in posted], ["labels", "issues"])
        self.assertEqual(posted[1][1], {"title": c.title(DAY), "body": c.body(DAY), "labels": [c.LABEL]})
        with patch.object(a, "api", return_value=[{"number": 1}]), patch.object(a.subprocess, "run") as run:
            self.assertIsNone(a.open_canary(REPO, NOW + timedelta(days=1)))
            run.assert_not_called()

    def test_weekly_after_any_posted_pass_opens_mondays_only(self):
        gate = lambda result, day="2026-12-15": note(f"x\n\n<!-- factory-gate:v1:{day}:{result} -->")
        with patch.object(a, "bot_comments", return_value=[gate("PENDING")]):
            self.assertFalse(a.weekly(REPO))
        with patch.object(a, "bot_comments", return_value=[gate("PASS"), gate("PENDING", "2026-12-16")]):
            self.assertTrue(a.weekly(REPO))
        with patch.object(a, "api", side_effect=AssertionError("read")):
            self.assertIsNone(a.open_canary(REPO, NOW, weekly=True))  # Wednesday
            with self.assertRaisesRegex(AssertionError, "read"):
                a.open_canary(REPO, NOW - timedelta(days=2), weekly=True)  # Monday


class IosCanaryTests(unittest.TestCase):
    """Coordinator receipt #84 comment 7876112900: weekly iOS canary on an app path, outside the #84 gate."""

    def ios(self, day=DAY, **change):
        return idea(day, title=c.ios_title(day), body=c.ios_body(day)) | change

    def test_exact_ios_shape_is_admitted_but_never_a_gate_canary(self):
        from scripts.factory import assignment
        from scripts.factory.planner import admitted_issue, form_requires_decision

        self.assertEqual(c.ios_canary_day(self.ios()), DAY)
        self.assertIsNone(c.canary_day(self.ios()))  # The #84 streak counts docs canaries only.
        self.assertIsNone(c.ios_canary_day(idea()))
        for spoof in ({"labels": []}, {"body": c.ios_body(DAY).replace(c.IOS_PATH, "App/Main.swift")},
                      {"title": c.title(DAY)}, {"created_at": "2026-12-15T23:59:00Z"}):
            with self.subTest(spoof=spoof):
                self.assertIsNone(c.ios_canary_day(self.ios(**spoof)))
        self.assertIn(f"`{c.IOS_PATH}`", c.ios_body(DAY))
        self.assertFalse(form_requires_decision(c.ios_body(DAY)))
        self.assertTrue(admitted_issue(c.APP_LOGIN, self.ios(), frozenset({"owner"})))
        self.assertEqual(assignment.canary_day(self.ios()), DAY)
        self.assertIn('static let day = "', Path(c.IOS_PATH).read_text())

    def test_opens_wednesdays_once_and_reports_one_row(self):
        listed, posted = [], []
        def api(path, **_):
            return [] if "factory%3Ahalt" in path else listed
        def create(args, **kw):
            posted.append(json.loads(kw["input"]))
            listed.append(self.ios())
            return type("R", (), {"returncode": 0, "stdout": json.dumps(self.ios())})
        with patch.object(a, "api", api), patch.object(a.subprocess, "run", create), \
                patch.dict(os.environ, CANARY_TOKEN="synthetic"):
            with patch.object(a, "drain", lambda: {"since": "2026-12-20"}):
                self.assertIsNone(a.open_ios_canary(REPO, NOW))  # Owner drain 2026-12-19: paused.
            with patch.object(a, "drain", lambda: None):
                self.assertIsNone(a.open_ios_canary(REPO, NOW - timedelta(days=2)))  # Monday: docs only.
                self.assertEqual(a.open_ios_canary(REPO, NOW), 9)  # 2026-12-16 is a Wednesday.
                self.assertIsNone(a.open_ios_canary(REPO, NOW))
        self.assertEqual(posted, [{"title": c.ios_title(DAY), "body": c.ios_body(DAY), "labels": [c.LABEL]}])
        rows, merged = [], {}
        with patch.object(a, "api", lambda *_, **__: [self.ios(), idea()]), \
                patch.object(a, "bot_comments", lambda *_: rows), \
                patch.object(a, "merged", lambda repo, n: merged.get(n, (None, None))), \
                patch.object(a, "post", lambda repo, n, text: rows.append({"body": text})):
            self.assertIsNone(a.ios_row(REPO, datetime(2026, 12, 16, 1, tzinfo=timezone.utc)))  # Open under 6 h: wait.
            merged[9] = (datetime(2026, 12, 16, 2, 37, tzinfo=timezone.utc), 31)
            self.assertEqual(a.ios_row(REPO, NOW), DAY)
            self.assertIsNone(a.ios_row(REPO, NOW))  # Once per canary.
            rows.clear()
            merged.clear()
            self.assertEqual(a.ios_row(REPO, NOW + timedelta(hours=6)), DAY)
        self.assertEqual(rows[0]["body"], f"iOS canary {DAY}: not merged in 6 h (#9). Outside the #84 gate.\n\n"
                                          f"<!-- factory-ios-canary:v1:{DAY} -->")


RULE, FILE = "swift/path-injection", "App/QuickLogStore.swift"


def finding_idea(**change):
    body = c.finding_body(RULE, FILE, 42, "Synthetic flow reaches a file path")
    return {"number": 12, "user": APP, "labels": [{"name": c.FINDING_LABEL}], "title": c.finding_title(RULE, FILE),
            "body": body} | change


class CodeQLFindingTests(unittest.TestCase):
    """Red Swift CodeQL on main was seen by nobody: each finding becomes one verified idea for the factory."""

    def test_only_exact_app_finding_idea_qualifies_and_reaches_planner(self):
        import io
        from scripts.factory.planner import admitted_issue, form_requires_decision

        self.assertEqual(c.finding(finding_idea()), (RULE, FILE))
        self.assertFalse(form_requires_decision(finding_idea()["body"]))
        self.assertTrue(admitted_issue(c.APP_LOGIN, finding_idea(), frozenset({"owner"})))
        body = finding_idea()["body"]
        for spoof in ({"user": {"id": 1, "login": "x", "type": "User"}}, {"labels": []}, {"title": "CodeQL other"},
                      {"body": body + "\nextra"}, {"body": body.replace("file path", "file `path`")},
                      {"body": body.replace(f"v1:{RULE}:{FILE}", f"v1:{RULE}:App/Other.swift")}, {"pull_request": {}}):
            with self.subTest(spoof=spoof):
                self.assertIsNone(c.finding(finding_idea(**spoof)))
                self.assertFalse(admitted_issue(c.APP_LOGIN, finding_idea(**spoof), frozenset({"owner"})))
        out = io.StringIO()
        self.assertEqual(c.planner_output(finding_idea(), out), 0)
        self.assertIn(c.finding_title(RULE, FILE), out.getvalue())

    def scan(self, conclusion="failure", issues=()):
        notes = [{"annotation_level": "failure", "path": FILE, "start_line": 42,
                  "message": f"{RULE}: Synthetic flow reaches a `file` path <b>\nnext"},
                 {"annotation_level": "failure", "path": FILE, "start_line": 50, "message": f"{RULE}: Same rule, same file"},
                 {"annotation_level": "failure", "path": "App/QuickLogView.swift", "start_line": 7,
                  "message": "swift/cleartext-logging: Synthetic value logged"},
                 {"annotation_level": "failure", "path": ".github", "start_line": 1, "message": "Process completed with exit code 1."}]
        def api(path, **_):
            if "/workflows/ci.yml/runs?" in path:
                self.assertIn("event=workflow_dispatch", path)  # Owner 2026-12-18: nightly build only.
                return {"workflow_runs": [{"id": 3, "run_attempt": 1, "path": ".github/workflows/ci.yml",
                                           "head_branch": "main", "event": "workflow_dispatch"}]}
            if "/jobs?" in path:
                return {"jobs": [{"name": "ci-core", "id": 4, "conclusion": "success"},
                                 {"name": "build", "id": 5, "conclusion": conclusion}]}
            if "/check-runs/5/annotations" in path:
                return notes
            if "factory%3Ahalt" in path or "/labels?" in path:
                return []
            if "factory%3Acodeql" in path:
                return list(issues)
            raise AssertionError(path)
        posted = []
        def create(args, **kw):
            payload = json.loads(kw["input"])
            posted.append((args[4].rsplit("/", 1)[1], payload))
            issue = payload | {"number": 20 + len(posted), "user": APP,
                               "labels": [{"name": label} for label in payload.get("labels", [])]}
            return type("R", (), {"returncode": 0, "stdout": json.dumps(issue)})
        with patch.object(a, "api", api), patch.object(a.subprocess, "run", create), \
                patch.dict(os.environ, CANARY_TOKEN="synthetic"):
            return a.open_findings(REPO), posted

    def test_red_scan_opens_one_idea_per_rule_and_file_and_skips_known(self):
        opened, posted = self.scan()
        issues = [payload for kind, payload in posted if kind == "issues"]
        self.assertEqual(len(opened), 2)
        self.assertEqual([i["title"] for i in issues],
                         ["CodeQL swift/cleartext-logging in App/QuickLogView.swift", c.finding_title(RULE, FILE)])
        self.assertIn("line 42: Synthetic flow reaches a file path b next", issues[1]["body"])
        self.assertEqual(posted[0][0], "labels")
        self.assertEqual(self.scan(issues=[finding_idea()])[0], [22])
        self.assertEqual(self.scan(conclusion="success"), ([], []))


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
        for spoof in ({"user": {"id": 1, "login": "x", "type": "User"}}, {"labels": [{"name": c.LABEL}]},
                      {"title": "Fix red main CI"}, {"body": body + "\nextra"}, {"pull_request": {}},
                      {"body": body.replace("run 2.", "run 3.")}, {"body": body.replace(f"`{SHA_A}...", f"`{SHA_C}...")},
                      {"body": c.red_body(SHA_B, 2, ["ci-ios-test", "ci-core"])},
                      {"body": c.red_body(SHA_B, 2, ["deploy"])}):
            with self.subTest(spoof=spoof):
                self.assertIsNone(c.main_red(red_idea(**spoof)))
                self.assertFalse(admitted_issue(c.APP_LOGIN, red_idea(**spoof), frozenset({"owner"})))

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
        jobs[2] = [job("build", "failure", 7, step="Fail on Swift findings")]  # Findings have their own ideas.
        self.assertEqual(self.check(runs, jobs), (None, []))
        steps = {step.get("name") for step in load_workflow(WORKFLOWS / "ci.yml")["jobs"]["build"]["steps"]}
        self.assertLessEqual(set(a.CODEQL_COMPILE) | {"Fail on Swift findings"}, steps)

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
        # Coordinator 2026-12-21 (Mac queue): a due run yields while PR or merge-group shards wait for a Mac, ≤ 6 h.
        app = ["App/QuickLogView.swift"]
        for event in ("pull_request", "merge_group"):
            self.assertEqual(self.dispatch([ci_run(1, SHA_A, created_at=old)], app, waiting=event), (None, []))
        self.assertEqual(self.dispatch([ci_run(1, SHA_A, created_at=old)], app, waiting="push"), dispatched)
        late = "2026-12-16T03:59:00Z"  # 8 h before NOW: gap 2 h + FULL_YIELD 6 h.
        self.assertEqual(self.dispatch([ci_run(1, SHA_A, created_at=late)], app, waiting="pull_request"), dispatched)
        self.assertEqual(self.dispatch([], waiting="pull_request"), dispatched)  # Never ran.
        self.assertEqual(self.dispatch([ci_run(1, SHA_A, created_at=old)], app, waiting=OSError("api")), dispatched)
        workflow = load_workflow(WORKFLOWS / "ci.yml")
        self.assertEqual(workflow["true"]["workflow_dispatch"]["inputs"]["suite"]["options"], ["nightly", "full"])
        self.assertEqual(workflow["run-name"], f"${{{{ inputs.suite == 'full' && '{a.FULL_TITLE}' || '' }}}}")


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
        with patch.object(a, "drain", lambda: held), patch.object(a, "api", side_effect=AssertionError("dispatch")):
            self.assertEqual(a.dispatch_agent_qa(REPO, late), "paused (owner drain)")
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
        self.assertEqual([flakes.mode(t) for t in ("testTodayLight", "testSyntheticQuickLogDarkAX",
                                                   "testBackupRestoreDark", "testSyntheticQuickLogIncreasedContrast")],
                         ["light", "dark-ax", "dark", "contrast"])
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
        self.assertEqual(rows[0] | {"seconds": 0}, {"test": "testSyntheticQuickLogDark", "mode": "dark", "seconds": 0,
                         "site": "TodayLayoutEvidence.swift:100", "sha": "aaaaaaa", "run": 9, "event": "pull_request"})
        self.assertEqual(flakes.line(rows + rows[:1], 3, "2026-12-19"), (
            "First-attempt XCTest failures, 24 h: 3 in 3 ci-ios shard jobs, 17 test-min. Costliest: "
            "`TodayLayoutEvidence.swift:100` testSyntheticQuickLogDark ×2, 14 min; `unknown site` testSyntheticQuickLogDarkAX"
            " ×1, 3 min.\n\n<!-- factory-flakes:v1:2026-12-19 -->"))


class QaAgeTests(unittest.TestCase):
    def test_one_daily_line_with_last_passing_tour_and_oldest_areas(self):
        now = datetime(2026, 12, 19, 1, tzinfo=timezone.utc)
        runs = [{"id": 2, "run_attempt": 1, "updated_at": "2026-12-19T00:40:00Z"},
                {"id": 1, "run_attempt": 1, "updated_at": "2026-12-18T00:50:00Z"}]
        jobs = {2: [{"name": "qa-tour", "conclusion": "cancelled"}], 1: [{"name": "qa-tour", "conclusion": "success"}]}
        # Coordinator 2026-12-19: app-switcher privacy counts only when both light privacy steps passed.
        def step(id, status="passed", mode="light"):
            return {"id": id, "mode": mode, "status": status}
        manifests = {2: [step("privacy-today"), step("privacy-bottle", "notCovered")],
                     1: [step("privacy-today"), step("privacy-bottle")]}
        posts, comments = [], []
        def api(path, **_):
            if "/workflows/ci.yml/runs?" in path:
                return {"workflow_runs": runs}
            run = int(path.split("/runs/")[1].split("/")[0])
            if path.endswith("/artifacts?per_page=100"):
                return {"artifacts": [{"name": "qa-tour-shipped", "expired": False, "run": run},
                                      {"name": "qa-tour-shipped-manifest", "expired": False, "run": run}]}
            return {"jobs": jobs[run]}
        class Bundle:
            def __init__(self, artifact):
                self.steps = manifests[artifact["run"]]
            def __enter__(self):
                return self
            def __exit__(self, *_):
                return False
            def read(self, name):
                return json.dumps({"steps": self.steps})
        seen = {"Growth": ("2026-12-17", 7), "Notes": ("2026-12-18", 8)}
        with patch.object(a, "api", api), patch.object(a, "bot_comments", lambda *_: comments), \
                patch.object(a, "post", lambda repo, n, text: posts.append((n, text))), patch.object(a, "drain", lambda: None):
            self.assertEqual(a.qa_age(REPO, now, lambda *_: seen, Bundle), "posted")
            comments.append({"body": posts[0][1]})
            self.assertEqual(a.qa_age(REPO, now, lambda *_: seen, Bundle), "ok")  # Once a UTC day.
        [(n, text)] = posts
        listed = len(json.loads(Path(".github/agent-qa/areas.json").read_text())["areas"])
        self.assertEqual(n, 84)
        paused = json.loads(Path(".github/factory/qa-tour.json").read_text())["paused"]
        self.assertTrue(text.startswith(
            f"QA evidence: last passing QA tour 2026-12-18T00:50Z (run 1). Tour modes {'/'.join(paused['modes'])} paused: "
            f"{paused['why']} (#{paused['until']}). App switcher privacy (tour steps) last passed 2026-12-18T00:50Z (run 1)."
            f" Agent QA covered 2 of {listed} areas in 14 days; oldest: "), text)
        manifests[1] = [step("privacy-today"), step("privacy-bottle", mode="dark")]
        with patch.object(a, "api", api):
            self.assertEqual(a.switcher("r", runs, Bundle), "not in the last 2 nightly runs")
        self.assertNotIn("Growth (2026-12-17), ", text.split("oldest: ")[1][:20])  # Never covered come first.
        posts.clear()
        with patch.object(a, "api", api), patch.object(a, "bot_comments", lambda *_: []), \
                patch.object(a, "post", lambda repo, n, text: posts.append((n, text))), \
                patch.object(a, "drain", lambda: {"since": "2026-12-20"}):
            a.qa_age(REPO, now, lambda *_: seen, Bundle)
        self.assertTrue(posts[0][1].startswith("QA paused (owner drain since 2026-12-20). QA evidence:"), posts)
        self.assertTrue(text.endswith("<!-- factory-qa-age:v1:2026-12-19 -->"))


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

    def test_manual_restart_and_slow_recovery_fail_the_gate(self):
        self.wake("schedule", 0)
        self.wake("issue_comment", 1)
        self.wake("workflow_dispatch", 2)
        log = a.drill_log(REPO)
        self.assertEqual(a.verdict(NOW, {}, log, 0)[2], f"drill:{a.week(NOW)}")
        self.comments.pop()
        self.assertEqual(a.verdict(NOW + timedelta(hours=25, minutes=1, seconds=1), {}, a.drill_log(REPO), 0)[0], "FAIL")
        self.assertEqual(a.verdict(NOW + timedelta(hours=25, minutes=1), {}, a.drill_log(REPO), 0)[0], "PENDING")

    def test_bot_dispatched_wake_recovers_automatically_and_sweeps(self):
        # #213: review and planner-retry runs wake the controller with the Actions token.
        bot = {"sender": {"id": a.BOT_ID}}
        self.wake("schedule", 0)
        self.wake("issue_comment", 1)
        self.when = (NOW + timedelta(minutes=9)).strftime("%Y-%m-%dT%H:%M:%SZ")
        self.assertTrue(a.wake(REPO, "workflow_dispatch", "3", NOW + timedelta(minutes=9), bot))
        log = a.drill_log(REPO)
        self.assertEqual(log[a.week(NOW)]["recovered"][2], "bot_dispatch")
        self.assertIsNone(a.verdict(NOW, {}, log, 0)[2])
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
                                   ("issue_comment", beat | {"issue": {"number": a.INBOX}}),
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


class GateTests(unittest.TestCase):
    def runs(self, leads, start=NOW):
        out = {}
        for i, lead in enumerate(leads, 1):
            created = start - timedelta(days=i)
            out[created.date().isoformat()] = (10 + i, created, created + lead if lead else None, 20 + i if lead else None)
        return out

    def log(self, gap=900, event="schedule"):
        return {"2026-W51": {"skipped": (NOW, "1", "issue_comment", "u"), "recovered": (NOW, str(gap), event, "u")}}

    def test_pass_requires_three_consecutive_fast_canaries_drill_and_zero_interventions(self):
        fast = [timedelta(minutes=40)] * 3
        self.assertEqual(a.verdict(NOW, self.runs(fast), self.log(), 0)[0], "PASS")
        self.assertEqual(a.verdict(NOW, self.runs([timedelta(hours=2)] * 3), self.log(1800), 0)[0], "PASS")
        for runs, log, count in ((self.runs(fast[:2]), self.log(), 0), (self.runs(fast), {}, 0),
                                 (self.runs(fast), self.log(), None), (self.runs(fast), self.log(), 1)):
            with self.subTest(count=count, days=len(runs), drill=bool(log)):
                self.assertEqual(a.verdict(NOW, runs, log, count)[0], "PENDING")
        gap = self.runs(fast)
        gap.pop(min(gap))
        gap[(NOW - timedelta(days=5)).date().isoformat()] = (99, NOW - timedelta(days=5), NOW - timedelta(days=5), 98)
        self.assertEqual(a.verdict(NOW, gap, self.log(), 0)[0], "PENDING")

    def test_weekly_mode_counts_canaries_up_to_seven_days_apart_and_never_fails_a_skipped_day(self):
        def runs(*ages):
            out = {}
            for i, age in enumerate(ages, 1):
                created = NOW - timedelta(days=age)
                out[created.date().isoformat()] = (10 + i, created, created + timedelta(minutes=40), 20 + i)
            return out
        self.assertEqual(a.verdict(NOW, runs(2, 9, 16), self.log(), 0, weekly=True)[0], "PASS")
        self.assertEqual(a.verdict(NOW, runs(2, 9, 10), self.log(), 0, weekly=True)[0], "PASS")  # daily → weekly
        self.assertEqual(a.verdict(NOW, runs(2, 9, 16), self.log(), 0)[0], "PENDING")
        self.assertEqual(a.verdict(NOW, runs(2, 10, 17), self.log(), 0, weekly=True)[0], "PENDING")

    def test_latest_slow_or_unmerged_canary_fails_once_resolved(self):
        slow = self.runs([timedelta(hours=2, seconds=1)] + [timedelta(minutes=5)] * 2)
        self.assertEqual(a.verdict(NOW, slow, self.log(), 0)[:3:2], ("FAIL", "canary:11"))
        today = {DAY: (30, NOW - timedelta(minutes=90), None, None)}
        self.assertNotEqual(a.verdict(NOW, today, self.log(), 0)[0], "FAIL")
        self.assertEqual(a.verdict(NOW + timedelta(minutes=31), today, self.log(), 0)[2], "canary:30")
        self.assertEqual(a.verdict(NOW, self.runs([timedelta(minutes=5)] * 3), self.log(25 * 3600 + 1), 0)[0], "FAIL")


class InterventionTests(unittest.TestCase):
    def test_counts_owner_actions_but_not_decisions_answers_or_bots(self):
        recent, old = "2026-12-16T09:00:00Z", "2026-12-13T11:59:00Z"
        owner, bot = {"login": "Lead"}, {"login": "github-actions[bot]"}
        timelines = {
            5: [{"event": "labeled", "actor": owner, "created_at": recent},
                {"event": "assigned", "actor": owner, "created_at": recent},
                {"event": "commented", "actor": owner, "user": owner, "body": "please retry", "created_at": recent},
                {"event": "labeled", "actor": owner, "created_at": old},
                {"event": "labeled", "actor": bot, "created_at": recent},
                {"event": "closed", "actor": owner, "created_at": recent}],
            79: [{"event": "commented", "actor": owner, "user": owner, "body": "A", "created_at": recent}],
            # Owner 2026-12-22: the ask lives on the idea; a reply after the card is an answer, one before it is not.
            6: [{"event": "commented", "actor": owner, "user": owner, "body": "drop this?", "created_at": "2026-12-16T07:00:00Z"},
                {"event": "commented", "actor": {"id": a.BOT_ID}, "created_at": "2026-12-16T08:00:00Z",
                 "body": "@lead Which?\n\n<!-- factory-decision:v3:1 -->"},
                {"event": "commented", "actor": owner, "user": owner, "body": "B", "created_at": recent}],
            147: [{"event": "commented", "actor": owner, "user": owner, "created_at": recent,
                   "body": a.HEARTBEAT + "\nHeartbeat 2026-12-16T09:00:00Z"}],
        }

        def api(path, **_):
            if "/timeline" in path:
                return timelines[int(path.split("/issues/")[1].split("/")[0])]
            return ([{"number": 5}, {"number": 6}, {"number": 79}, {"number": 147}] if "/issues?" in path
                    else [{"user": owner, "created_at": recent}])

        with patch.dict(os.environ, FACTORY_OWNER_LOGIN="lead"), patch.object(a, "api", api), \
                patch.object(a, "recent_human_dispatches", return_value=1), \
                patch.object(a, "controller_assigned", return_value=False):
            self.assertEqual(a.interventions(REPO, NOW), (6, 0))
            with patch.object(a, "recent_human_dispatches", return_value=None):
                self.assertIsNone(a.interventions(REPO, NOW))
            with patch.object(a, "api", side_effect=RuntimeError):
                self.assertIsNone(a.interventions(REPO, NOW))


class AutomatedWriteTests(unittest.TestCase):
    def test_excludes_only_proven_controller_writes(self):
        # Retro 2026-12-19: 72 h before had 393 owner events; controller nudges and Copilot's own PR assignments
        # among them. #442: PR 09:51:51Z, assigned Copilot + owner 09:51:52Z, copilot_work_started (app) 09:52:27Z.
        sha, url = "a" * 40, f"https://github.com/{REPO}/pull/7#issuecomment-55"
        owner = {"login": "Lead"}
        def note(body, at="2026-12-16T09:00:00Z", edited=None):
            return {"event": "commented", "actor": owner, "user": owner, "body": body, "created_at": at,
                    "updated_at": edited or at}
        nudge = (f"@copilot Repair the failed required checks on PR #7 at {sha}.\n\nFailed: ci-ios-test.\n"
                 f"- ci-ios-test QuickLogUITests/X.swift:3: XCTAssertTrue failed\n\n<!-- factory-watchdog:nudge:v1:{sha} -->")
        conflict = (f"@copilot `main` moved to {sha} and PR #7 now conflicts at {sha}. Merge `main` into this branch, "
                    f"resolve the conflicts keeping both sides' behavior, and push.\n\n<!-- factory-watchdog:conflict:v1:{sha}:{sha} -->")
        fix = f"@copilot Fix the must-fix items in the factory review: {url}\n\n<!-- factory-review-fix:v1:{sha} -->"
        ask = note("@copilot Fix ci-core.", "2026-12-16T08:00:00Z")
        retry = note(f"@copilot Fix ci-core.\n\n<!-- factory-copilot-retry:v1:{sha} -->")
        pr = {"number": 7, "pull_request": {}, "created_at": "2026-12-16T09:51:51Z"}
        rows = [note(nudge), note(conflict), note(fix), ask, retry,
                note(nudge, edited="2026-12-16T09:05:00Z"),  # Edited: no longer the controller's text.
                note(nudge.replace("@copilot Repair", "@copilot Please repair")),
                {"event": "assigned", "actor": owner, "created_at": "2026-12-16T09:51:52Z"},
                {"event": "assigned", "actor": owner, "created_at": "2026-12-16T10:30:00Z"},  # Later: manual.
                {"event": "copilot_work_started", "actor": owner, "created_at": "2026-12-16T09:52:27Z",
                 "performed_via_github_app": {"id": a.COPILOT_APP}},
                {"event": "labeled", "actor": owner, "created_at": "2026-12-16T09:00:00Z",
                 "performed_via_github_app": {"id": 99}}]
        def api(path, **_):
            return rows if "/timeline" in path else [pr] if "/issues?" in path else []
        with patch.dict(os.environ, FACTORY_OWNER_LOGIN="lead"), patch.object(a, "api", api), \
                patch.object(a, "recent_human_dispatches", return_value=0):
            self.assertEqual([a.automated(pr, r, rows) for r in rows if r["event"] != "copilot_work_started"],
                             [True, True, True, False, True, False, False, True, False, True])
            # Same assignment on an issue (controller assign job leaves no receipt): counted.
            self.assertFalse(a.automated({"number": 8, "created_at": pr["created_at"]}, rows[7], rows))
            self.assertEqual(a.interventions(REPO, NOW), (4, 6))
        _, rows_out, _ = a.verdict(NOW, {}, {}, 4, excluded=6)
        self.assertEqual(rows_out[-1], ("Owner interventions (72 h)", "4", "6 controller writes excluded (proven)"))


class ControllerAssignedTests(unittest.TestCase):
    def test_issue_assignment_counts_as_controller_only_with_its_logged_receipt(self):
        # Coordinator 2026-12-19: the assign job prints `Assigned #N`; no write, no new scope.
        step = next(st for st in load_workflow(WORKFLOWS / "factory-controller.yml")["jobs"]["assign"]["steps"]
                    if st.get("name") == "Assign one issue or request one major review")
        self.assertIn('raise ValueError("assignment not confirmed")\nif resource == "assignees":\n    # Receipt for the '
                      '#84 counter (coordinator 2026-12-19): log only, no write, no new scope.\n    print(f"Assigned #{n}")',
                      step["run"])
        when = datetime(2026, 12, 19, 9, 51, 52, tzinfo=timezone.utc)
        run = {"id": 9, "run_attempt": 1, "path": a.CONTROLLER, "head_branch": "main"}
        job = {"id": 3, "name": "assign", "conclusion": "success", "started_at": "2026-12-19T09:51:40Z",
               "completed_at": "2026-12-19T09:52:00Z"}
        log = "2026-12-19T09:51:52.2010000Z Assigned #441\n"
        def check(n=441, jobs=(job,), runs=(run,), text=log):
            def api(path, **_):
                if "/workflows/factory-controller.yml/runs?created=" in path:
                    self.assertIn("2026-12-19T09%3A31%3A52Z..2026-12-19T09%3A51%3A52Z", path)
                    return {"workflow_runs": list(runs)}
                return {"jobs": list(jobs)}
            with patch.object(a, "api", api), patch.object(a, "read", lambda *_: text):
                return a.controller_assigned(REPO, n, when, {})
        self.assertTrue(check())
        self.assertFalse(check(n=44))
        self.assertFalse(check(text="2026-12-19T09:51:52.2Z Assigned #4410\n"))
        self.assertFalse(check(jobs=[job | {"conclusion": "failure"}]))
        self.assertFalse(check(jobs=[job | {"completed_at": "2026-12-19T09:51:50Z"}]))
        self.assertFalse(check(runs=[run | {"head_branch": "infra/x"}]))
        self.assertFalse(check(jobs=[job | {"name": "repair"}]))


class DailyTests(unittest.TestCase):
    def test_any_wake_opens_canary_but_reports_once_a_day_unless_sweep(self):
        posted = [note(f"x\n\n<!-- factory-autonomy:v1:{DAY} -->")]
        for sweep, comments, reports in (("false", [], 1), ("false", posted, 0), ("true", posted, 1)):
            with self.subTest(sweep=sweep, posted=bool(comments)), \
                    patch.dict(os.environ, GH_REPO=REPO, EVENT="issue_comment", SWEEP=sweep), \
                    patch.object(a, "datetime", wraps=a.datetime) as clock, \
                    patch.object(a, "open_canary") as opened, patch.object(a, "bot_comments", return_value=comments), \
                    patch.object(a, "open_ios_canary"), patch.object(a, "ios_row"), \
                    patch.object(a, "interventions", return_value=0), patch.object(a, "report", return_value="PENDING") as report:
                clock.now.return_value = NOW
                a.main(["daily"])
                opened.assert_called_once()
                self.assertEqual(report.call_count, reports)
