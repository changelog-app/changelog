import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from tests.factory_fixtures import REPO
from tests.test_planner import example


ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = ROOT / ".github/workflows/factory-command-acks.yml"


class CommandAcknowledgmentTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        source = subprocess.run(
            ["ruby", "-ryaml", "-rjson", "-e",
             'puts JSON.generate(YAML.safe_load_file(ARGV[0])["jobs"]["acknowledge"])', str(WORKFLOW)],
            check=True, stdout=subprocess.PIPE, text=True,
        )
        cls.job = json.loads(source.stdout)
        cls.script = cls.job["steps"][0]["run"]

    def run_ack(self, body="/decide A", *, edited=False, enabled=False, existing=False, outsider=False,
                conflicting=False, inbox=False, linked=False, label="needs:decision", extra_comments=0,
                owner="kivarsha", author="kivarsha"):
        plan = example() | {"decision_needed": True, "options": ["One", "Two"]}
        timestamp = "2026-01-03T00:00:00Z"
        comment = {"id": 90, "user": {"login": "other" if outsider else author},
                   "issue_url": f"https://api.github.com/repos/{REPO}/issues/5",
                   "body": body, "created_at": timestamp,
                   "updated_at": "2026-01-04T00:00:00Z" if edited else timestamp}
        comments = [
            {"id": 42, "user": {"id": 41898282}, "body": "Factory plan (v1)\n```json\n"
             + json.dumps(plan) + "\n```", "created_at": "2026-01-01", "updated_at": "2026-01-01"},
            {"user": {"id": 41898282}, "body": "<!-- factory-decision:v2:42 -->",
             "created_at": "2026-01-02", "updated_at": "2026-01-02"},
            comment,
        ]
        if conflicting:
            comments.append(comment | {"id": 91, "body": "/decide B"})
        if existing:
            comments.append({"user": {"id": 41898282}, "body": "<!-- factory-command-ack:v1:90 -->"})
        if linked:
            comments.append({"user": {"id": 41898282}, "body": "<!-- factory-inbox:v1:42:50:51 -->"})
        comments.extend({"user": {"id": 1}, "body": "x" * 1000} for _ in range(extra_comments))
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "comment").write_text(json.dumps(comment))
            (root / "pages").write_text(json.dumps(
                [comments[i:i + 100] for i in range(0, len(comments), 100)]))
            issue = {"state": "open", "labels": [{"name": label}]}
            if inbox:
                issue.update(user={"id": 41898282}, body="<!-- factory-decisions-inbox:v1 -->")
            (root / "issue").write_text(json.dumps(issue))
            mock = root / "gh"
            mock.write_text(
                "#!/bin/bash\n"
                "printf '%s\\n' \"$*\" >> \"$FIXTURE/log\"\n"
                "case \"$*\" in\n"
                "  *--method*) echo '{}' ;;\n"
                "  *--paginate*) cat \"$FIXTURE/pages\" ;;\n"
                "  *issues/comments/90*) cat \"$FIXTURE/comment\" ;;\n"
                "  *) cat \"$FIXTURE/issue\" ;;\n"
                "esac\n"
            )
            mock.chmod(0o755)
            env = os.environ | {"PATH": f"{root}:{os.environ['PATH']}", "FIXTURE": str(root),
                                "GH_REPO": REPO, "ISSUE_NUMBER": "5", "COMMENT_ID": "90",
                                "ASSIGN_ENABLED": "true" if enabled else "", "FACTORY_OWNER_LOGIN": owner}
            result = subprocess.run(["bash", "-c", self.script], env=env, capture_output=True, text=True)
            return result.returncode, (root / "log").read_text()

    def test_is_issues_only(self):
        self.assertEqual(self.job["permissions"], {"issues": "write"})
        self.assertEqual(len(self.job["steps"]), 1)
        self.assertNotIn("uses", self.job["steps"][0])

    def test_smoke_without_ids_reads_no_command_and_posts_nothing(self):
        from tests.test_assignment_isolation import load_workflow

        workflow = load_workflow(WORKFLOW)
        smoke = workflow["jobs"]["smoke"]
        self.assertEqual(smoke["permissions"], {"issues": "read"})
        self.assertIn("!inputs.dry_run", self.job["if"])
        script = 'gh() { printf "%s\\n" "$*"; };\n' + smoke["steps"][0]["run"]
        calls = subprocess.check_output(["bash", "-eu", "-c", script],
                                        env={"GITHUB_REPOSITORY": "example/factory"}, text=True)
        self.assertEqual(calls.splitlines(), [
            "api repos/example/factory/issues/comments?per_page=1 --silent",
            "api repos/example/factory/issues?state=open&per_page=1 --silent",
        ])

    def test_accepts_valid_decision_and_reject(self):
        status, log = self.run_ack()
        self.assertEqual(status, 0)
        self.assertLess(log.index("content=eyes"), log.index("content=+1"))
        self.assertIn("Got it: A. Waiting for the assignment switch", log)
        self.assertIn("factory-command-ack:v1:90", log)
        status, log = self.run_ack("/reject")
        self.assertEqual(status, 0)
        self.assertIn("Future assignment is stopped", log)

    def test_invalid_and_edited_commands_are_not_accepted(self):
        for kwargs in ({"body": "/decide C"}, {"edited": True}, {"conflicting": True}, {"label": "unrelated"}):
            status, log = self.run_ack(**kwargs)
            self.assertEqual(status, 0)
            self.assertIn("content=confused", log)
            self.assertNotIn("content=+1", log)
        status, log = self.run_ack(outsider=True)
        self.assertNotEqual(status, 0)
        self.assertNotIn("--method POST", log)

    def test_configured_human_owner_replaces_default_authority(self):
        status, log = self.run_ack(owner="Factory-Lead", author="factory-lead")
        self.assertEqual(status, 0)
        self.assertIn("content=+1", log)
        status, log = self.run_ack(owner="Factory-Lead")
        self.assertNotEqual(status, 0)
        self.assertNotIn("--method POST", log)

    def test_existing_ack_does_not_duplicate_reply(self):
        status, log = self.run_ack(existing=True)
        self.assertEqual(status, 0)
        self.assertIn("content=eyes", log)
        self.assertNotIn("content=+1", log)
        self.assertNotIn("body=", log)

    def test_inbox_reconciler_owns_inbox_and_linked_source_replies(self):
        for kwargs in ({"body": f"/approve {REPO}#5", "inbox": True}, {"linked": True}):
            status, log = self.run_ack(**kwargs)
            self.assertEqual(status, 0)
            self.assertIn("content=eyes", log)
            self.assertNotIn("body=", log)

    def test_legacy_ack_survives_label_reconciliation(self):
        status, log = self.run_ack(label="decision:made")
        self.assertEqual(status, 0)
        self.assertIn("content=+1", log)

    def test_large_paginated_history_accepts_valid_decision(self):
        status, log = self.run_ack(extra_comments=500)
        self.assertEqual(status, 0)
        self.assertIn("content=+1", log)
