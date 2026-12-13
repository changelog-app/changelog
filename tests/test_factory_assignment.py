import hashlib
import json
import os
import unittest
from unittest.mock import patch

from scripts.factory import assignment as a
from scripts.factory.planner import revision
from tests.test_assignment_isolation import WORKFLOWS, load_workflow

REPO = "example/changelog"
BOT = {"id": 41898282}
OWNER = {"login": "fixture-owner"}
SHA = "a" * 40
FORM = "\n".join(f"### {h}" for h in ("Problem", "Desired outcome", "Acceptance criteria", "Sensitive areas"))
FORM += "\n- [ ] Data or privacy\n- [ ] Money or billing\n- [ ] Authentication or authorization"


def issue(n, *labels):
    return {"number": n, "state": "open", "user": OWNER, "assignees": [], "title": "Synthetic issue",
            "body": FORM, "created_at": "2026-01-01", "updated_at": "2026-01-01",
            "labels": [{"name": l} for l in labels]}


def comment(n, day, body, user=BOT, source=1):
    stamp = f"2026-01-{day:02d}T00:00:00Z"
    return {"id": n, "created_at": stamp, "updated_at": stamp, "user": user, "body": body,
            "issue_url": f"https://api.github.com/repos/{REPO}/issues/{source}"}


class Reads(dict):
    repo = REPO
    comments = a.Reads.comments

    def __call__(self, path):
        return self[path]


def fixture(decision=False):
    source = issue(1, "plan:posted", *(["decision:made"] if decision else []))
    data = {"risk": "high" if decision else "low", "decision_needed": decision,
            "question": "Which option?" if decision else "", "options": ["One", "Two"] if decision else [],
            "recommendation": "A" if decision else "", **dict.fromkeys(("architecture", "design", "security", "test"), "Verify.")}
    plan = "Factory plan (v1)\n" + "\n".join(f"- [ ] {l}: verify" for l in
        ("Architecture/simplicity", "Design/accessibility", "Security/privacy", "Test")) + f"\n```json\n{json.dumps(data)}\n```"
    entries = [comment(11, 1, plan), comment(12, 2, "<!-- factory-input:v2:%s:%s -->" % revision(source))]
    read = Reads({"issues/1/comments?per_page=100": entries, "graph:1": {"lastEditedAt": None},
                  "issues/1/timeline?per_page=100": []})
    return read, source, entries


@patch.dict(os.environ, FACTORY_OWNER_LOGIN=OWNER["login"])
class AssignmentTests(unittest.TestCase):
    def test_routine_requires_current_unchanged_plan_and_no_holds_or_prior_agent(self):
        for change in (None, "factory:halt", "factory:parked", "needs:decision", "reject", "revision",
                       "edit", "author", "released", "sensitive"):
            with self.subTest(change=change):
                read, item, entries = fixture()
                if change == "reject":
                    entries.append(comment(14, 3, "/reject", OWNER))
                elif change == "revision":
                    item["title"] += " edited"
                elif change == "edit":
                    read["graph:1"]["lastEditedAt"] = entries[0]["created_at"]
                elif change == "author":
                    item["user"] = {"login": "outsider"}
                elif change == "released":
                    read["issues/1/timeline?per_page=100"] = [{"event": "unassigned", "assignee": {"id": a.COPILOT}}]
                elif change == "sensitive":
                    item["body"] = FORM.replace("[ ] Data", "[x] Data")
                    entries[1]["body"] = "<!-- factory-input:v2:%s:%s -->" % revision(item)
                elif change:
                    item["labels"].append({"name": change})
                self.assertEqual(a.eligible(read, item, [item], frozenset([OWNER["login"]])),
                                 None if change else {"role": "implementer"})

    def test_decision_needs_matching_live_vote_and_bound_receipt(self):
        read, item, entries = fixture(True)
        box = issue(79) | {"title": "Decisions", "body": a.inbox.INBOX_MARKER, "user": BOT}
        card = comment(13, 3, "✅ Decided: A (2026-01-05)\n\n<!-- factory-decision:v2:11 -->", source=79)
        card["updated_at"] = "2026-01-06T00:00:00Z"
        entries.extend([comment(14, 4, a.inbox.source_body(REPO, 79, 11, 13)), comment(16, 6,
            "Recorded your choice: A (2026-01-05T00:00:00Z).\n\n<!-- factory-answer:v1:11:13:reaction:15:A -->")])
        read["issues/79/comments?per_page=100"] = [card]
        votes = read["issues/comments/13/reactions?per_page=100"] = [
            {"id": 15, "created_at": "2026-01-05T00:00:00Z", "user": OWNER, "content": "rocket"}]

        def result():
            return a.eligible(read, item, [item, box], frozenset([OWNER["login"]]))

        self.assertEqual(result(), {"role": "implementer_sensitive", "choice": "A", "receipt": 16})
        read["issues/79/comments?per_page=100"].append(comment(18, 8, "/hold #1", OWNER, 79))
        self.assertIsNone(result())
        read["issues/79/comments?per_page=100"].pop()
        votes.clear()
        self.assertIsNone(result())

    def test_pending_issue_replaced_by_same_session_pr_only(self):
        task = issue(1, a.OVERFLOW) | {"assignees": [{"id": a.COPILOT}]}
        pull = issue(2) | {"user": {"id": a.COPILOT}, "body": "Fixes #1", "created_at": "2026-01-03"}
        graph = {"timelineItems": {"nodes": [{"createdAt": "2026-01-02", "assignee": {"login": "copilot-swe-agent"}}]},
                 "closedByPullRequestsReferences": {"totalCount": 0, "nodes": []}}
        read = Reads({"graph:1": graph})
        self.assertEqual(a.occupied([task], [pull], set(), read), {2: True})
        self.assertEqual(a.occupied([task], [pull | {"labels": [{"name": "factory:parked"}]}], set(), read), {})
        self.assertEqual(a.occupied([task], [pull | {"created_at": "2025-01-01"}], set(), read), {2: False, 1: True})
        graph["closedByPullRequestsReferences"] = {"totalCount": 1, "nodes": [{"repository": {"nameWithOwner": REPO},
            "createdAt": pull["created_at"], "state": "MERGED", "author": {"login": "copilot-swe-agent"}}]}
        self.assertEqual(a.occupied([task], [], set(), read), {})

    def test_major_launch_needs_fresh_bot_marker_and_never_repeats(self):
        pull = issue(8, "factory:major-pending") | {"user": {"id": 49699333, "login": "dependabot[bot]"},
                "draft": False, "base": {"ref": "main", "repo": {"full_name": REPO}},
                "head": {"sha": SHA, "repo": {"full_name": REPO}}}
        rows = [comment(10, 1, f"<!-- factory-dependabot-major:v1:{SHA} -->", source=8)]
        read = Reads({"issues/8/comments?per_page=100": rows, "issues/8/timeline?per_page=100": []})
        self.assertEqual(a.major(read, pull), SHA)
        self.assertIsNone(a.major(read, pull | {"head": pull["head"] | {"sha": "b" * 40}}))
        rows.append(comment(11, 2, f"<!-- factory-dependabot-launch:v1:{SHA}:1 -->", OWNER, 8))
        self.assertEqual(a.major(read, pull), "occupied")

    def test_select_respects_overflow_before_model_resolution(self):
        read, item, _ = fixture()
        item["labels"].append({"name": a.OVERFLOW})
        read.update({"issues/1": item, "issues?state=open&per_page=100": [item],
                     "pulls?state=open&per_page=100": [issue(10) | {"user": {"id": a.COPILOT}}]})
        read.checks = {}
        with patch.object(a, "Reads", return_value=read), patch.object(a.subprocess, "check_output", return_value="model"):
            self.assertEqual(a.select(REPO, frozenset([OWNER["login"]]), 1)["number"], 1)
            item["labels"].pop()
            self.assertIsNone(a.select(REPO, frozenset([OWNER["login"]]), 1))

    def test_checkout_free_reader_drops_grant_after_live_change(self):
        code = next(s["run"] for s in load_workflow(WORKFLOWS / "factory-controller.yml")["jobs"]["assign"]["steps"]
                    if s.get("id") == "verify")
        route = "issues/1"
        grant = {"checks": {route: hashlib.sha256(b'{"id":1}').hexdigest()}}
        for live, ok in [({"id": 1}, True), ({"id": 2}, False)]:
            with patch.dict(os.environ, GRANT=json.dumps(grant), GITHUB_REPOSITORY=REPO, GITHUB_OUTPUT="out"), \
                    patch("subprocess.check_output", return_value=json.dumps(live).encode()) as api, \
                    patch("builtins.open", unittest.mock.mock_open()) as opened:
                exec(code, {})
                api.assert_called_once_with(["gh", "api", f"repos/{REPO}/{route}"], timeout=60)
                self.assertEqual(opened.called, ok)

    def test_owner_writer_sends_one_fixed_rest_assignment_bound_to_decision(self):
        code = load_workflow(WORKFLOWS / "factory-controller.yml")["jobs"]["assign"]["steps"][-1]["run"]
        grant = {"number": 7, "receipt": 123, "choice": "B", "model": "fixture-model"}
        with patch.dict(os.environ, GRANT=json.dumps(grant), GITHUB_REPOSITORY=REPO), \
                patch("subprocess.check_output", return_value=b'{"assignees":[{"id":198982749}]}') as api:
            exec(code, {})
        self.assertEqual(api.call_args.args[0], ["gh", "api", "--method", "POST", f"repos/{REPO}/issues/7/assignees", "--input", "-"])
        payload = json.loads(api.call_args.kwargs["input"])
        self.assertEqual(payload["assignees"], ["copilot-swe-agent[bot]"])
        self.assertEqual(payload["agent_assignment"], {"base_branch": "main", "model": "fixture-model",
                         "custom_instructions": f"Owner choice: B. See https://github.com/{REPO}/issues/7#issuecomment-123."})
