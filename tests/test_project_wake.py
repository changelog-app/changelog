import json
from pathlib import Path
import subprocess
import unittest
from datetime import datetime, timezone

from scripts.factory import project_wake as pw

NOW = datetime(2026, 12, 23, 15, 0, tzinfo=timezone.utc)
REPO = "example/project"
WORKFLOWS = Path(__file__).resolve().parents[1] / ".github/workflows"


def load_workflow(name):
    return json.loads(subprocess.check_output([
        "ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.safe_load_file(ARGV[0]))", str(WORKFLOWS / name)]))


def sync_run(created, status="completed", conclusion="success", title=pw.UPDATE):
    return {"created_at": created, "run_started_at": created, "status": status,
            "conclusion": conclusion if status == "completed" else None, "display_title": title}


def event(kind, when, n, **kw):
    return {"event": kind, "created_at": when, "issue": {"number": n}} | kw


def ci(updated, event="pull_request", prs=(), branch="copilot/x", created=None, status="completed", started=None):
    return {"event": event, "updated_at": updated, "created_at": created or updated, "head_branch": branch,
            "status": status, "run_started_at": started or created or updated, "pull_requests": [{"number": p} for p in prs]}


def build(updated, idea, status="completed", conclusion=None, created=None, started=None, event="workflow_dispatch"):
    return {"id": idea, "path": pw.flow.BUILDER, "event": event, "run_attempt": 1, "run_number": 1, "head_sha": "a",
            "html_url": "https://example.test/run", "display_title": f"Mac builder, idea {idea}", "status": status,
            "conclusion": conclusion, "created_at": created or updated, "run_started_at": started or created or updated,
            "updated_at": updated}


class Repo:
    """Fake GitHub: issue events newest first, issues newest first, CI runs, Mac builds, open planned ideas, sync runs;
    records dispatches."""

    def __init__(self, events=(), issues=(), ci_runs=(), runs=(), halted=False, builds=(), planned=(), comments=()):
        self.events, self.issues, self.ci_runs, self.runs = list(events), list(issues), list(ci_runs), list(runs)
        self.builds, self.planned, self.comments = list(builds), planned, list(comments)
        self.halted, self.posts = halted, []

    def get(self, path):
        if "labels=factory%3Ahalt" in path:
            return [{"number": 1}] if self.halted else []
        if path.startswith(f"repos/{REPO}/issues/events"):
            page = int(path.rsplit("page=", 1)[1])
            return self.events[100 * (page - 1):100 * page]
        if path.startswith(f"repos/{REPO}/issues/comments?"):
            return self.comments[:100]
        if "labels=plan%3Aposted&state=open" in path:
            return [{"number": n} for n in self.planned]
        if path.startswith(f"repos/{REPO}/issues?"):
            return self.issues[:100]
        if "workflows/mac-builder.yml/runs" in path:
            return {"workflow_runs": self.builds}
        if "workflows/ci.yml/runs" in path:
            return {"workflow_runs": self.ci_runs[:100]}
        if f"workflows/{pw.WORKFLOW}/runs" in path:
            page = int(path.rsplit("page=", 1)[1])
            return {"workflow_runs": self.runs[100 * (page - 1):100 * page]}
        raise AssertionError(path)

    def post(self, path, method, body):
        self.posts.append(body["inputs"]["mode"])
        self.runs.insert(0, sync_run("2026-12-23T15:00:00Z", status="queued",
                                     title=pw.UPDATE if body["inputs"]["mode"] == "update" else pw.FULL))

    def notify(self, enabled=True):
        return pw.notify(REPO, NOW, self.get, self.post, enabled)


DONE_TODAY = sync_run("2026-12-23T13:10:00Z", title=pw.FULL)


class ChangesTests(unittest.TestCase):
    def test_stage_inputs_only(self):
        cases = [(event("labeled", "x", 1, label={"name": "plan:posted"}), True),
                 (event("labeled", "x", 1, label={"name": "factory:critic-pass"}), False),
                 (event("unlabeled", "x", 1, label={"name": "factory:parked"}), True), (event("blocked_by_removed", "x", 1), True),
                 (event("assigned", "x", 1, assignee={"login": "Copilot"}), True),
                 (event("assigned", "x", 1, assignee={"login": "someone"}), False),
                 (event("added_to_merge_queue", "x", 1), True), (event("merged", "x", 1), True),
                 (event("copilot_work_started", "x", 1), True), (event("auto_merge_enabled", "x", 1), False),
                 # The sync's own writes must never look like work (no loop).
                 (event("added_to_project_v2", "x", 1), False), (event("project_v2_item_status_changed", "x", 1), False)]
        for e, want in cases:
            with self.subTest(e=e["event"], extra=e.get("label") or e.get("assignee")):
                self.assertEqual(pw.relevant(e), want)

    def test_events_new_items_and_ci_since_a_time(self):
        since = datetime(2026, 12, 23, 14, 0, tzinfo=timezone.utc)
        repo = Repo(events=[event("closed", "2026-12-23T14:30:00Z", 5), event("auto_merge_enabled", "2026-12-23T14:20:00Z", 6),
                            event("reopened", "2026-12-23T13:59:00Z", 7)],
                    issues=[{"number": 9, "created_at": "2026-12-23T14:10:00Z"},
                            {"number": 8, "created_at": "2026-12-23T12:00:00Z"}],
                    ci_runs=[ci("2026-12-23T14:40:00Z", prs=[12], created="2026-12-23T14:39:00Z"),
                             ci("2026-12-23T14:35:00Z", "merge_group", branch="gh-readonly-queue/main/pr-13-abc"),
                             # Started before `since`, finished after it: a red or green result still counts.
                             ci("2026-12-23T14:05:00Z", prs=[14], created="2026-12-23T11:00:00Z"),
                             # A re-run attempt is a new round.
                             ci("2026-12-23T14:06:00Z", prs=[16], created="2026-12-23T10:00:00Z", status="in_progress",
                                started="2026-12-23T14:06:00Z"),
                             # Job progress inside a run is no stage change.
                             ci("2026-12-23T14:07:00Z", prs=[17], created="2026-12-23T12:00:00Z", status="in_progress"),
                             ci("2026-12-23T13:00:00Z", prs=[15])])
        changed, complete = pw.changes(repo.get, REPO, since)
        self.assertEqual(sorted(changed), [5, 9, 12, 13, 14, 16])
        self.assertEqual(changed[12], "2026-12-23T14:40:00Z")
        self.assertTrue(complete)

    def test_a_review_or_fix_round_changes_its_pr_and_talk_does_not(self):
        def comment(n, body, when="2026-12-23T14:30:00Z", kind="Bot"):
            return {"issue_url": f"https://api.github.com/repos/{REPO}/issues/{n}", "created_at": when, "body": body,
                    "user": {"login": "x", "type": kind}}
        review = '<!-- gh-aw-execution: {"aw_workflow_id":"factory-review","run_id":"5"} -->'
        repo = Repo(comments=[
            comment(1, "<!-- factory-review-requested:v1:a -->"), comment(2, review), comment(3, "Fix round 2 of 2 for x: y."),
            comment(4, "A thought."), comment(5, "Fix round 2 of 2 for x: y.", kind="User"),
            comment(6, review, "2026-12-23T13:59:00Z")])  # Only edited since.
        changed, _ = pw.changes(repo.get, REPO, datetime(2026, 12, 23, 14, tzinfo=timezone.utc))
        self.assertEqual(sorted(changed), [1, 2, 3])

    def test_mac_builds_queued_started_or_over_change_their_open_idea(self):
        before, at = "2026-12-23T12:00:00Z", "2026-12-23T14:30:00Z"
        repo = Repo(planned=range(30, 40), builds=[
            build(at, 30, "queued"), build(at, 31, "in_progress", created=before, started=at),  # A re-run.
            build(at, 32, conclusion="failure", created=before), build(at, 33, conclusion="cancelled", created=before),
            build(at, 34, "in_progress", created=before),  # Only its steps moved.
            build(before, 35, conclusion="success"),
            build(at, 36, event="pull_request"),  # A PR's own copy of the workflow.
            build(at, 722, "in_progress"), build(at, 99999)])  # A closed idea's replay, a mistyped number.
        changed, _ = pw.changes(repo.get, REPO, datetime(2026, 12, 23, 14, tzinfo=timezone.utc))
        self.assertEqual(changed, dict.fromkeys([30, 31, 32, 33], at))

    def test_a_list_past_its_page_limit_is_incomplete(self):
        busy = [event("merged", "2026-12-23T14:59:00Z", n) for n in range(100 * pw.PAGES)]
        changed, complete = pw.changes(Repo(events=busy).get, REPO, datetime(2026, 12, 23, 9, tzinfo=timezone.utc))
        self.assertFalse(complete)
        self.assertEqual(len(changed), 100 * pw.PAGES)


class WatermarkTests(unittest.TestCase):
    def test_reads_from_the_last_success_so_failed_or_replaced_runs_lose_nothing(self):
        runs = [sync_run("2026-12-23T14:50:00Z", conclusion="failure"),
                sync_run("2026-12-23T14:45:00Z", conclusion="cancelled"),
                sync_run("2026-12-23T14:30:00Z"), sync_run("2026-12-23T14:00:00Z")]
        self.assertEqual(pw.stamp(pw.since(runs, NOW)), "2026-12-23T14:28:00Z")
        # The trigger compares with the newest start itself: that run reads after it starts.
        running = [sync_run("2026-12-23T14:55:00Z", status="in_progress")] + runs
        self.assertEqual(pw.stamp(pw.since(running, NOW, running=True)), "2026-12-23T14:55:00Z")
        self.assertEqual(pw.stamp(pw.since(runs, NOW, running=True)), "2026-12-23T14:30:00Z")
        self.assertEqual(pw.since([], NOW), NOW - pw.LOOKBACK)


class FullDueTests(unittest.TestCase):
    def test_once_per_day_after_the_anchor_with_hourly_retry(self):
        cases = [([DONE_TODAY], NOW, False),
                 ([sync_run("2026-12-22T13:20:00Z", title=pw.FULL)], NOW, True),
                 # Before today's anchor, yesterday's full run still counts.
                 ([sync_run("2026-12-22T13:20:00Z", title=pw.FULL)], datetime(2026, 12, 23, 12, tzinfo=timezone.utc), False),
                 ([sync_run("2026-12-23T14:30:00Z", status="queued", title=pw.FULL)], NOW, False),
                 ([sync_run("2026-12-23T14:20:00Z", conclusion="failure", title=pw.FULL)], NOW, False),
                 ([sync_run("2026-12-23T13:50:00Z", conclusion="failure", title=pw.FULL)], NOW, True),
                 ([sync_run("2026-12-23T14:50:00Z", conclusion="cancelled", title=pw.FULL)], NOW, True),
                 # A manual full run today counts; updates never do.
                 ([sync_run("2026-12-23T14:30:00Z", title=pw.FULL), sync_run("2026-12-22T13:20:00Z", title=pw.FULL)],
                  NOW, False),
                 ([sync_run("2026-12-23T14:50:00Z")], NOW, True), ([], NOW, True)]
        for runs, now, due in cases:
            with self.subTest(runs=runs, now=now):
                self.assertEqual(pw.full_due(runs, now), due)


class NotifyTests(unittest.TestCase):
    def changed_repo(self, runs):
        return Repo(events=[event("added_to_merge_queue", "2026-12-23T14:58:00Z", 20)], runs=runs)

    def test_update_only_for_a_change_since_the_newest_run(self):
        repo = self.changed_repo([sync_run("2026-12-23T14:40:00Z"), DONE_TODAY])
        self.assertEqual((repo.notify(), repo.posts), ("update", ["update"]))
        quiet = Repo(events=[event("added_to_merge_queue", "2026-12-23T14:30:00Z", 20)],
                     runs=[sync_run("2026-12-23T14:40:00Z"), DONE_TODAY])
        self.assertEqual((quiet.notify(), quiet.posts), ("no change", []))
        # A running sync may have read before the change: one more waits behind it.
        running = self.changed_repo([sync_run("2026-12-23T14:57:00Z", status="in_progress"), DONE_TODAY])
        self.assertEqual((running.notify(), running.posts), ("update", ["update"]))
        # A change just before the newest run started is that run's to read: no replay.
        for status in ("in_progress", "completed"):
            handled = self.changed_repo([sync_run("2026-12-23T14:58:30Z", status=status), DONE_TODAY])
            self.assertEqual((handled.notify(), handled.posts), ("no change", []))

    def test_concurrent_wakes_start_one_run(self):
        repo = self.changed_repo([sync_run("2026-12-23T14:40:00Z"), DONE_TODAY])
        self.assertEqual([repo.notify(), repo.notify(), repo.notify()], ["update", "queued", "queued"])
        self.assertEqual(repo.posts, ["update"])

    def test_daily_full_run_wins_and_is_not_repeated(self):
        repo = self.changed_repo([sync_run("2026-12-23T14:40:00Z", status="queued"),
                                  sync_run("2026-12-22T13:20:00Z", title=pw.FULL)])
        self.assertEqual([repo.notify(), repo.notify()], ["daily", "queued"])
        self.assertEqual(repo.posts, ["daily"])

    def test_off_halted_and_backoff_start_nothing(self):
        cases = [(self.changed_repo([DONE_TODAY]), {"enabled": False}, "off"),
                 (Repo(halted=True), {}, "halted"),
                 (self.changed_repo([sync_run("2026-12-23T14:55:00Z", conclusion="failure"), DONE_TODAY]), {},
                  "backing off")]
        for repo, kw, why in cases:
            with self.subTest(why=why):
                self.assertEqual((repo.notify(**kw), repo.posts), (why, []))
        retry = self.changed_repo([sync_run("2026-12-23T14:45:00Z", conclusion="failure"), DONE_TODAY])
        self.assertEqual((retry.notify(), retry.posts), ("update", ["update"]))


class WiringTests(unittest.TestCase):
    def test_board_writer_runs_daily_or_on_dispatch_in_one_group(self):
        wf = load_workflow(pw.WORKFLOW)
        on = wf.get("on", wf.get("true"))
        # No hourly cron, issue or per-commit trigger: updates come from the controller and from Mac builds only.
        self.assertEqual(sorted(on), ["schedule", "workflow_dispatch", "workflow_run"])
        self.assertEqual(on["workflow_run"], {"workflows": [load_workflow("mac-builder.yml")["name"], "Mac builder pilot"],  # Until 2027-01-02.
                                              "types": ["requested", "in_progress", "completed"]})
        self.assertIn("(github.event_name != 'workflow_run' || github.event.workflow_run.event == 'workflow_dispatch')",
                      wf["jobs"]["sync"]["if"])
        self.assertEqual([s["cron"] for s in on["schedule"]], ["7 13 * * *"])
        self.assertEqual(on["workflow_dispatch"]["inputs"]["mode"]["default"], "full")  # manual recovery
        self.assertEqual(on["workflow_dispatch"]["inputs"]["mode"]["options"], ["full", "update", "daily"])
        self.assertEqual(wf["jobs"]["sync"]["steps"][-1]["env"]["FLOW_MODE"],
                         "${{ inputs.mode || github.event_name == 'workflow_run' && 'update' || 'daily' }}")  # daily = cron
        self.assertEqual(wf["concurrency"], {"group": "factory-project", "cancel-in-progress": False})
        self.assertIn(f"github.event_name == 'workflow_run') && '{pw.UPDATE}'", wf["run-name"])
        self.assertIn(f"'{pw.FULL}'", wf["run-name"])

    def test_controller_asks_last_without_the_project_credential(self):
        jobs = load_workflow("factory-controller.yml")["jobs"]
        job = jobs["project"]
        for upstream in ("assign", "enable", "decisions", "design", "design-relay", "stop", "repair", "autonomy"):
            self.assertIn(upstream, job["needs"])
        self.assertIn("!cancelled()", job["if"])
        self.assertIn("vars.FACTORY_PROJECT_SYNC == 'on'", job["if"])
        self.assertEqual(job["permissions"], {"actions": "write", "contents": "read", "issues": "read",
                                              "pull-requests": "read"})
        self.assertNotIn("environment", job)
        self.assertNotIn("secrets.", json.dumps(job))
        self.assertEqual(job["steps"][-1]["run"], "python3 -m scripts.factory.project_wake")
        self.assertNotIn("FACTORY_PROJECT_SYNC", json.dumps(jobs["autonomy"]))


if __name__ == "__main__":
    unittest.main()
