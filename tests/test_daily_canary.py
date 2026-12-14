from datetime import date, datetime, timedelta, timezone
import hashlib
import json
import os
import unittest
from unittest.mock import patch

from scripts.factory import assignment, canary, planner_followup, planner_recovery, trusted_checks
from tests.test_factory_assignment import comment as make_comment, fixture, REPO


DAY = date(2026, 12, 14)


def comment(n, day, body):
    return make_comment(n, day, body) | dict.fromkeys(("created_at", "updated_at"), "2026-12-14T00:09:00Z")


def issue():
    return {"number": 1, "url": f"https://api.github.com/repos/{REPO}/issues/1", "state": "open",
            "title": canary.title(DAY), "body": canary.body(DAY, 42), "created_at": "2026-12-14T00:07:22Z",
            "user": {"id": 41898282, "login": "github-actions[bot]", "type": "Bot"},
            "labels": [{"name": canary.LABEL}], "assignees": []}


def plan():
    data = canary.lenses(DAY)
    checklist = "\n".join(f"- [ ] {label}: {text}" for label, text in zip(canary.CHECKLIST, data.values()))
    data.update(risk="low", decision_needed=False, options=[], question="", recommendation="")
    return comment(11, 1, f"Factory plan (v1)\n\n{checklist}\n\n```json\n{json.dumps(data)}\n```")


def source_run():
    return {"id": 42, "status": "completed", "path": canary.CONTROLLER, "event": "schedule",
            "head_branch": "main", "run_attempt": 1, "repository": {"full_name": REPO},
            "head_repository": {"full_name": REPO}}


def jobs():
    return {"total_count": 1, "jobs": [{"run_id": 42, "name": "plan-retry", "conclusion": "success",
            "steps": [{"name": "Created factory canary #1", "conclusion": "success"}]}]}


class DailyCanaryTests(unittest.TestCase):
    def test_creation_reuses_closed_issue_and_never_adopts_an_edited_template(self):
        stored = []
        created = issue()
        def write(_, method, data):
            self.assertEqual((method, data), ("POST", {k: created[k] for k in ("body", "title")} | {"labels": [canary.LABEL]}))
            stored.append(created)
            return json.dumps(created)
        with patch.dict(os.environ, GITHUB_REPOSITORY=REPO, GITHUB_REF="refs/heads/main", GITHUB_RUN_ATTEMPT="1",
                        GITHUB_EVENT_NAME="schedule", GITHUB_RUN_ID="42", GITHUB_OUTPUT=os.devnull), \
                patch.object(canary, "datetime", wraps=datetime) as clock, \
                patch.object(canary, "api", side_effect=lambda p, paginate: stored if "/issues?" in p else created["labels"]), \
                patch.object(canary, "write_json", side_effect=write) as mutate:
            clock.now.return_value = datetime.combine(DAY, datetime.min.time(), timezone.utc)
            clock.fromisoformat.side_effect = datetime.fromisoformat
            self.assertEqual(canary.ensure_canary(REPO, DAY), created)
            created["state"] = "closed"
            self.assertEqual(canary.ensure_canary(REPO, DAY), created)
            created["body"] += "extra"
            with self.assertRaises(ValueError):
                canary.ensure_canary(REPO, DAY)
            self.assertEqual(mutate.call_count, 1)

    def test_provenance_hashes_object_not_paginated_arrays(self):
        run, job = source_run(), jobs()
        read = assignment.Reads(REPO)
        with patch.object(assignment, "api", side_effect=[run, job]) as api:
            self.assertTrue(canary.creation_verified(REPO, issue(),
                            lambda p: read(p.removeprefix(f"repos/{REPO}/")), completed=True))
            self.assertEqual(api.call_args_list[1].args, (f"repos/{REPO}/actions/runs/42/attempts/1/jobs",))
        digest = hashlib.sha256(json.dumps(job, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
        self.assertEqual(read.checks["actions/runs/42/attempts/1/jobs"], digest)
        for field in ({"event": "workflow_dispatch"}, {"run_attempt": 2}, {"status": "in_progress"}):
            self.assertFalse(canary.creation_verified(REPO, issue(), lambda _: run | field, completed=True))

    def test_recovery_dispatches_new_verified_bot_issue_even_without_an_issue_event(self):
        item = issue()
        now = datetime.fromisoformat(item["created_at"])
        rows, dispatched = [], []
        def read(p, **opts):
            if "/runs/42" in p:
                return jobs() if p.endswith("/jobs") else source_run()
            if "/runs?" in p:
                return {"total_count": 0, "workflow_runs": []}
            return rows.copy() if opts else item
        def post(p, method, data):
            if p.endswith("/dispatches"):
                dispatched.append(data["inputs"])
                return
            rows.append(comment(10, 1, data["body"]))
            return json.dumps(rows[-1])
        with patch.dict(os.environ, GITHUB_REPOSITORY=REPO):
            planner_recovery.reconcile(REPO, item, now, frozenset({"owner"}), read, post)
            self.assertEqual(len(dispatched), 1)
            self.assertEqual(json.loads(dispatched[0]["aw_context"])["actor"], "github-actions[bot]")
            planner_recovery.reconcile(REPO, item, now, frozenset({"owner"}), read, post)
            self.assertEqual(len(dispatched), 1)
            for change in ({"user": {"id": 1, "login": "outsider", "type": "User"}},
                           {"body": item["body"] + " copied"}, {"labels": []}):
                planner_recovery.reconcile(REPO, item | change, now + timedelta(hours=2), frozenset({"owner"}), read, post)
            self.assertEqual(len(dispatched), 1)

    def test_only_exact_plan_receives_normal_assignment(self):
        item = issue()
        item["labels"].append({"name": "plan:posted"})
        read, _, entries = fixture()
        entries[:] = [plan(), comment(12, 1, "<!-- factory-input:v2:%s:%s -->" % canary.revision(item))]
        read.update({"actions/runs/42": source_run(), "actions/runs/42/attempts/1/jobs": jobs()})
        self.assertEqual(assignment.eligible(read, item, frozenset({"owner"})), {"plan": 11, "role": "implementer"})
        for body in (plan()["body"].replace("Keep one line", "Add files", 1), plan()["body"] + "\nExtra instruction."):
            entries[0] = plan() | {"body": body}
            self.assertIsNone(assignment.eligible(read, item, frozenset({"owner"})))
            with patch.dict(os.environ, GITHUB_REPOSITORY=REPO), self.assertRaisesRegex(ValueError, "canary_scope"):
                planner_followup.check_canary_plan(item, canary.parse_comment(body), entries[0])

    def test_trusted_scope_uses_copilot_session_and_immutable_complete_diff(self):
        item = issue()
        owner = {"type": "User", "id": 49215128, "login": "kivarsha"}
        agent = {"type": "Bot", "id": 198982749, "login": "copilot-swe-agent[bot]"}
        item.update(assignees=[agent, owner], comments=2)
        item["labels"].append({"name": "plan:posted"})
        pr = {"number": 7, "user": owner, "assignees": [agent]}
        changes = [{"path": canary.FILE, "status": "M", "old_mode": "100644", "new_mode": "100644",
                    "old": canary.content(DAY - timedelta(days=1)), "new": canary.content(DAY)}]
        comments = [plan(), comment(12, 1, "<!-- factory-input:v2:%s:%s -->" % canary.revision(item))]
        events = [{"event": "copilot_work_started", "performed_via_github_app": {"id": 1143301}}]
        ref = {"number": 1, "repository": {"nameWithOwner": REPO}, "lastEditedAt": None}
        def api(method, p, *_, **opts):
            if p == "graphql":
                return {"data": {"repository": {"pullRequest": {"closingIssuesReferences": {"totalCount": 1, "nodes": [ref]}}}}}
            return (comments if "comments?" in p else events if "timeline?" in p else jobs() if p.endswith("/jobs")
                    else source_run() if "/runs/42" in p else item)
        with patch.dict(os.environ, GITHUB_REPOSITORY=REPO, FACTORY_OWNER_LOGIN="kivarsha"), \
                patch.object(trusted_checks, "api", side_effect=api):
            self.assertEqual(trusted_checks.approved_plan(pr, changes), {"paths": [canary.FILE]})
            for diff in (changes * 2, [changes[0] | {"new_mode": "100755"}], [changes[0] | {"new": "other"}]):
                self.assertIsNone(trusted_checks.approved_plan(pr, diff))
            events[0]["performed_via_github_app"]["id"] = 1
            self.assertIsNone(trusted_checks.approved_plan(pr, changes))
