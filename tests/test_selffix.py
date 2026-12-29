from datetime import datetime, timezone
import io
import os
import unittest
from unittest.mock import patch

from scripts.factory import admission, canary as c, planner_followup as followup, planner_recovery as recovery, selffix as s
from scripts.factory.planner import admitted_issue
from scripts.factory.watchdog import GitHubOperationError

REPO, ROOT = "example/factory", "repos/example/factory"
SHA_A, SHA_B = "a" * 40, "b" * 40
APP = {"id": c.APP_ID, "login": c.APP_LOGIN, "type": "Bot"}
BOT = {"id": 41898282, "login": "github-actions[bot]"}
NOW = datetime(2026, 12, 23, 12, tzinfo=timezone.utc)
TRACE = """2026-12-23T08:09:54.1Z Traceback (most recent call last):
2026-12-23T08:09:54.1Z   File "<frozen runpy>", line 198, in _run_module_as_main
2026-12-23T08:09:54.1Z   File "/home/runner/work/changelog/changelog/scripts/factory/retro.py", line 206, in <module>
2026-12-23T08:09:54.1Z     report(os.environ["GH_REPO"], datetime.now(timezone.utc))
2026-12-23T08:09:54.1Z   File "/home/runner/work/changelog/changelog/scripts/factory/retro.py", line 120, in report
2026-12-23T08:09:54.1Z     total = rows["merged"]
2026-12-23T08:09:54.1Z             ~~~~^^^^^^^^^^
2026-12-23T08:09:54.1Z   File "/usr/lib/python3.12/json/__init__.py", line 9, in loads
2026-12-23T08:09:54.1Z KeyError: 'merged'
2026-12-23T08:09:54.4Z ##[error]Process completed with exit code 1.
"""


def idea(kind="script", state="open", reason=None, closed=None, **change):
    if kind == "script":
        fields = ("script", "scripts/factory/retro.py", "report", "KeyError", 9, SHA_A, ["report"])
    else:
        fields = ("test", "QuickLogUITests/CaregiverScreens.swift", "CaregiverScreens.testPracticeLight", "192", 9,
                  SHA_A, [598, 602])
    issue = {"number": 40, "state": state, "state_reason": reason, "closed_at": closed, "user": APP,
             "labels": [{"name": c.FIX_LABEL}], "title": c.fix_title(*fields[:4]), "body": c.fix_body(*fields)}
    return issue | change


class ShapeTests(unittest.TestCase):
    def test_crash_names_the_innermost_factory_frame_and_its_exception(self):
        self.assertEqual(s.crash(TRACE), ("scripts/factory/retro.py", "report", "KeyError"))
        chained = TRACE + TRACE.replace("KeyError: 'merged'", "json.decoder.JSONDecodeError: Expecting value")
        self.assertEqual(s.crash(chained), ("scripts/factory/retro.py", "report", "JSONDecodeError"))
        self.assertIsNone(s.crash("Factory report unavailable\n##[error]Process completed with exit code 1."))

    def test_only_the_exact_app_idea_qualifies_and_its_run_is_reread_before_assignment(self):
        for kind in ("script", "test"):
            self.assertEqual(c.self_fix(idea(kind))[0], kind)
            self.assertTrue(admitted_issue(c.APP_LOGIN, idea(kind), frozenset({"owner"})))
        body = idea()["body"]
        for spoof in ({"user": {"id": 1, "login": "x", "type": "User"}}, {"labels": []}, {"pull_request": {}},
                      {"body": body + "\nextra"}, {"body": body.replace("`report`", "`flakes`", 1)},
                      {"body": body.replace("retro.py", "../retro.py")}, {"title": "Fix factory crash"}):
            with self.subTest(spoof=spoof):
                self.assertIsNone(c.self_fix(idea(**spoof)))
                self.assertFalse(admitted_issue(c.APP_LOGIN, idea(**spoof), frozenset({"owner"})))
        run = {"path": s.CONTROLLER, "head_sha": SHA_A, "conclusion": "failure"}
        self.assertTrue(admitted_issue(c.APP_LOGIN, idea(), frozenset(), lambda _: run))
        for later in ({"conclusion": "success"}, {"head_sha": SHA_B}, {"path": s.CI}):
            self.assertFalse(admitted_issue(c.APP_LOGIN, idea(), frozenset(), lambda _, later=later: run | later))

    def test_planner_rereads_the_cited_run_before_a_retry_and_before_it_gets_the_text(self):
        writes, run = [], {"path": s.CONTROLLER, "head_sha": SHA_A, "conclusion": "failure"}
        with patch.dict(os.environ, GITHUB_REPOSITORY=REPO, ISSUE_NUMBER="40", FACTORY_ALLOWED_AUTHORS='["owner"]'):
            recovery.retry(REPO, idea(), [], "missing_plan", lambda path, method, body: writes.append(body))
            event = {"inputs": writes[-1]["inputs"], "sender": {"id": BOT["id"]}}
            for conclusion, admitted in (("failure", True), ("success", False)):
                found = {f"{ROOT}/issues/40": idea(), f"{ROOT}/actions/runs/9": run | {"conclusion": conclusion}}
                out = io.StringIO()
                with self.subTest(conclusion=conclusion), patch.object(followup, "event_payload", return_value=event), \
                        patch.object(followup, "api", side_effect=found.__getitem__), patch.object(followup, "output") as told:
                    if admitted:
                        followup.check_retry()
                    else:
                        self.assertRaises(ValueError, followup.check_retry)
                    self.assertEqual(told.called, admitted)
                    self.assertEqual(c.planner_output(idea(), out, lambda n: found[f"{ROOT}/actions/runs/{n}"]), 0 if admitted else 1)
                    self.assertEqual(idea()["title"] in out.getvalue(), admitted)


class SweepTests(unittest.TestCase):
    def setUp(self):
        self.runs, self.ideas, self.prs, self.writes, self.notes = [], [], [], [], []
        self.halt = self.red_main = False
        self.logs, self.checks, self.files, self.comments = {}, {}, {}, {}

    def api(self, path, paginate=False):
        if "factory%3Ahalt" in path:
            return [{"number": 1}] if self.halt else []
        if "factory%3Aunblocker" in path:
            return [{"number": 2}] if self.red_main else []
        if "factory%3Aself-fix" in path:
            self.assertIn("state=all", path)
            return self.ideas
        if "/workflows/factory-controller.yml/runs?" in path:
            self.assertIn("branch=main&status=failure&created=%3E%3D2026-12-23T06:00:00Z", path)
            return {"workflow_runs": [{"id": i, "path": s.CONTROLLER, "head_branch": "main", "event": "schedule",
                                       "created_at": when, "head_sha": SHA_A} for i, when in self.runs]}
        if "/jobs?" in path:
            run = int(path.split("/runs/")[1].split("/")[0])
            return {"jobs": [{"id": run * 10, "name": "report", "conclusion": "failure",
                              "steps": [{"name": "Run python3 -m scripts.factory.retro", "conclusion": "failure"}]}]}
        if path.startswith(f"{ROOT}/pulls?state=open"):
            return self.prs
        if "/check-runs?" in path:
            return {"check_runs": self.checks.get(path.split("/commits/")[1].split("/")[0], [])}
        if path.endswith("/annotations?per_page=50"):
            n = int(path.split("/check-runs/")[1].split("/")[0])
            return [{"annotation_level": "failure", "path": "QuickLogUITests/CaregiverScreens.swift", "start_line": 192,
                     "title": "CaregiverScreens.testPracticeLight"}] if n < 1000 else []
        if "/files?" in path:
            return [{"filename": f} for f in self.files.get(int(path.split("/pulls/")[1].split("/")[0]), [])]
        if "/comments?" in path:
            return self.comments.get(int(path.split("/issues/")[1].split("/")[0]), [])
        if path.startswith(f"{ROOT}/labels?"):
            return [{"name": c.FIX_LABEL}]
        raise AssertionError(path)

    def text(self, path):
        job = int(path.split("/jobs/")[1].split("/")[0])
        if job not in self.logs:
            raise GitHubOperationError("HTTP 404")
        return self.logs[job]

    def write(self, method, path, payload):
        self.writes.append((method, path, payload))
        return payload | {"number": 41, "user": APP, "labels": [{"name": n} for n in payload.get("labels", [])]}

    def sweep(self):
        return s.sweep(REPO, NOW, self.api, self.text, self.write)

    def crashing(self, *times, log=TRACE):
        self.runs = [(i, when) for i, when in enumerate(times, 1)]
        self.logs = {i * 10: log for i, _ in self.runs}

    def test_three_crashing_runs_file_one_verified_idea_and_nothing_else_does(self):
        self.crashing("2026-12-23T07:00:00Z", "2026-12-23T07:30:00Z", "2026-12-23T08:00:00Z")
        self.assertEqual(self.sweep(), 41)
        (method, path, issue), = self.writes
        self.assertEqual((method, path), ("POST", f"{ROOT}/issues"))
        self.assertEqual(c.self_fix(self.write(method, path, issue)), ("script", "scripts/factory/retro.py", "report"))
        self.assertIn("Newest: run 3 at", issue["body"])
        self.assertIn("Change only `scripts/factory/retro.py`, `tests/test_retro.py`.", issue["body"])
        for change in (dict(times=("2026-12-23T07:00:00Z", "2026-12-23T08:00:00Z")),
                       dict(log=TRACE.replace("KeyError", "RuntimeError")),  # Deliberate refusal: data, not code.
                       dict(log=TRACE.replace("GitHubOperationError", "x").replace("KeyError", "GitHubOperationError")),
                       dict(log=TRACE.replace("retro.py", "admission.py")),  # Off-limits for the pilot.
                       dict(halt=True), dict(ideas=[idea()]), dict(ideas=[idea(state="closed", reason="not_planned")])):
            with self.subTest(change=change):
                self.setUp()
                self.crashing(*change.get("times", ("2026-12-23T07:00:00Z", "2026-12-23T07:30:00Z",
                                                    "2026-12-23T08:00:00Z")), log=change.get("log", TRACE))
                self.halt, self.ideas = change.get("halt", False), change.get("ideas", [])
                self.assertIsNone(self.sweep())
                self.assertEqual(self.writes, [])

    def test_pause_files_nothing_and_ends_by_itself(self):
        at = lambda *day: datetime(*day, tzinfo=timezone.utc)
        hits = [("2026-12-23T07:00:00Z", run, SHA_A, "report") for run in (1, 2, 3)]
        for now, filed in ((at(2026, 12, 26, 23, 59), 41), (at(2026, 12, 27), None), (at(2027, 1, 9, 23, 59), None),
                           (at(2027, 1, 10), 41)):
            with self.subTest(now=now), patch.object(s, "crashes", return_value={
                    ("script", "scripts/factory/retro.py", "report", "KeyError"): hits}):
                self.setUp()
                self.assertEqual(s.sweep(REPO, now, self.api, self.text, self.write), filed)
                self.assertEqual(bool(self.writes), bool(filed))

    def test_recurrence_after_a_completed_fix_parks_that_idea_once_and_never_refiles(self):
        done = idea(state="closed", reason="completed", closed="2026-12-23T07:15:00Z")
        self.ideas = [done]
        self.crashing("2026-12-23T07:00:00Z", "2026-12-23T07:30:00Z", "2026-12-23T08:00:00Z")
        self.assertIsNone(self.sweep())  # Two runs after the merge: not yet a recurrence, and no new idea.
        self.assertEqual(self.writes, [])
        self.crashing("2026-12-23T07:30:00Z", "2026-12-23T08:00:00Z", "2026-12-23T08:30:00Z")
        self.assertIsNone(self.sweep())
        self.assertEqual([(m, p) for m, p, _ in self.writes], [
            ("PATCH", f"{ROOT}/issues/40"), ("POST", f"{ROOT}/issues/40/labels"), ("POST", f"{ROOT}/issues/40/comments")])
        self.assertEqual(self.writes[1][2], {"labels": ["factory:parked"]})
        self.assertIn("Parked for manual review; the factory won't file it again.", self.writes[2][2]["body"])
        self.comments[40] = [{"user": APP, "body": self.writes[2][2]["body"]}]
        self.writes.clear()
        self.assertIsNone(self.sweep())
        self.assertEqual(self.writes, [])

    def pr(self, n, head):
        self.prs.append({"number": n, "head": {"sha": head, "repo": {"full_name": REPO}}})
        self.checks[head] = [{"id": n, "name": "ci-ios-screens", "conclusion": "failure", "app": {"id": 15368},
                              "head_sha": head, "completed_at": f"2026-12-23T0{n % 10}:00:00Z",
                              "details_url": f"https://github.com/{REPO}/actions/runs/{n}0/job/{n}"}]

    def test_one_assertion_red_on_unrelated_prs_after_exhausted_diagnosis_files_a_test_idea(self):
        self.pr(598, SHA_A)
        self.pr(602, SHA_B)
        self.comments[602] = [{"user": BOT, "body": f"No fix.\n\n<!-- factory-diagnose-failed:v1:{SHA_B} -->"}]
        self.assertEqual(self.sweep(), 41)
        issue = self.write(*self.writes[-1])
        self.assertEqual(c.self_fix(issue), ("test", "QuickLogUITests/CaregiverScreens.swift",
                                             "CaregiverScreens.testPracticeLight"))
        self.assertIn("failed on #598 and #602 at their current heads", issue["body"])
        self.assertIn("Change only `QuickLogUITests/`.", issue["body"])
        for change in ({"files": {598: ["QuickLogUITests/CaregiverScreens.swift"]}},  # A PR that changed the test.
                       {"comments": {602: [{"user": BOT, "body": f"<!-- factory-diagnose-failed:v1:{SHA_A} -->"}]}},
                       {"red_main": True}):
            with self.subTest(change=change):
                self.setUp()
                self.pr(598, SHA_A)
                self.pr(602, SHA_B)
                self.comments = change.get("comments", {602: [
                    {"user": BOT, "body": f"<!-- factory-diagnose-failed:v1:{SHA_B} -->"}]})
                self.files, self.red_main = change.get("files", {}), change.get("red_main", False)
                self.assertIsNone(self.sweep())
                self.assertEqual(self.writes, [])


class ScopeTests(unittest.TestCase):
    head, base = "a" * 40, "b" * 40

    def test_admission_holds_a_self_fix_pr_outside_its_files_with_one_note_per_head(self):
        p = dict(number=7, state="open", draft=False, labels=[], assignees=[], body="Fix.\n\nFixes #40",
                 head=dict(sha=self.head, ref="copilot/fix", repo={"full_name": REPO}),
                 base=dict(sha=self.base, ref="main"), user=dict(id=1, type="User", login="maintainer"))
        files, comments, notes = [], [], []

        def api(path, **_):
            return {"pulls/7": p, "issues/40": idea()}.get(path) or (
                files if path.startswith("pulls/7/files") else comments if path.startswith("issues/7/comments")
                else {"number": 5, "state": "open", "labels": [], "user": {"id": 1}, "body": ""}
                if path.startswith("issues/") and "/" not in path[7:] else [])

        def write(path, method, body):
            notes.append(body["body"])
            comments.append({"user": BOT, "body": body["body"]})
        admission.repo, admission.allowed = REPO, ["maintainer"]
        q = dict(id="PR", headRefOid=self.head, isMergeQueueEnabled=True, mergeQueueEntry=None, autoMergeRequest=None,
                 timelineItems={"nodes": []})
        hold = f"self_fix_scope:{self.head}:{self.base}"
        with patch.dict(os.environ, FACTORY_APP_ID="123"), patch.multiple(
                admission, queue=lambda _: q, api=api, check_runs=lambda _: [], issue_write=write,
                required=lambda _: [{"state": "SUCCESS", "name": "ci-core"}], local_idea=lambda _: False,
                queue_rules=lambda: [{"context": "ci-core"}], review_gate=lambda *_: None,
                closing_mismatch=lambda *_: False, batch_gap=lambda *_: [], removal_gate=lambda *_: "hold-for-test"):
            for changed, reason in (([("scripts/factory/retro.py", None), ("tests/test_retro.py", None)], None),
                                    ([("scripts/factory/retro.py", None), ("scripts/factory/admission.py", None)], hold),
                                    ([("scripts/factory/retro.py", "scripts/factory/review.py")], hold),
                                    ([(".github/workflows/factory-controller.yml", None)], hold)):
                with self.subTest(changed=changed):
                    files[:] = [{"filename": f, "previous_filename": old} for f, old in changed]
                    self.assertEqual(s.scope(api, p), reason and "self_fix_scope")
                    self.assertEqual(admission.reconcile(7), reason or "hold-for-test")
                    if reason:
                        self.assertEqual(admission.public_reason(p, reason), reason)
            self.assertEqual(len(notes), 1)
            self.assertIn("Held at `aaaaaaa`: this self-fix changes files outside its idea's list.", notes[0])
            p["body"] = "Fix.\n\nFixes #5"  # Not a self-fix idea: no scope rule.
            self.assertIsNone(s.scope(api, p))


if __name__ == "__main__":
    unittest.main()
