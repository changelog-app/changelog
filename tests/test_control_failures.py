from datetime import datetime, timezone
import re
import unittest

from scripts.factory import control_failures as cf


class API:
    now = datetime(2026, 12, 12, 4, tzinfo=timezone.utc)
    repo = "example/factory"

    def __init__(self):
        self.runs = []
        self.jobs = {}
        self.annotations = {}
        self.issues = []
        self.created = []
        self.prior = []

    def add_run(self, n, *, workflow="decisions", job="remind", outcome="failure",
                step=2, message="Process completed with exit code 1.", **fields):
        run = dict(id=n, event="workflow_dispatch", head_branch="main", head_sha="a" * 40,
                   path=f".github/workflows/factory-{workflow}.yml", run_attempt=1,
                   head_repository={"full_name": self.repo}, created_at="2026-12-12T02:03:04Z",
                   conclusion=outcome, status="completed") | fields
        run.setdefault("updated_at", run["created_at"])
        self.runs.insert(0, run)
        self.jobs[n] = [dict(id=n * 100, run_id=n, name=job, conclusion=outcome, status="completed",
                             steps=[{"number": step, "conclusion": outcome}], head_sha=run["head_sha"])]
        self.annotations[n * 100] = [{"message": message, "annotation_level": "failure"}]
        return run

    def call(self, path, method="GET", body=None):
        if path == "issues" and method == "POST":
            self.created.append(body)
            self.issues.append({"user": {"id": cf.BOT_ID}, **body})
        elif "event=schedule" in path:
            return {"workflow_runs": self.prior}
        elif m := re.fullmatch(r"actions/workflows/(.+)/runs\?per_page=100&page=(\d+)", path):
            page = int(m[2])
            runs = [r for r in self.runs if r["path"].endswith("/" + m[1])]
            return {"workflow_runs": runs[(page - 1) * 100:page * 100]}
        elif m := re.fullmatch(r"actions/runs/(\d+)/attempts/\d+/jobs\?per_page=100&page=1", path):
            return {"jobs": self.jobs[int(m[1])]}
        else:
            raise AssertionError(path)

    def pages(self, path, **params):
        if path == "issues":
            return self.issues
        if m := re.fullmatch(r"check-runs/(\d+)/annotations", path):
            return self.annotations[int(m[1])]
        raise AssertionError(path)


class ControlFailuresTests(unittest.TestCase):
    def test_intermediate_pair_and_replayed_evidence_file_one_bug(self):
        api = API()
        api.add_run(1)
        cf.reconcile(api)
        self.assertFalse(api.created)
        api.add_run(2)
        api.add_run(3)
        api.add_run(4, outcome="success")
        # A copied marker on a user issue or pull request cannot silence the alert.
        marker = "<!-- factory-control-failure:v1:decisions:remind:step-2-exit-1 -->"
        api.issues.extend([{"body": marker, "user": {"id": 99}},
                           {"body": marker, "user": {"id": cf.BOT_ID}, "pull_request": {}}])
        cf.reconcile(api)
        cf.reconcile(api)
        self.assertEqual(len(api.created), 1)
        bug = api.created[0]
        self.assertEqual(bug["labels"], ["bug", "factory:unblocker"])
        self.assertTrue(bug["body"].startswith(marker + "\n"))
        for n in (1, 2):
            self.assertIn(f"https://github.com/example/factory/actions/runs/{n}/attempts/1", bug["body"])

    def test_success_or_different_known_code_or_step_breaks_streak(self):
        api = API()
        api.add_run(1)
        api.add_run(2, message="Process completed with exit code 2.")
        api.add_run(3, step=3, message="Process completed with exit code 2.")
        api.add_run(4, outcome="success")
        api.add_run(5, step=3, message="Process completed with exit code 2.")
        api.add_run(6, status="in_progress")
        api.add_run(7, step=3, message="Process completed with exit code 2.")
        api.add_run(8, outcome="success")
        api.add_run(9, step=3, message="Process completed with exit code 2.")
        # Other jobs can fail while this one succeeds.
        next(run for run in api.runs if run["id"] == 4)["conclusion"] = "failure"
        cf.reconcile(api)
        self.assertFalse(api.created)

    def test_unknown_diagnostics_jobs_forks_prs_and_branches_never_file(self):
        for args in ({"message": "synthetic untrusted text"}, {"job": "untrusted"},
                     {"head_repository": {"full_name": "example/fork"}}, {"event": "pull_request"},
                     {"head_branch": "untrusted"}):
            with self.subTest(args=args):
                api = API()
                for n in (1, 2):
                    api.add_run(n, **args)
                cf.reconcile(api)
                self.assertFalse(api.created)

    def test_page_boundary_and_slow_workflow_after_missed_poll(self):
        api = API()
        prior = api.add_run(1, workflow="watchdog", outcome="success", event="schedule",
                            created_at="2026-12-08T04:00:00Z")
        api.prior = [prior]
        for n, day in ((2, 1), (3, 8)):
            api.add_run(n, workflow="tick", job="watchdog / merge / enable", outcome="timed_out",
                        created_at=f"2026-12-{day:02d}T03:00:00Z",
                        updated_at=f"2026-12-{day:02d}T05:00:00Z")
        for n in range(4, 104):
            api.add_run(n, workflow="tick", outcome="success")
        cf.reconcile(api)
        self.assertEqual(len(api.created), 1)
        self.assertIn("watchdog / merge / enable failed twice (timed_out)", api.created[0]["title"])

    def test_duplicate_run_ids_do_not_count_as_two_runs(self):
        api = API()
        run = api.add_run(1, run_attempt=2)
        api.runs.append(run)
        cf.reconcile(api)
        self.assertFalse(api.created)
