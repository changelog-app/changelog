import ast
import contextlib
from datetime import datetime, timedelta, timezone
import io
import os
import unittest
from unittest.mock import Mock, patch

from scripts.factory import capability_probes as probes
from scripts.factory import health_cards, tick
from scripts.factory.decision_inbox import BOT_ID, INBOX_MARKER
from tests.test_assignment_isolation import WORKFLOWS, load_workflow


NOW = datetime(2026, 6, 1, tzinfo=timezone.utc)


class Inbox:
    now = NOW

    def __init__(self):
        self.issue = {"number": 79, "user": {"id": BOT_ID}, "state": "open", "title": "Decisions",
                      "body": INBOX_MARKER}
        self.cards = []
        self.edits = 0

    def pages(self, path):
        assert path == "issues/79/comments"
        return iter(self.cards)

    def call(self, path, method="GET", body=None):
        if (method, path) == ("GET", "issues/79"):
            return self.issue
        if (method, path) == ("POST", "issues/79/comments"):
            self.cards.append({"id": len(self.cards) + 1, "user": {"id": BOT_ID}, **body})
        elif method == "PATCH":
            assert path == f"issues/comments/{self.cards[-1]['id']}"
            self.edits += 1
            self.cards[-1].update(body)
        else:
            raise AssertionError((method, path))


class HealthCardTests(unittest.TestCase):
    def test_stall_format_retry_and_new_incident_after_progress(self):
        api = Inbox()
        tick.publish_stall(api, 7, NOW, tick.ASSIGNED)
        tick.publish_stall(api, 7, NOW, tick.ASSIGNED)
        self.assertEqual(len(api.cards), 1)
        self.assertEqual(api.cards[0]["body"], "@kivarsha No progress on #7.\n\n"
                         "Stalled since: 2026-06-01T00:00:00Z\n\n"
                         "Tried: Checked the assignment and searched for a linked pull request.\n\n"
                         "<!-- factory-health:v1:stall:7:2026-06-01T00:00:00Z -->")
        tick.publish_stall(api, 7, NOW + timedelta(hours=5), tick.ASSIGNED)
        self.assertEqual(len(api.cards), 2)

    def test_probe_edits_until_recovery_then_files_new_card(self):
        api = Inbox()
        def sample(status):
            health_cards.publish_probe(api, "owner-pat", status)

        sample("healthy")
        self.assertFalse(api.cards)
        sample("expiring")
        api.now += timedelta(days=1)
        sample("expiring")
        self.assertEqual(api.edits, 0)
        sample("failed")
        self.assertIn("Stalled since: 2026-06-01T00:00:00Z", api.cards[0]["body"])
        self.assertIn("Tried: Checked the expiry header and assignment access.", api.cards[0]["body"])
        sample("healthy")
        sample("healthy")
        self.assertEqual(api.edits, 2)
        self.assertEqual(len(api.cards), 1)
        sample("unknown")
        self.assertEqual(len(api.cards), 2)

    def test_health_card_mentions_configured_owner(self):
        api = Inbox()
        with patch.dict(os.environ, FACTORY_OWNER_LOGIN="Factory-Lead"):
            health_cards.publish_probe(api, "owner-pat", "failed")
        self.assertTrue(api.cards[0]["body"].startswith("@factory-lead "))

    def test_untrusted_marker_does_not_silence_alert_and_invalid_input_cannot_publish(self):
        api = Inbox()
        health_cards.publish_probe(api, "factory-app", "failed")
        api.cards[0]["user"] = {"id": 5}
        health_cards.publish_probe(api, "factory-app", "failed")
        self.assertEqual(len(api.cards), 2)
        with self.assertRaises(ValueError):
            health_cards.publish_probe(api, "factory-app", "arbitrary diagnostic")
        api.issue["user"] = {"id": 5}
        with self.assertRaises(ValueError):
            health_cards.publish_probe(api, "checks-app", "failed")
        self.assertEqual(len(api.cards), 2)


class CapabilityTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        steps = load_workflow(WORKFLOWS / "factory-assign.yml")["jobs"]["assign"]["steps"]
        script = ast.parse(next(s["run"] for s in steps if s.get("id") == "pat"))
        script.body = [n for n in script.body if isinstance(n, (ast.Import, ast.ImportFrom, ast.FunctionDef))]
        cls.inline = {}
        exec(compile(script, "isolated-pat-step", "exec"), cls.inline)

    def pat(self, expiry, *, owner=42, writable=True, actors=True, more=False):
        access = {"viewerPermission": "ADMIN", "issue": {"viewerCanUpdate": writable},
                  "suggestedActors": {"nodes": [{"__typename": "Bot", "login": "copilot-swe-agent"}] if actors else [],
                                      "pageInfo": {"hasNextPage": more}}}
        principal = {"type": "User", "login": "factory-lead", "id": 42}
        request = Mock(side_effect=[(principal | {"id": owner}, expiry), (principal, None),
                                    ({"data": {"repository": access}}, None)])
        with patch.dict(self.inline, request=request), patch.dict(os.environ, GITHUB_REPOSITORY="sample/repo",
                                                                  FACTORY_OWNER_LOGIN="Factory-Lead"):
            result = self.inline["probe"](NOW)
        if owner == 42:
            method, path, body = request.call_args.args
            self.assertEqual((method, path), ("POST", "/graphql"))
            self.assertNotIn("mutation", body)
        return result

    def test_expiry_warns_at_fourteen_days_inclusive(self):
        edge = NOW + timedelta(days=14)
        self.assertEqual(self.pat((edge + timedelta(seconds=1)).isoformat()), "healthy")
        self.assertEqual(self.pat(edge.strftime("%Y-%m-%d %H:%M:%S UTC")), "expiring")
        self.assertEqual(self.pat(NOW.isoformat()), "failed")
        for missing in (None, "synthetic bad header", edge.replace(tzinfo=None).isoformat()):
            self.assertEqual(self.pat(missing), "unknown")

    def test_valid_expiry_alone_does_not_prove_access(self):
        expiry = (NOW + timedelta(days=30)).isoformat()
        for args in ({"owner": 41}, {"writable": False}, {"actors": False}):
            self.assertEqual(self.pat(expiry, **args), "failed")
        self.assertEqual(self.pat(expiry, actors=False, more=True), "unknown")

    def test_model_discovery_never_calls_inference_or_prints_service_reply(self):
        with patch.dict(os.environ, COPILOT_GITHUB_TOKEN="synthetic"), patch.object(
            probes, "get", return_value={"data": [{"id": "synthetic-model"}]}
        ) as get:
            self.assertEqual(probes.copilot(), "healthy")
            get.assert_called_once_with("api.business.githubcopilot.com", "/models", "synthetic")
            get.side_effect = ValueError("private diagnostic")
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                probes.main(["copilot"])
            self.assertEqual(output.getvalue(), "status=failed\n")

    def test_credit_status_requires_one_actual_guardrail_result(self):
        def result(names):
            return probes.credit_result([{"name": "activation", "conclusion": "success",
                                          "steps": [{"name": n, "conclusion": "success"} for n in names]}])
        healthy = "Confirm under-budget planner admission"
        blocked = "Confirm blocked planner admission"
        self.assertEqual(result([healthy]), "healthy")
        self.assertEqual(result([blocked]), "blocked")
        self.assertEqual(result(["Confirm unavailable planner credit guardrail"]), "failed")
        self.assertEqual(result(["Check daily workflow token guardrail"]), "unknown")
        self.assertEqual(result([healthy, blocked]), "unknown")

    def test_credit_poll_checks_origin_and_attempt_and_skips_nonadmissions(self):
        run = {"path": ".github/workflows/factory-planner.lock.yml", "head_repository": {"full_name": "sample/repo"},
               "head_branch": "main", "event": "issues", "id": 20, "run_attempt": 2}
        rows = [{"name": "activation", "conclusion": "skipped"}]
        with patch.dict(os.environ, GH_TOKEN="synthetic", GITHUB_REPOSITORY="sample/repo"), patch.object(
            probes, "get", side_effect=[{"workflow_runs": [run, run | {"head_branch": "other"}]},
                                        {"total_count": 1, "jobs": rows}]
        ) as get:
            self.assertEqual(probes.credits(NOW), "unknown")
            self.assertEqual(get.call_count, 2)
            self.assertIn("event=issues", get.call_args_list[0].args[1])
            self.assertIn("created=", get.call_args_list[0].args[1])
            self.assertEqual(get.call_args.args[1], "/repos/sample/repo/actions/runs/20/attempts/2/jobs?per_page=100")
