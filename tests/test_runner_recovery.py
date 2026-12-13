import copy
import json
import re
import unittest
from datetime import datetime, timedelta, timezone
from unittest.mock import patch

from scripts.factory import runner_recovery as runner
from scripts.factory import watchdog as wd


NOW = datetime(2026, 12, 13, tzinfo=timezone.utc)
REPO = "example/factory"
ALLOWED = {"maintainer"}
DEVICE = "No available iPhone simulator found after 3 attempts. Installed simulator runtimes:"
LOST = "The hosted runner: GitHub Actions 38 lost communication with the server."


class Fixture:
    def __init__(self):
        self.pulls, self.runs, self.comments, self.reports = {}, {}, {}, []
        self.writes, self.logs, self.attempts = [], {}, {}
        self.on_reservation = lambda: None
        self.reads = []

    def add(self, pr, at=NOW, *, outcome="failure", log=DEVICE, same_head=False):
        run_id = len(self.runs) + 1
        head = self.pulls[pr]["head"]["sha"] if same_head else f"{run_id:040x}"
        branch = f"fix/{pr}"
        self.pulls[pr] = {
            "number": pr, "state": "open", "base": {"ref": "main"}, "labels": [],
            "head": {"sha": head, "ref": branch, "repo": {"full_name": REPO}},
            "user": {"id": 900, "login": "maintainer"},
        }
        self.comments.setdefault(pr, [])
        self.runs[run_id] = {
            "id": run_id, "path": runner.WORKFLOW, "event": "pull_request",
            "created_at": runner.iso(at), "updated_at": runner.iso(at), "run_attempt": 1,
            "head_repository": {"full_name": REPO}, "pull_requests": [{"number": pr}],
            "head_branch": branch, "head_sha": head, "status": "completed", "conclusion": outcome,
        }
        self.logs[run_id] = log
        return run_id

    def api(self, path, **kwargs):
        route = path.removeprefix(f"repos/{REPO}/")
        self.reads.append(route)
        if route.startswith("issues?"):
            return self.reports
        if route.startswith("pulls?"):
            return [copy.deepcopy(p) for p in self.pulls.values() if p["state"] == "open"]
        if match := re.fullmatch(r"pulls/(\d+)", route):
            return copy.deepcopy(self.pulls[int(match[1])])
        if match := re.search(r"/runs\?head_sha=([0-9a-f]{40})&", route):
            return {"workflow_runs": [r for r in reversed(self.runs.values()) if r["head_sha"] == match[1]][:1]}
        if route.startswith("actions/workflows/ci-ios.yml/runs?"):
            return {"workflow_runs": list(reversed(self.runs.values()))}
        if route.startswith("contents/"):
            return {"sha": "a" * 40}
        if match := re.fullmatch(r"actions/runs/(\d+)/attempts/(\d+)/jobs\?per_page=100", route):
            run = self.attempts.get((int(match[1]), int(match[2])), self.runs[int(match[1])])
            return {"total_count": 1, "jobs": [{
                "id": run["id"], "name": "ci-ios", "run_id": run["id"], "head_sha": run["head_sha"],
                "status": run["status"], "conclusion": run["conclusion"], "completed_at": run["updated_at"],
                "steps": [{"name": "Build and test simulator", "conclusion": run["conclusion"]}],
            }]}
        if match := re.fullmatch(r"actions/runs/(\d+)", route):
            return self.runs[int(match[1])]
        if route.startswith("check-runs/"):
            return []
        if match := re.fullmatch(r"issues/(\d+)/comments\?per_page=100", route):
            return self.comments[int(match[1])]
        raise AssertionError(route)

    def write_json(self, path, method, data):
        match = re.fullmatch(f"repos/{REPO}/issues/" + r"(\d+)/comments", path)
        assert match and method == "POST"
        self.comments[int(match[1])].append({"body": data["body"], "user": {"id": wd.BOT_ID},
                                             "created_at": runner.iso(NOW), "updated_at": runner.iso(NOW)})
        self.on_reservation()

    def publish(self, found):
        entry = found[runner.KEY]
        state = {runner.KEY: {"fingerprint": entry["fingerprint"], "since": runner.iso(NOW)}}
        self.reports = [{"number": 99, "user": {"id": wd.BOT_ID}, "state": "open", "labels": [],
                         "body": wd.REPORT_MARKER + "\n" + wd.STATE_MARKER + json.dumps(state) + " -->"}]


class RecoveryTests(unittest.TestCase):
    def setUp(self):
        self.fake = Fixture()
        for obj, name, effect in ((wd, "api", self.fake.api), (wd, "write_json", self.fake.write_json),
                                  (runner, "job_log", lambda repo, job: self.fake.logs[job]),
                                  (wd, "write", self.fake.writes.append), (wd, "metric", lambda *args: None)):
            self.enterContext(patch.object(obj, name, side_effect=effect))

    def sweep(self, now=NOW):
        self.skipped = wd.Skipped()
        return runner.reconcile(REPO, ALLOWED, now, self.skipped)

    def test_only_specific_diagnostics_and_no_test_failure(self):
        for log, notes, conclusion, expected in [
                ('echo "' + DEVICE + '" >&2', [], "failure", None),
                ("2026-12-13T00:00:00.000Z " + DEVICE, [], "failure", "missing-device"),
                ("process stopped", [LOST], "failure", "runner-lost"),
                (LOST, [], "failure", None),
                ("compiling", [], "timed_out", "timeout"),
                ("Test Case 'sample' failed (0.01 seconds).", [], "timed_out", None),
                ("", [], "timed_out", None),
                (DEVICE + "\n** TEST FAILED **", [], "failure", None)]:
            with self.subTest(log=log):
                self.assertEqual(runner.signature(conclusion, log, notes), expected)

    def test_duplicate_head_and_changed_heads_do_not_reset_budget(self):
        self.fake.add(7)
        self.sweep()
        self.sweep()
        self.fake.add(7, same_head=True)
        self.sweep()
        self.fake.add(7)
        self.sweep()
        self.fake.add(7)
        self.sweep()
        self.assertEqual(self.fake.writes, [f"repos/{REPO}/actions/runs/{i}/rerun-failed-jobs" for i in (1, 3)])
        self.assertEqual(len(self.fake.comments[7]), 2)
        self.assertEqual(self.skipped.retries, {(7, "runner"): 0})
        self.assertEqual(self.skipped.reasons, {"7:runner_limit"})

    def test_rereads_before_both_mutations(self):
        for change in ("halt", "other label", "head"):
            with self.subTest(change=change):
                pr = len(self.fake.pulls) + 1
                self.fake.add(pr)
                pull = self.fake.pulls[pr]
                def change_item():
                    if change == "head":
                        pull["head"]["sha"] = "b" * 40
                    else:
                        pull["labels"] = [{"name": "factory:halt" if change == "halt" else "new"}]
                self.fake.on_reservation = change_item
                self.sweep()
                self.assertEqual(len(self.fake.comments[pr]), 1)
                self.assertFalse(self.fake.writes)

    def test_distinct_prs_window_and_durable_outage(self):
        self.fake.add(1, NOW - timedelta(minutes=80))
        self.fake.add(1, NOW - timedelta(minutes=70))
        self.fake.add(2, NOW - timedelta(minutes=50))
        self.fake.add(3, NOW - timedelta(minutes=40), outcome="timed_out", log="waiting")
        self.assertEqual(self.sweep(), ({}, False))
        self.fake.add(4, NOW - timedelta(minutes=30))
        self.assertFalse(runner.recovery_clear(REPO, ALLOWED, NOW))
        found, paused = self.sweep()
        self.assertTrue(paused)
        self.assertIn("missing-device", found[runner.KEY]["text"])
        self.fake.publish(found)
        later = NOW + timedelta(days=3)
        self.assertEqual(self.sweep(later), (found, True))
        self.fake.add(5, later, outcome="success")
        found, paused = self.sweep(later)
        self.assertFalse(paused)
        self.fake.publish(found)
        self.assertTrue(runner.recovery_clear(REPO, ALLOWED, later))
        self.assertEqual(self.sweep(later), (found, False))

    def test_separated_or_simultaneous_events(self):
        e = lambda delta, pr, reason: runner.Observation(NOW + timedelta(minutes=delta), pr, reason)
        events = [e(-70, 1, "timeout"), e(-40, 2, "timeout"), e(0, 3, "timeout")]
        self.assertIsNone(runner.transition(None, events, NOW))
        events += [e(0, 4, "timeout"), e(0, 5, "success")]
        health = runner.transition(None, events, NOW)
        self.assertEqual(health.status, "timeout")
        self.assertEqual(runner.transition(health, events, NOW), health)

    def test_delayed_first_sweep_reconstructs_outage_until_a_later_pass(self):
        for n in (1, 2, 3):
            self.fake.add(n, NOW + timedelta(minutes=5 * (n - 1)))
        for delay in (timedelta(minutes=75), timedelta(days=4), timedelta(days=40)):
            with self.subTest(delay=delay):
                self.assertFalse(runner.recovery_clear(REPO, ALLOWED, NOW + delay))
                found, paused = self.sweep(NOW + delay)
                self.assertTrue(paused)
                self.assertIn(runner.iso(NOW + timedelta(minutes=10)), found[runner.KEY]["text"])
        later = NOW + timedelta(days=41)
        self.fake.add(4, later, outcome="success")
        # A later verified pass covers the older cluster without reopening its logs.
        with patch.object(runner, "job_log", side_effect=AssertionError("obsolete log read")):
            self.assertTrue(runner.recovery_clear(REPO, ALLOWED, later))

    def test_running_rerun_does_not_hide_first_failed_attempt(self):
        for n in (1, 2, 3):
            self.fake.add(n)
            run = self.fake.runs[n]
            self.fake.attempts[n, 1] = run.copy()
            run.update(run_attempt=2, status="in_progress", conclusion=None)
        found, paused = self.sweep()
        self.assertTrue(paused)
        self.assertIn("missing-device", found[runner.KEY]["text"])
        self.assertFalse(self.fake.writes)

    def test_incomplete_inventory_never_opens_gate(self):
        with patch.object(wd, "api", side_effect=RuntimeError("unavailable")):
            self.assertFalse(runner.recovery_clear(REPO, ALLOWED, NOW))
        self.fake.add(1)
        self.fake.runs[1]["updated_at"] = "invalid"
        self.assertFalse(runner.recovery_clear(REPO, ALLOWED, NOW))

    def test_reserved_head_survives_lost_rerun_response(self):
        self.fake.add(7)
        with patch.object(wd, "write", side_effect=RuntimeError("unknown result")) as post:
            self.sweep()
            self.sweep()
        post.assert_called_once()
        self.assertEqual(len(self.fake.comments[7]), 1)

    def test_red_code_and_untrusted_workflow_do_not_rerun(self):
        self.fake.add(1, log="Test Case example failed")
        self.fake.add(2)
        original = self.fake.api
        head = self.fake.pulls[2]["head"]["sha"]
        def mismatch(path, **kwargs):
            if path.endswith(f"ci-ios.yml?ref={head}"):
                return {"sha": "b" * 40}
            return original(path, **kwargs)
        with patch.object(wd, "api", side_effect=mismatch):
            self.sweep()
        self.assertFalse(self.fake.writes)
        self.assertFalse(any(self.fake.comments.values()))

    def test_no_retry_for_closed_superseded_or_fork_run(self):
        older = NOW - timedelta(days=10)
        self.fake.add(1, older)
        self.fake.pulls[1]["state"] = "closed"
        self.fake.add(2, older)
        self.fake.add(2, older, same_head=True, outcome="success")
        self.fake.add(3, older)
        self.fake.runs[4]["head_repository"]["full_name"] = "other/fork"
        self.assertEqual(self.sweep(), ({}, False))
        self.assertFalse(self.fake.writes)
        self.assertFalse(any("attempts/" in r or r.startswith("pulls/") for r in self.fake.reads))
