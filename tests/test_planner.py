from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
import json
import os
from datetime import datetime, timedelta, timezone
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from scripts.factory import decision_inbox as inbox
from scripts.factory import planner_followup as followup
from scripts.factory.planner import (
    InvalidPlan, PlanReason, admitted, form_requires_decision, parse_comment, parse_plan, recommendation_letter,
)
from scripts.factory.planner_followup import decision_brief, published_plan


def example():
    return {
        "architecture": "Keep the boundary simple.",
        "design": "Support keyboard navigation.",
        "security": "Avoid collecting personal data.",
        "test": "Exercise the error path.",
        "risk": "low",
        "decision_needed": False,
        "question": "",
        "options": [],
        "recommendation": "",
    }


def comment_body(raw):
    return (
        "Factory plan (v1)\n"
        "- [ ] Architecture/simplicity: review\n"
        "- [ ] Design/accessibility: review\n"
        "- [ ] Security/privacy: review\n"
        "- [ ] Test: review\n"
        f"```json\n{raw}\n```"
    )


class AdmissionTests(unittest.TestCase):
    def test_both_identities_must_be_explicitly_allowed(self):
        allowed = frozenset({"kivarsha", "trusted-collaborator"})
        self.assertTrue(admitted("KIVARSHA", "trusted-collaborator", allowed))
        self.assertFalse(admitted("outsider", "kivarsha", allowed))
        self.assertFalse(admitted("kivarsha", "outsider", allowed))
        self.assertFalse(admitted("kivarsha", "kivarsha", frozenset()))
        self.assertFalse(admitted("kivarsha", "kivarsha", frozenset({"kivarsha", ""})))


class PlanTests(unittest.TestCase):
    def test_decision_routing_does_not_assign_the_owner(self):
        workflows = Path(__file__).resolve().parents[1] / ".github/workflows"
        for path in (workflows / "factory-planner.md", workflows / "factory-planner.lock.yml"):
            result = subprocess.run(
                ["ruby", "-ryaml", "-e",
                 'text = File.read(ARGV[0]); text = text.split("---", 3)[1] if ARGV[0].end_with?(".md"); '
                 'steps = YAML.safe_load(text)["jobs"]["route"]["steps"]; '
                 'puts steps.map { |s| s["run"] }.compact.join("\\n")', str(path)],
                check=True, stdout=subprocess.PIPE, text=True,
            )
            self.assertIn("--add-label needs:decision", result.stdout)
            self.assertNotIn("--add-assignee", result.stdout)

    def test_form_sensitive_options_force_a_decision(self):
        form = ("### Problem\nx\n### Desired outcome\nx\n### Acceptance criteria\nx\n"
                "### Sensitive areas\n- [ ] Data or privacy\n- [ ] Money or billing\n"
                "- [ ] Authentication or authorization\n")
        self.assertFalse(form_requires_decision(form))
        for area in ("Data or privacy", "Money or billing", "Authentication or authorization"):
            with self.subTest(area=area):
                self.assertTrue(form_requires_decision(form.replace(f"[ ] {area}", f"[x] {area}")))
        with self.assertRaisesRegex(InvalidPlan, "^bad_form$"):
            form_requires_decision(form.replace("### Sensitive areas", "### Other"))

    def test_valid_routine_and_decision_plans(self):
        plan = parse_plan(json.dumps(example()))
        self.assertFalse(plan.decision_needed)
        decision = example()
        decision.update(decision_needed=True, question="Which option?", options=["Option A", "Option B"], recommendation="Choose A")
        plan = parse_plan(json.dumps(decision))
        self.assertEqual(plan.options, ("Option A", "Option B"))
        self.assertTrue(plan.decision_needed)
        brief = decision_brief(plan, 42)
        self.assertEqual(brief.splitlines()[0], "Which option?")
        self.assertIn("🚀 A. Option A", brief)
        self.assertIn("🎉 B. Option B", brief)
        self.assertIn("👍 Recommendation: Choose A @kivarsha", brief)
        self.assertIn("React to answer. Comment if you need more.", brief)
        self.assertLessEqual(len(brief.split()), 60)

    def test_recommendation_only_resolves_an_explicit_offered_letter_or_exact_option(self):
        for text, options, expected in (
            ("A", ["One", "Two"], "A"), ("Choose B: use this", ["One", "Two"], "B"),
            ("B. Two", ["One", "Two"], "B"), ("Two", ["One", "Two"], "B"),
            ("C", ["One", "Two"], None), ("Two", ["Two", "Two"], None),
            ("Avoid both", ["One", "Two"], None), ("I prefer Two", ["One", "Two"], None),
        ):
            data = example() | dict(decision_needed=True, question="Which?", options=options, recommendation=text)
            with self.subTest(text=text, options=options):
                self.assertEqual(recommendation_letter(parse_plan(json.dumps(data))), expected)

    def test_rejects_missing_lens_and_ambiguous_decisions(self):
        missing = example()
        del missing["test"]
        decision = example() | {"decision_needed": True, "question": "Which?", "options": ["One"], "recommendation": "A"}
        for item, reason in (
            (missing, PlanReason.BAD_KEYS),
            (example() | {"decision_needed": True}, PlanReason.BAD_DECISION),
            (example() | {"risk": "high"}, PlanReason.HIGH_RISK_NO_DECISION),
            (decision | {"options": ["@all"]}, PlanReason.DECISION_AT_SIGN),
            (decision | {"options": ["Two\nlines"]}, PlanReason.DECISION_MULTILINE),
            (decision | {"options": ["B. Later"]}, PlanReason.OPTION_LABEL),
            (example() | {"options": ["Option A"]}, PlanReason.BAD_DECISION),
            (decision | {"options": ["A", "B", "C", "D"]}, PlanReason.BAD_FIELD),
            (decision | {"options": ["word " * 60]}, PlanReason.DECISION_TOO_LONG),
            (example() | {"decision_needed": 1}, PlanReason.BAD_FIELD),
            (example() | {"risk": []}, PlanReason.BAD_FIELD),
            (example() | {"test": "x" * 4001}, PlanReason.FIELD_TOO_LONG),
        ):
            with self.subTest(reason=reason), self.assertRaises(InvalidPlan) as error:
                parse_plan(json.dumps(item))
            self.assertIs(error.exception.reason, reason)

    def test_prompt_word_limit_fits_the_published_brief(self):
        data = example()
        data.update(decision_needed=True, question="word " * 31 + "question?",
                    options=["One", "Two", "Three"], recommendation="One")
        brief = decision_brief(parse_plan(json.dumps(data)), 42)
        self.assertLessEqual(len(brief.split()), 60)

    def test_existing_decision_prevents_replanning(self):
        source = subprocess.run(
            ["ruby", "-ryaml", "-rjson", "-e",
             'doc = File.read(ARGV[0]).split("---", 3)[1]; '
             'puts JSON.generate(YAML.safe_load(doc)["jobs"]["deduplicate"]["steps"][0]["run"])',
             str(Path(__file__).resolve().parents[1] / ".github/workflows/factory-planner.md")],
            check=True, stdout=subprocess.PIPE, text=True,
        )
        script = json.loads(source.stdout)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            mock = root / "gh"
            mock.write_text('#!/bin/sh\ncase "$*" in *comments*) cat "$FIXTURE_ROOT/comments.json" ;; '
                            '*) cat "$FIXTURE_ROOT/issue.json" ;; esac\n')
            mock.chmod(0o755)
            env = os.environ | {"PATH": f"{root}:{os.environ['PATH']}", "FIXTURE_ROOT": str(root),
                                "GH_REPO": "kivarsha/changelog", "ISSUE_NUMBER": "7"}
            comments = root / "comments.json"
            issue = root / "issue.json"
            issue.write_text('{"labels":[]}')
            comments.write_text("[[]]")
            self.assertEqual(subprocess.run(["bash", "-e", "-o", "pipefail", "-c", script],
                                            env=env, capture_output=True).returncode, 0)
            for body in ("<!-- factory-decision:v2:42 -->", inbox.source_body("kivarsha/changelog", 7, 42, 43)):
                comments.write_text(json.dumps([[{"user": {"id": 41898282}, "body": body}]]))
                self.assertNotEqual(subprocess.run(["bash", "-e", "-o", "pipefail", "-c", script],
                                                   env=env, capture_output=True).returncode, 0)
            comments.write_text("[[]]")
            issue.write_text('{"labels":[{"name":"factory:plan-failed"}]}')
            self.assertNotEqual(subprocess.run(["bash", "-e", "-o", "pipefail", "-c", script],
                                               env=env, capture_output=True).returncode, 0)

    def test_rejects_duplicate_keys_and_large_or_malformed_output(self):
        for raw, reason in (('{"risk":"low","risk":"high"}', "bad_keys"),
                            ("not json", "bad_json"), ("é" * 8193, "plan_too_large")):
            with self.subTest(reason=reason), self.assertRaisesRegex(InvalidPlan, f"^{reason}$"):
                parse_plan(raw)

    def test_published_plan_requires_one_marker_and_one_json_block(self):
        body = comment_body(json.dumps(example()))
        self.assertFalse(parse_comment(body).decision_needed)
        for invalid in (body.replace("Factory plan (v1)", "other"), body + body):
            with self.subTest(invalid=invalid), self.assertRaisesRegex(InvalidPlan, "^bad_comment$"):
                parse_comment(invalid)

        comment = {
            "body": body, "user": {"id": 41898282}, "created_at": "time", "updated_at": "time",
            "issue_url": "https://api.github.com/repos/kivarsha/changelog/issues/1",
        }
        self.assertFalse(published_plan(comment, 1).decision_needed)
        for invalid in (
            comment | {"user": {"id": 1}},
            comment | {"updated_at": "later"},
            comment | {"issue_url": "https://api.github.com/repos/kivarsha/changelog/issues/2"},
        ):
            with self.subTest(invalid=invalid), self.assertRaisesRegex(InvalidPlan, "^unverified_comment$"):
                published_plan(invalid, 1)


class FollowupTests(unittest.TestCase):
    issue = {
        "state": "open", "title": "Synthetic idea", "user": {"login": "allowed"},
        "body": ("### Problem\nx\n### Desired outcome\nx\n### Acceptance criteria\nx\n"
                 "### Sensitive areas\n- [ ] Data or privacy\n- [ ] Money or billing\n"
                 "- [ ] Authentication or authorization\n"),
    }
    original_event = {"issue": issue, "sender": {"login": "allowed"}}
    bad_body = comment_body("DO_NOT_LOG_THIS_SYNTHETIC_TEXT")
    valid_body = comment_body(json.dumps(example()))

    def invoke(self, event, body, *, issue=None, replacement=None, preflight=False, comment_id="42"):
        comment = {"body": body, "user": {"id": followup.ACTION_BOT_ID}, "created_at": "time",
                   "updated_at": "time", "issue_url": f"https://api.github.com/repos/{followup.REPO}/issues/7"}
        writes = []
        reads = 0

        def gh(*args, payload=None):
            nonlocal reads
            if args == ("api", f"repos/{followup.REPO}/issues/comments/42"):
                reads += 1
                return json.dumps(comment if reads == 1 or replacement is None else comment | replacement)
            if args == ("api", f"repos/{followup.REPO}/issues/7"):
                return json.dumps(self.issue if issue is None else issue)
            writes.append((args, payload))

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            path = root / "event.json"
            path.write_text(json.dumps(event))
            output, summary = root / "output", root / "summary"
            output.touch()
            summary.touch()
            env = {"GITHUB_EVENT_PATH": str(path), "GITHUB_OUTPUT": str(output), "GITHUB_STEP_SUMMARY": str(summary),
                   "ISSUE_NUMBER": "7", "COMMENT_ID": comment_id, "FACTORY_ALLOWED_AUTHORS": '["allowed"]',
                   "GITHUB_RUN_ATTEMPT": "1", "GITHUB_EVENT_NAME": "workflow_dispatch" if "inputs" in event else "issues"}
            args = ["planner_followup"] + (["--check-retry"] if preflight else [])
            stdout, stderr = StringIO(), StringIO()
            with patch.dict(os.environ, env), patch.object(followup.sys, "argv", args), \
                 patch.object(followup, "gh", side_effect=gh), redirect_stdout(stdout), redirect_stderr(stderr):
                result = followup.cli()
            self.assertEqual(stdout.getvalue(), "")
            self.assertNotIn("DO_NOT_LOG_THIS_SYNTHETIC_TEXT", stderr.getvalue() + summary.read_text() + repr(writes))
            self.assertEqual(stderr.getvalue(), summary.read_text())
            return result, output.read_text(), summary.read_text(), writes

    def test_retry_uses_only_the_reason_and_accepts_a_corrected_plan(self):
        result, output, summary, writes = self.invoke(self.original_event, self.bad_body)
        self.assertEqual((result, output, summary), (0, "", "Planner verification failed: bad_json\n"))
        self.assertEqual(len(writes), 2)
        self.assertIn("DELETE", writes[0][0])
        self.assertTrue(writes[1][0][3].endswith("/dispatches"))
        dispatch = writes[1][1]
        self.assertEqual(dispatch["ref"], "main")
        self.assertEqual(dispatch["inputs"]["reason"], "bad_json")
        retry = {"inputs": dispatch["inputs"], "sender": {"id": followup.ACTION_BOT_ID}}
        self.assertEqual(self.invoke(retry, self.bad_body, preflight=True), (0, "reason=bad_json\n", "", []))
        result, output, summary, writes = self.invoke(retry, self.valid_body)
        self.assertEqual((result, summary, writes), (0, "", []))
        self.assertIn("decision_needed=false\n", output)
        self.assertIn("input_hash=", output)

    def test_second_failure_reports_the_code_and_never_dispatches_again(self):
        dispatch = self.invoke(self.original_event, self.bad_body)[3][1][1]
        retry = {"inputs": dispatch["inputs"], "sender": {"id": followup.ACTION_BOT_ID}}
        result, output, summary, writes = self.invoke(retry, "bad marker")
        self.assertEqual((result, output, summary), (1, "", "Planner verification failed: bad_comment\n"))
        self.assertEqual(len(writes), 4)
        self.assertEqual(writes[1][0][-1], "<!-- factory-plan-failed:v1:bad_comment -->")
        self.assertFalse(any("dispatches" in " ".join(args) or "@" in " ".join(args) for args, _ in writes))

    def test_missing_comment_on_retry_reports_bad_comment_without_deleting(self):
        dispatch = self.invoke(self.original_event, self.bad_body)[3][1][1]
        retry = {"inputs": dispatch["inputs"], "sender": {"id": followup.ACTION_BOT_ID}}
        result, output, summary, writes = self.invoke(retry, None, comment_id="")
        self.assertEqual((result, output, summary), (1, "", "Planner verification failed: bad_comment\n"))
        self.assertEqual(len(writes), 3)
        self.assertEqual(writes[0][0][-1], "<!-- factory-plan-failed:v1:bad_comment -->")

    def test_stale_or_untrusted_retry_does_not_reach_the_model(self):
        dispatch = self.invoke(self.original_event, self.bad_body)[3][1][1]
        retry = {"inputs": dispatch["inputs"], "sender": {"id": followup.ACTION_BOT_ID}}
        for event, issue, reason in (
            (retry, self.issue | {"title": "Changed"}, "issue_changed"),
            (retry, self.issue | {"user": {"login": "outsider"}}, "verification_error"),
            (retry | {"sender": {"id": 1}}, self.issue, "verification_error"),
            (retry | {"inputs": retry["inputs"] | {"aw_context": "{}"}}, self.issue, "verification_error"),
        ):
            with self.subTest(reason=reason):
                self.assertEqual(self.invoke(event, self.bad_body, issue=issue, preflight=True),
                                 (1, "", f"Planner verification failed: {reason}\n", []))

    def test_cleanup_rechecks_comment_identity_before_writing(self):
        for replacement in ({"user": {"id": 1}}, {"created_at": "earlier"},
                            {"issue_url": f"https://api.github.com/repos/{followup.REPO}/issues/8"}):
            with self.subTest(replacement=replacement):
                result, output, summary, writes = self.invoke(self.original_event, self.bad_body, replacement=replacement)
                self.assertEqual((result, output, writes), (1, "", []))
                self.assertIn("unverified_comment", summary)

    def test_followup_rules_distinguish_issue_form_and_recommendation_failures(self):
        sensitive = self.issue | {"body": self.issue["body"].replace("[ ] Data", "[x] Data")}
        malformed = self.issue | {"body": "Missing form"}
        decision = example() | dict(decision_needed=True, question="Which?", options=["One"], recommendation="B")
        for issue, body, reason, retryable in (
            (sensitive, self.valid_body, "sensitive_no_decision", True),
            (malformed, self.valid_body, "bad_form", False),
            (self.issue, comment_body(json.dumps(decision)), "recommendation_letter", True),
        ):
            with self.subTest(reason=reason):
                result, output, summary, writes = self.invoke(self.original_event | {"issue": issue}, body, issue=issue)
                self.assertEqual((result, output, summary),
                                 (0 if retryable else 1, "", f"Planner verification failed: {reason}\n"))
                self.assertEqual(len(writes), 2 if retryable else 1)


class InboxTests(unittest.TestCase):
    repo = "example/test"
    box = {"title": "Decisions", "body": inbox.INBOX_MARKER, "number": 17,
           "user": {"id": 41898282}, "state": "open"}
    issue = {"number": 5, "labels": []}

    def setUp(self):
        self.plan = parse_plan(json.dumps(example() | dict(decision_needed=True, question="Which?",
                               options=["One", "Two"], recommendation="B")))
        self.body = inbox.card_body(self.repo, 5, self.plan, 10)
        self.plan_comment = self.comment(5, 10, "Factory plan (v1)", age=1)
        self.card = self.comment(17, 15, self.body)
        self.link = self.comment(5, 16, inbox.source_body(self.repo, 17, 10, 15))

    def comment(self, number, id_, body, age=0):
        when = (datetime.now(timezone.utc) - timedelta(minutes=age)).isoformat()
        return {"id": id_, "user": {"id": 41898282}, "created_at": when, "updated_at": when,
                "body": body, "issue_url": f"https://api.github.com/repos/{self.repo}/issues/{number}"}

    def test_recover_unpinned_inbox_without_creating_a_second_one(self):
        fake = self.box | {"user": {"id": 6}}
        with patch.object(inbox, "api_pages", return_value=[[fake], [self.box]]), \
             patch.object(inbox, "_gh", side_effect=['{"isPinned":false}', '']) as gh:
            self.assertEqual(inbox.ensure_inbox(self.repo), self.box)
        self.assertEqual(gh.call_args.args, ("issue", "pin", "17", "--repo", self.repo))
        with patch.object(inbox, "api_pages", return_value=[[fake]]), \
             patch.object(inbox, "_gh", side_effect=[json.dumps(self.box), '{"isPinned":false}', '']) as gh:
            self.assertEqual(inbox.ensure_inbox(self.repo), self.box)
            self.assertIn("POST", gh.call_args_list[0].args)
        for issues in ([self.box, self.box], [self.box | {"state": "closed"}]):
            with patch.object(inbox, "api_pages", return_value=[issues]), \
                 patch.object(inbox, "_gh") as gh, self.assertRaises(ValueError):
                inbox.ensure_inbox(self.repo)
            gh.assert_not_called()

    def test_legacy_recovery_probe_is_read_only_even_if_no_inbox_exists(self):
        for issues in ([], [self.box]):
            with patch.object(inbox, "api_pages", return_value=[issues]) as read, patch.object(inbox, "_gh") as gh:
                self.assertEqual(inbox.find_inbox(self.repo), self.box if issues else None)
                read.assert_called_once_with("repos/example/test/issues?state=all&per_page=100")
                gh.assert_not_called()
        self.assertIsNone(inbox.find_card(self.repo, 5, 10, [self.card | {"user": {"id": 8}}]))
        self.assertEqual(inbox.find_card(self.repo, 5, 10, [self.card]), self.card)

    def ensure(self, source, cards):
        return inbox.ensure_card(self.repo, self.box, self.issue, self.plan, 10, [self.plan_comment, *source], cards)

    def test_new_card_has_no_ping_and_can_recover_after_either_write(self):
        self.assertNotIn("@", self.body)
        self.assertIn("👍 Recommendation: B\n", self.body)
        self.assertIn("\nSource: https://github.com/example/test/issues/5#issuecomment-10\n\n"
                      "<!-- factory-decision:v2:10 -->", self.body)
        with patch.object(inbox, "_post", side_effect=[self.card, self.link]) as post:
            self.assertEqual(self.ensure([], []), self.card)
            self.assertEqual([c.kwargs["body"] for c in post.call_args_list], [self.body, self.link["body"]])
        with patch.object(inbox, "_post", return_value=self.link) as post:
            self.assertEqual(self.ensure([], [self.card]), self.card)
            post.assert_called_once_with("repos/example/test/issues/5/comments", body=self.link["body"])
        with patch.object(inbox, "_post") as post:
            self.assertEqual(self.ensure([self.link], [self.card]), self.card)
            post.assert_not_called()

    def test_suspect_card_or_link_never_produces_another_card(self):
        collapsed = self.card | {"body": "✅ Decided: B (2026-01-03)\n\n<!-- factory-decision:v2:10 -->",
                                 "updated_at": self.link["created_at"]}
        with patch.object(inbox, "_post") as post:
            self.assertEqual(self.ensure([self.link], [collapsed]), collapsed)
            for source, cards in (
                ([], [collapsed]), ([], [self.card | {"updated_at": "later"}]), ([self.link], []),
                ([self.link | {"updated_at": "later"}], [self.card]), ([], [self.card, self.card]),
                ([self.link | {"id": 14}], [self.card]), ([], [self.card | {"id": 9}]),
                ([self.link], [collapsed | {"updated_at": self.plan_comment["created_at"]}]),
                ([self.link | {"body": self.link["body"].replace("#issuecomment-15", "#issuecomment-55")}], [self.card]),
                ([], [self.card | {"body": self.body.replace("Which?", "Altered?")}]),
                ([self.comment(5, 16, "<!-- factory-decision:v2:10 -->")], []),
            ):
                with self.subTest(source=source, cards=cards), self.assertRaises(ValueError):
                    self.ensure(source, cards)
            post.assert_not_called()

    def test_only_pristine_unanswered_command_brief_can_migrate(self):
        body = inbox.legacy_command_body(self.plan, 10)
        legacy = self.comment(5, 12, body, age=0.5)
        with patch.object(inbox, "_post", side_effect=[self.card, self.link]) as post:
            self.assertEqual(self.ensure([legacy], []), self.card)
            self.assertEqual(post.call_count, 2)
        reply = self.comment(5, 13, "/approve", age=0.25) | {"user": {"login": "kivarsha"}}
        with patch.object(inbox, "_post") as post:
            for entries in ([legacy, reply], [legacy | {"updated_at": "later"}],
                            [legacy | {"body": decision_brief(self.plan, 10)}], [legacy, legacy]):
                with self.subTest(entries=entries), self.assertRaises(ValueError):
                    self.ensure(entries, [])
            post.assert_not_called()

    def test_interrupted_legacy_migration_recovers_only_a_post_card_reply(self):
        legacy = self.comment(5, 12, inbox.legacy_command_body(self.plan, 10), age=0.5)
        with patch.object(inbox, "_post", side_effect=[self.card, OSError("source link failed")]):
            with self.assertRaises(OSError):
                self.ensure([legacy], [])
        for command in ("/hold", "/decide A"):
            reply = self.comment(5, 16, command) | {"user": {"login": "kivarsha"}}
            new_link = self.comment(5, 17, self.link["body"])
            with self.subTest(command=command), patch.object(inbox, "_post", return_value=new_link) as post:
                self.assertEqual(self.ensure([legacy, reply], [self.card]), self.card)
                post.assert_called_once_with("repos/example/test/issues/5/comments", body=self.link["body"])
        early = self.comment(5, 13, "/approve", age=0.25) | {"user": {"login": "kivarsha"}}
        with patch.object(inbox, "_post") as post, self.assertRaises(ValueError):
            self.ensure([legacy, early], [self.card])
        post.assert_not_called()

    def test_single_delayed_batch_and_immediate_urgent_notice(self):
        other = self.issue | {"number": 6}
        young = self.comment(17, 18, self.body)
        old = self.comment(17, 15, self.body, age=31)
        with patch.object(inbox, "_post") as post:
            inbox.notify(self.repo, self.box, [(other, young)], [])
            post.assert_not_called()
            waiting = [(other, young), (self.issue, old)]
            inbox.notify(self.repo, self.box, waiting, [])
            post.assert_called_once()
            notice = self.comment(17, 19, post.call_args.kwargs["body"])
            self.assertEqual(notice["body"].count("@kivarsha"), 1)
            self.assertIn("issues/17#issuecomment-18", notice["body"])
            self.assertIn("issues/17#issuecomment-15", notice["body"])
            inbox.notify(self.repo, self.box, waiting, [notice])
            self.assertEqual(post.call_count, 1)
            for label in ("urgent", "blocking"):
                inbox.notify(self.repo, self.box, [(other | {"labels": [{"name": label}]}, young)], [])
            self.assertEqual(post.call_count, 3)


if __name__ == "__main__":
    unittest.main()
