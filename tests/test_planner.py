from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
import json
import os
from datetime import datetime, timedelta, timezone
from pathlib import Path
import re
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from scripts.factory import decided
from scripts.factory import planner_followup as followup
from scripts.factory import planner_recovery as recovery
from scripts.factory import upcoming
from scripts.factory.planner import (
    OWNER_DECISIONS, InvalidPlan, PlanReason, admitted, admitted_issue, check_files, check_plan, owes_question, parse_comment, parse_plan,
    sensitive_areas,
    recommendation_letter,
)
from scripts.factory.decisions import card_body
from scripts.factory.planner_followup import published_plan
from tests.factory_fixtures import REPO
from tests.test_assignment_isolation import load_workflow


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
    def test_compiled_planner_cannot_activate_inference_without_admission(self):
        from tests.test_assignment_isolation import WORKFLOWS, load_workflow

        jobs = load_workflow(WORKFLOWS / "factory-planner.lock.yml")["jobs"]
        self.assertIn("activation", jobs["agent"]["needs"])
        self.assertNotIn("always()", jobs["agent"]["if"])
        self.assertIn("needs.agent.result != 'skipped'", jobs["safe_outputs"]["if"])
        self.assertIn("needs.agent.result != 'skipped'", jobs["detection"]["if"])
        self.assertIn("needs.detection.result == 'success'", jobs["route"]["if"])
        dedupe = jobs["deduplicate"]
        self.assertIn("needs.pre_activation.outputs.activated == 'true'", dedupe["if"])
        self.assertTrue(jobs["activation"]["if"].strip().endswith("&& (needs.deduplicate.outputs.admit == 'true')"))
        self.assertEqual(dedupe["environment"], "factory")
        self.assertEqual(dedupe["permissions"], {"contents": "read", "issues": "read"})
        self.assertNotIn("COPILOT_GITHUB_TOKEN", json.dumps(dedupe))

    def test_a_plan_posted_by_an_agent_that_then_failed_is_routed(self):
        # #938 (2026-12-31): posted four seconds before the time was over. Nothing checked or labeled it.
        from tests.test_assignment_isolation import WORKFLOWS

        rule = load_workflow(WORKFLOWS / "factory-planner.lock.yml")["jobs"]["route"]["if"].strip("${} ")
        self.assertIn("!cancelled()", rule)  # Without it GitHub skips the job when any job before it failed.
        for agent, comment, scan, posted, routed in (
                ("failure", "11", "success", "success", True), ("success", "11", "success", "success", True),
                ("success", "", "success", "success", True),  # No plan: its code goes into the retry.
                ("failure", "", "success", "success", False), ("failure", "11", "failure", "skipped", False),
                ("skipped", "", "skipped", "skipped", False)):
            said = {"needs.agent.result": agent, "needs.detection.result": scan, "needs.safe_outputs.result": posted,
                    "needs.detection.outputs.detection_success": "true" if scan == "success" else "",
                    "needs.safe_outputs.outputs.comment_id": comment}
            with self.subTest(agent=agent, comment=comment, scan=scan):
                python = re.sub(r"needs\.[\w.]+", lambda m: repr(said[m[0]]), rule.replace("!cancelled()", "True"))
                self.assertIs(eval(python.replace("&&", "and").replace("||", "or")), routed)

    def test_the_time_the_planner_has_fits_everything_that_counts_on_it(self):
        from scripts import mac_builder
        from tests.test_assignment_isolation import WORKFLOWS

        agent = load_workflow(WORKFLOWS / "factory-planner.lock.yml")["jobs"]["agent"]
        minutes = next(step["timeout-minutes"] for step in agent["steps"] if step.get("id") == "agentic_execution")
        self.assertIn(f"This run ends after {minutes} minutes", (WORKFLOWS / "factory-planner.md").read_text())
        self.assertGreaterEqual(agent["timeout-minutes"], minutes + 10)  # What it wrote is saved after its time is over.
        self.assertGreaterEqual(mac_builder.PLANNING, timedelta(minutes=minutes + 15))

    def test_both_identities_must_be_explicitly_allowed(self):
        allowed = frozenset({"kivarsha", "trusted-collaborator"})
        self.assertTrue(admitted("KIVARSHA", "trusted-collaborator", allowed))
        self.assertFalse(admitted("outsider", "kivarsha", allowed))
        self.assertFalse(admitted("kivarsha", "outsider", allowed))
        self.assertFalse(admitted("kivarsha", "kivarsha", frozenset()))
        self.assertFalse(admitted("kivarsha", "kivarsha", frozenset({"kivarsha", ""})))

    def test_an_old_agent_qa_finding_is_never_planned_again(self):
        from scripts.factory.canary import CONTEXT_BOT, planner_output

        issue = {"user": {"login": "github-actions[bot]", "id": CONTEXT_BOT, "type": "Bot"}, "title": "QA: Bottle",
                 "body": "### Problem", "labels": [{"name": "factory:qa"}]}
        for actor in ("github-actions[bot]", "kivarsha"):
            self.assertFalse(admitted_issue(actor, issue, frozenset({"kivarsha"})))
        out = StringIO()
        self.assertEqual((planner_output(issue, out), out.getvalue()), (1, ""))


@patch.dict(os.environ, {"GITHUB_REPOSITORY": REPO})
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

    def test_owner_class_boxes_force_a_decision_authentication_alone_does_not(self):
        # Owner 2026-12-22 23:50Z: the factory decides auth; privacy and money stay owner classes.
        form = ("### Problem\nx\n### Desired outcome\nx\n### Acceptance criteria\nx\n"
                "### Sensitive areas\n- [ ] Data or privacy\n- [ ] Money or billing\n"
                "- [ ] Authentication or authorization\n")
        plan = parse_plan(json.dumps(example()))
        self.assertFalse(owes_question(plan, form))
        for area, ask in (("Data or privacy", True), ("Money or billing", True), ("Authentication or authorization", False)):
            with self.subTest(area=area):
                checked = form.replace(f"[ ] {area}", f"[x] {area}")
                self.assertIs(owes_question(plan, checked), ask)
                self.assertEqual(sensitive_areas(checked), {area})
        both = form.replace("[ ] Authentication", "[x] Authentication").replace("[ ] Data", "[x] Data")
        self.assertTrue(owes_question(plan, both))
        with self.assertRaisesRegex(InvalidPlan, "^bad_form$"):
            owes_question(plan, form.replace("### Sensitive areas", "### Other"))

    def test_valid_routine_and_decision_plans(self):
        plan = parse_plan(json.dumps(example()))
        self.assertFalse(plan.decision_needed)
        decision = example()
        decision.update(decision_needed=True, question="Which option?", options=["Option A", "Option B"], recommendation="Choose A")
        plan = parse_plan(json.dumps(decision))
        self.assertEqual(plan.options, ("Option A", "Option B"))
        self.assertTrue(plan.decision_needed)
        card = card_body(plan, 42)
        self.assertEqual(card.splitlines()[0], "Which option?")  # No @ (owner 2026-12-23): reminder after 24 h.
        self.assertIn("A. Option A\nB. Option B\nRecommendation: A\n\nReply here with a letter, `ok` for the "
                      "recommendation, or your own words.", card)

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
            (decision | {"context": "Mail @owner"}, PlanReason.DECISION_AT_SIGN),
            (decision | {"context": "one\ntwo\nthree\nfour\nfive"}, PlanReason.DECISION_CONTEXT),
            (decision | {"context": "word " * 91}, PlanReason.DECISION_CONTEXT),
            (example() | {"context": "Why"}, PlanReason.BAD_DECISION),
            (decision | {"options": ["@all"]}, PlanReason.DECISION_AT_SIGN),
            (decision | {"options": ["Two\nlines"]}, PlanReason.DECISION_MULTILINE),
            (decision | {"options": ["B. Later"]}, PlanReason.OPTION_LABEL),
            (example() | {"options": ["Option A"]}, PlanReason.BAD_DECISION),
            (decision | {"options": ["A", "B", "C", "D"]}, PlanReason.BAD_FIELD),
            (decision | {"options": ["word " * 110]}, PlanReason.DECISION_TOO_LONG),
            (example() | {"decision_needed": 1}, PlanReason.BAD_FIELD),
            (example() | {"risk": []}, PlanReason.BAD_FIELD),
            (example() | {"test": "x" * 4001}, PlanReason.FIELD_TOO_LONG),
        ):
            with self.subTest(reason=reason), self.assertRaises(InvalidPlan) as error:
                parse_plan(json.dumps(item))
            self.assertIs(error.exception.reason, reason)
        # Owner 2026-12-22: high risk alone no longer asks; the factory decides.
        self.assertFalse(parse_plan(json.dumps(example() | {"risk": "high"})).decision_needed)

    def test_only_owner_classes_become_cards_and_the_factory_decides_details(self):
        # Owner 2026-12-15: 13 cards in one burst (#276–#289), 8 of them engineering detail or sequencing.
        # Owner 2026-12-22: narrower still; design, UX and architecture are the factory's.
        decision = example() | dict(decision_needed=True, question="Which?", options=["One", "Two"], recommendation="A",
                                    context="What it builds.\nWhat each option changes.")
        examples = {"product": "Add a sleep tracker area?", "privacy": "Keep entries on this phone only?",
                    "money": "Pay for the Supabase Pro plan?", "health-wording": "Say 'feed' or 'meal'?",
                    "irreversible-data": "Drop the old journal format?", "rigor": "Skip UI tests for widgets?",
                    "reversal": "Undo the iOS 27 minimum?"}
        self.assertEqual(set(examples), set(OWNER_DECISIONS))
        for kind, question in examples.items():
            with self.subTest(kind=kind):
                plan = parse_plan(json.dumps(decision | {"decision_class": kind, "question": question}))
                check_plan(plan, FollowupTests.issue["body"])
                self.assertTrue(plan.decision_needed)
        detail = decision | {"decision_class": "engineering", "question": "Retry the upload 3 or 5 times?"}
        with self.assertRaises(InvalidPlan) as error:
            parse_plan(json.dumps(detail))
        self.assertIs(error.exception.reason, PlanReason.PLANNER_DECIDES)
        with self.assertRaises(InvalidPlan) as error:  # New plans must name the class.
            check_plan(parse_plan(json.dumps(decision)), FollowupTests.issue["body"])
        self.assertIs(error.exception.reason, PlanReason.PLANNER_DECIDES)
        retired = parse_plan(json.dumps(decision | {"decision_class": "architecture"}))  # Published before 2026-12-22.
        for plan, reason in ((retired, PlanReason.PLANNER_DECIDES),
                             (parse_plan(json.dumps(decision | {"decision_class": "privacy", "context": ""})),
                              PlanReason.DECISION_CONTEXT)):
            with self.assertRaises(InvalidPlan) as error:
                check_plan(plan, FollowupTests.issue["body"])
            self.assertIs(error.exception.reason, reason)
        decided = example() | {"decision_class": "", "architecture": "Decided by factory: 3 retries (ADR 0013, retry cap)."}
        self.assertFalse(parse_plan(json.dumps(decided)).decision_needed)
        self.assertIs(parse_plan(json.dumps(decision)).decision_needed, True)  # Published before the class existed.

    def test_prompt_word_limit_fits_the_published_brief(self):
        data = example()
        data.update(decision_needed=True, question="word " * 105 + "question?", context="word " * 90,
                    options=["One", "Two", "Three"], recommendation="One")
        card = card_body(parse_plan(json.dumps(data)), 42)
        # Ask + options + recommendation 110, context 90, plus mention, labels, reply line and marker.
        self.assertLessEqual(len(card.split()), 110 + 90 + 25)
        data["question"] = "word " * 106 + "question?"  # 111 words.
        with self.assertRaises(InvalidPlan) as error:
            parse_plan(json.dumps(data))
        self.assertIs(error.exception.reason, PlanReason.DECISION_TOO_LONG)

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
                            '*dependencies*) cat "$FIXTURE_ROOT/blockers.json" ;; *) cat "$FIXTURE_ROOT/issue.json" ;; esac\n')
            mock.chmod(0o755)
            output = root / "output"
            env = os.environ | {"PATH": f"{root}:{os.environ['PATH']}", "FIXTURE_ROOT": str(root),
                                "GH_REPO": REPO, "ISSUE_NUMBER": "7", "GITHUB_OUTPUT": str(output)}
            comments = root / "comments.json"
            issue = root / "issue.json"

            def admit():
                output.write_text("")
                result = subprocess.run(["bash", "-e", "-o", "pipefail", "-c", script], env=env, capture_output=True)
                return result.returncode, output.read_text()

            issue.write_text('{"state":"open","labels":[]}')
            comments.write_text("[[]]")
            blockers = root / "blockers.json"
            blockers.write_text("[[]]")
            self.assertEqual(admit(), (0, "admit=true\n"))
            # Owner 2026-12-28: a blocker holds the build, not the plan. Only its own design holds that, until it merged.
            for state, label, admitted in (("open", "plan:posted", "true"), ("closed", "factory:design", "true"),
                                           ("open", "factory:design", "false")):
                blockers.write_text(json.dumps([[{"state": state, "labels": [{"name": label}]}]]))
                self.assertEqual(admit(), (0, f"admit={admitted}\n"))
            blockers.write_text("[[]]")
            # Revived shelved idea (owner 2026-12-22): its retired plan no longer counts.
            from scripts.factory.parking import retired
            comments.write_text(json.dumps([[{"user": {"id": 41898282}, "body": retired(
                "Factory plan (v1): x\n\n<!-- factory-decision:v3:1:abc -->")}]]))
            self.assertEqual(admit(), (0, "admit=true\n"))
            # A refusal skips planning without a red run (#358, #360).
            for body in ("Factory plan (v1)", "<!-- factory-decision:v2:42 -->", "<!-- factory-inbox:v1:42:79:43 -->"):
                comments.write_text(json.dumps([[{"user": {"id": 41898282}, "body": body}]]))
                self.assertEqual(admit(), (0, "admit=false\n"))
            comments.write_text("[[]]")
            for labels in ('{"state":"open","labels":[{"name":"factory:plan-failed"}]}',
                           '{"state":"closed","labels":[]}', '{"state":"open","labels":[{"name":"shelved"}]}'):
                issue.write_text(labels)
                self.assertEqual(admit(), (0, "admit=false\n"))
            issue.write_text("not json")
            self.assertNotEqual(admit()[0], 0)

    def test_needs_design_is_an_optional_boolean(self):
        self.assertIs(parse_plan(json.dumps(example())).needs_design, False)  # Published before the flag existed.
        self.assertIs(parse_plan(json.dumps(example() | {"needs_design": True})).needs_design, True)
        for value in ("true", 1, None):
            with self.subTest(value=value), self.assertRaises(InvalidPlan) as error:
                parse_plan(json.dumps(example() | {"needs_design": value}))
            self.assertEqual(error.exception.reason, PlanReason.BAD_FIELD)

    def test_design_shots_map_approved_mockups_to_named_screenshots(self):
        # Coordinator 2026-12-21: #541 built #528's sparse and long-gap states off the approved mockups.
        from scripts.factory.planner import check_design
        mockup = "docs/design/mockups/feed-estimate/long-light.png"
        plan = parse_plan(json.dumps(example() | {"design_shots": {mockup: "estimate-light-details-long"}}))
        self.assertEqual(plan.design_shots, ((mockup, "estimate-light-details-long"),))
        check_design(plan, True, [mockup])
        check_design(parse_plan(json.dumps(example())), False)  # No approved design: nothing to map.
        for shots in ({"docs/design/mockups/baseline/x.png": "a"}, {"App/x.png": "a"}, {mockup: "Bad Name"},
                      {mockup: "a", "docs/design/mockups/feed-estimate/long-night.png": "a"}, [mockup], {mockup: 1},
                      {f"docs/design/mockups/t/m{i}.png": f"s{i}" for i in range(17)}):
            with self.subTest(shots=shots), self.assertRaises(InvalidPlan) as error:
                parse_plan(json.dumps(example() | {"design_shots": shots}))
            self.assertEqual(error.exception.reason, PlanReason.DESIGN_SHOTS)
        for approved, required, shots in ((True, [], {}), (True, [mockup, "docs/design/mockups/feed-estimate/long-night.png"],
                                                          {mockup: "a"}),
                                          (False, [], {"docs/design/mockups/feed-estimate/gone-light.png": "a"})):
            with self.subTest(required=required, shots=shots), self.assertRaises(InvalidPlan) as error:
                check_design(parse_plan(json.dumps(example() | {"design_shots": shots})), approved, required)
            self.assertEqual(error.exception.reason, PlanReason.DESIGN_SHOTS)
        with tempfile.TemporaryDirectory() as root:  # The controller's checkout: on Git's list, picture left out.
            subprocess.run(["git", "init", "-q", root], check=True)
            (Path(root) / mockup).parent.mkdir(parents=True)
            for name in (mockup, mockup.replace("light", "night")):
                (Path(root) / name).touch()
            subprocess.run(["git", "-C", root, "add", mockup], check=True)
            (Path(root) / mockup).unlink()
            check_design(plan, True, [mockup], root)
            with self.assertRaises(InvalidPlan):
                check_design(parse_plan(json.dumps(example() | {"design_shots": {mockup.replace("light", "night"): "a"}})),
                             False, root=root)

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
            "issue_url": f"https://api.github.com/repos/{REPO}/issues/1",
        }
        self.assertFalse(published_plan(comment, 1).decision_needed)
        for invalid in (
            comment | {"user": {"id": 1}},
            comment | {"updated_at": "later"},
            comment | {"issue_url": f"https://api.github.com/repos/{REPO}/issues/2"},
            comment | {"issue_url": f"https://api.github.com/repos/{REPO}-other/issues/1"},
        ):
            with self.subTest(invalid=invalid), self.assertRaisesRegex(InvalidPlan, "^unverified_comment$"):
                published_plan(invalid, 1)


@patch.dict(os.environ, {"GITHUB_REPOSITORY": REPO})
class FollowupTests(unittest.TestCase):
    issue = {
        "number": 7, "state": "open", "title": "Synthetic idea", "user": {"login": "allowed"},
        "body": ("### Problem\nx\n### Desired outcome\nx\n### Acceptance criteria\nx\n"
                 "### Sensitive areas\n- [ ] Data or privacy\n- [ ] Money or billing\n"
                 "- [ ] Authentication or authorization\n"),
    }
    original_event = {"issue": issue, "sender": {"login": "allowed"}}
    bad_body = comment_body("DO_NOT_LOG_THIS_SYNTHETIC_TEXT")
    valid_body = comment_body(json.dumps(example()))

    def invoke(self, event, body, *, issue=None, replacement=None, preflight=False, comment_id="42", spent=0):
        comment = {"body": body, "user": {"id": followup.ACTION_BOT_ID}, "created_at": "2026-01-05T00:00:00Z",
                   "updated_at": "2026-01-05T00:00:00Z", "issue_url": f"https://api.github.com/repos/{REPO}/issues/7"}
        issue = self.issue if issue is None else issue
        markers = [{"user": {"id": followup.ACTION_BOT_ID}, "body": f"{recovery.PREFIX}{n}:{':'.join(followup.revision(issue))} -->"}
                   for n in range(1, spent + 1)]
        writes, reads = [], 0

        def api(path, paginate=False):
            nonlocal reads
            if path == f"repos/{REPO}/issues/comments/42":
                reads += 1
                return comment if reads == 1 or replacement is None else comment | replacement
            if path == f"repos/{REPO}/issues/7":
                return issue
            self.assertEqual((path, paginate), (f"repos/{REPO}/issues/7/comments?per_page=100", True))
            return markers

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
                 patch.object(followup, "api", side_effect=api), \
                 patch.object(followup, "run", side_effect=lambda *a: writes.append((a[-1], None))), \
                 patch.object(followup, "write_json", side_effect=lambda p, m, b: writes.append((p, b))), \
                 redirect_stdout(stdout), redirect_stderr(stderr):
                result = followup.cli()
            self.assertEqual(stdout.getvalue(), "")
            self.assertNotIn("DO_NOT_LOG_THIS_SYNTHETIC_TEXT", stderr.getvalue() + summary.read_text() + repr(writes))
            self.assertEqual(stderr.getvalue(), summary.read_text())
            return result, output.read_text(), summary.read_text(), writes

    def retry_event(self):
        dispatch = self.invoke(self.original_event, self.bad_body)[3][-1][1]
        return {"inputs": dispatch["inputs"], "sender": {"id": followup.ACTION_BOT_ID}}

    def test_failure_spends_one_marker_and_the_retry_accepts_a_corrected_plan(self):
        result, output, summary, writes = self.invoke(self.original_event, self.bad_body)
        self.assertEqual((result, output, summary), (1, "", "Planner verification failed: bad_json\n"))
        self.assertEqual([path for path, _ in writes], [f"repos/{REPO}/issues/comments/42", f"repos/{REPO}/issues/7/comments",
                                                       f"repos/{REPO}/{recovery.WORKFLOW}/dispatches"])
        self.assertEqual(writes[1][1]["body"], f"{recovery.PREFIX}1:{':'.join(followup.revision(self.issue))} -->")
        self.assertEqual((writes[2][1]["ref"], writes[2][1]["inputs"]["reason"]), ("main", "bad_json"))
        retry = self.retry_event()
        self.assertEqual(self.invoke(retry, self.bad_body, preflight=True), (0, "reason=bad_json\n", "", []))
        missing = retry | {"inputs": retry["inputs"] | {"reason": "missing_plan"}}
        self.assertEqual(self.invoke(missing, self.bad_body, preflight=True), (0, "reason=\n", "", []))
        result, output, summary, writes = self.invoke(retry, self.valid_body)
        self.assertEqual((result, summary, writes), (0, "", []))
        self.assertIn("decision_needed=false\n", output)
        self.assertIn("input_hash=", output)

    def test_a_plan_with_a_file_the_builder_may_not_change_is_made_again(self):
        # #798 named two; #838 changed one, and its finished build was refused after 110 minutes.
        def plan(line):
            return self.valid_body.replace("\n", f"\n{line}\n", 1)
        for path in (".github/agent-qa/areas.json", ".github/mac-builder/prompt.md", "scripts/factory/flow.py", ".gitignore"):
            with self.subTest(path):
                writes = self.invoke(self.original_event, plan(f"- `App/Today.swift`, `{path}`"))[3]
                self.assertEqual(writes[-1][1]["inputs"]["reason"], "builder_files")
        retry = {"inputs": writes[-1][1]["inputs"], "sender": {"id": followup.ACTION_BOT_ID}}
        output = self.invoke(retry, self.bad_body, preflight=True)[1]
        self.assertIn("under .github/ or scripts/factory/", output)
        self.assertEqual((output.count("\n"), "`" in output), (1, False))  # The prompt has it between backticks.
        for line in ("- `App/Today.swift`, `scripts/screenshot-sets/today.json`",
                     "By a person, in a separate pull request: .github/workflows/ci.yml, a longer limit."):
            with self.subTest(line):
                self.assertEqual(self.invoke(self.original_event, plan(line))[::3], (0, []))
        # A repair of a red `main` that needs one goes to a person as a whole: `assignment.failing` reads it from the plan.
        check_files(self.issue | {"user": {"id": 368122559}, "body": "<!-- factory-main-red:"}, plan("`.github/workflows/ci.yml`"))

    def test_small_idea_leaves_the_critic_out_without_a_flag(self):
        def critic(line, plan=None, issue=None):
            body = comment_body(json.dumps(example() | (plan or {}))).replace("\n", f"\nCritic (plan-critic): {line}\n", 1)
            issue = self.issue | (issue or {})
            result, output, _, _ = self.invoke({"issue": issue, "sender": {"login": "allowed"}}, body, issue=issue)
            self.assertEqual(result, 0)
            return output.split("critic=")[1]

        short = "not run, small idea: one label on Today"
        sign_in = {"body": self.issue["body"].replace("[ ] Authentication", "[x] Authentication")}
        self.assertEqual(critic(short), "ok\n")
        self.assertEqual(critic("unavailable"), "skipped\n")
        self.assertEqual(critic(short, plan={"risk": "medium"}), "skipped\n")
        self.assertEqual(critic(short, issue=sign_in), "skipped\n")
        self.assertEqual(critic("no must-fix", issue=sign_in), "ok\n")

    def test_ui_change_without_design_defers_to_the_designer(self):
        # Owner 2026-12-21 (ADR 0020): design rounds first; no input marker or plan:posted, so it plans again later.
        body = comment_body(json.dumps(example() | {"needs_design": True}))
        result, output, summary, writes = self.invoke(self.original_event, body)
        self.assertEqual((result, summary), (0, ""))
        self.assertIn("decision_needed=false\n", output)
        self.assertNotIn("input_hash=", output)
        self.assertEqual([path for path, _ in writes], [f"repos/{REPO}/issues/comments/42", f"repos/{REPO}/issues/7/labels"])
        self.assertTrue(writes[0][1]["body"].startswith("Design first."))
        self.assertTrue(writes[0][1]["body"].endswith(followup.DESIGN_FIRST))
        self.assertNotIn("Factory plan (v1)", writes[0][1]["body"])
        self.assertIn("Support keyboard navigation.", writes[0][1]["body"])
        self.assertEqual(writes[1][1], {"labels": ["design:needed"]})
        approved = self.issue | {"labels": [{"name": "design:approved"}]}  # After the design merged: plan normally.
        mockup = "docs/design/mockups/feed-estimate/long-light.png"
        shots = comment_body(json.dumps(example() | {"needs_design": True, "design_shots": {mockup: "estimate-light-long"}}))
        with patch("scripts.factory.design.approved_mockups", return_value=[mockup]):
            result, output, _, writes = self.invoke(self.original_event, shots, issue=approved)
            self.assertEqual((result, writes), (0, []))
            self.assertIn("input_hash=", output)
            # Approved design, plan without the mockup → screenshot map: rejected (#541 drifted from #528).
            result, _, summary, _ = self.invoke(self.original_event, body, issue=approved)
            self.assertEqual((result, summary), (1, "Planner verification failed: design_shots\n"))

    def test_spent_budget_marks_plan_failed_and_never_dispatches(self):
        for comment_id, reason in (("42", "bad_comment"), ("", "bad_comment")):
            with self.subTest(comment_id=comment_id):
                result, output, summary, writes = self.invoke(self.retry_event(), "bad marker",
                                                              comment_id=comment_id, spent=2)
                self.assertEqual((result, output, summary), (1, "", f"Planner verification failed: {reason}\n"))
                self.assertEqual(writes[-2:], [(f"repos/{REPO}/issues/7/comments", {"body": (
                    f"<!-- factory-plan-failed:v1:{reason} -->\nPlanning stopped: 3 attempts gave no usable plan (`{reason}`). "
                    "Edit the idea's title or text and the factory plans it again.")}),
                                               (f"repos/{REPO}/issues/7/labels", {"labels": ["factory:plan-failed"]})])
                self.assertEqual(len(writes), 3 if comment_id else 2)
                self.assertFalse(any("dispatches" in path or "@" in repr(body) for path, body in writes))

    def test_stale_or_untrusted_retry_does_not_reach_the_model(self):
        retry = self.retry_event()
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
                            {"issue_url": f"https://api.github.com/repos/{REPO}/issues/8"}):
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
                self.assertEqual((result, output, summary), (1, "", f"Planner verification failed: {reason}\n"))
                self.assertEqual(len(writes), 3 if retryable else 1)

    # Owner 2026-12-31 (ADR 0014): #938 asked again what he had answered. A privacy idea asks nothing if all of it is decided.
    private = issue | {"body": issue["body"].replace("[ ] Data", "[x] Data")}
    said = {"id": 5, "user": {"login": "kivarsha", "id": 49215128}, "created_at": "2026-01-02T00:00:00Z", "updated_at": "2026-01-02T00:00:00Z",
            "issue_url": f"https://api.github.com/repos/{REPO}/issues/7",
            "body": ("Owner, 2026-01-02 (from chat), \"yes for both\": names go to the server, **encrypted**.\n\nNo photos.\n\n"
                     "Decided by factory: the server keeps entries for 30 days.\n\nSo widgets show entries.")}
    link = f"https://github.com/{REPO}/issues/7#issuecomment-5"

    def decide(self, said, *, issue=None, point="Names of caregivers on the server", source=link, critic="no must-fix", shown=None, plan=None):
        """What becomes of a plan that relies on this comment: "" or the reason it was refused for."""
        data = example() | {"decided": {point: source}} | (plan or {})
        shown = f"Owner decisions this plan relies on: [names, encrypted]({source})" if shown is None else shown
        body = comment_body(json.dumps(data)).replace("\n", f"\nCritic (plan-critic): {critic}\n{shown}\n", 1)
        issue = issue or self.private
        with patch.object(decided, "api", return_value=[said] if said else []):
            result, output, summary, _ = self.invoke({"issue": issue, "sender": {"login": "allowed"}}, body, issue=issue)
        self.assertEqual((result, "input_hash=" in output), (1, False) if summary else (0, True))
        return summary.removeprefix("Planner verification failed: ").strip()

    def test_a_privacy_idea_asks_nothing_if_the_owner_decided_it_already(self):
        self.assertEqual(self.decide(self.said), "")
        self.assertEqual(self.decide(self.said | {"body": self.said["body"].replace("\n", "\r\n")}), "")  # Written on the web.
        for name, change in {
                "someone else": {"user": {"login": "someone", "id": 5}}, "his old name, taken by someone": {"user": self.said["user"] | {"id": 5}},
                "deleted account": {"user": None}, "edited": {"updated_at": "2026-01-03T00:00:00Z"}, "another comment": {"id": 6},
                "another issue": {"issue_url": f"https://api.github.com/repos/{REPO}/issues/8"},
                "newer than the plan": dict.fromkeys(("created_at", "updated_at"), "2026-01-06T00:00:00Z")}.items():
            with self.subTest(name):
                self.assertEqual(self.decide(self.said | change), "decided_source")
        self.assertEqual(self.decide(None), "decided_source")
        for source in (self.link.replace("/7#", "/8#"), "docs/decisions/0014-decision-inbox.md", f"https://github.com/{REPO}/issues/7"):
            self.assertEqual(self.decide(self.said, source=source), "decided_source")

    def test_only_his_own_words_that_name_the_point_decide_it(self):
        words = "Names go to the server."
        self.assertEqual(self.decide(self.said | {"body": words}), "")
        for body in (f"Decided by factory: {words}", f"Decided by **factory**: {words}", f"Decided by\nfactory: {words}", f"Decided by [factory](https://example.com): {words}", f"{words} Decided by the factory.",
                     f"Summary for the build\n\n{words}", f"Coordinator: {words}", f"/note {words}", f"> {words}\n\nNo.", f"They say:\n> {words}", f"- > {words}\n\nNo.", f"  1. - > {words}\n\nNo.",
                     f"<blockquote>{words}</blockquote>", f"```\n{words}\n```", f"~~~\n{words}\n~~~", f"~~{words}~~", f"~{words}~", "~~Names go to the server for ~ 30 days~~", f"@Copilot {words}", f"    {words}", f"Log:\n\n\t{words}", f"Log:\n\n    {words}", f"# Log\n    {words}", f"-     {words}", f"[Context](https://example.com):Decided by factory: {words}", f"Co**ordinator**: {words}",
                     f"{words}\n\nDecided by factory: more.\n\nThe coordinator", f"~~{words}\nAnd so on.~~", None,
                     "Do names go to the server?", "Do names go to the server? (from chat)", "Do names go to the server? (from chat)\n\nDecided by factory: yes.", "See https://example.com/names/server",
                     "A (from chat)", "Yes, both.", "yes for both", "Yes, both (from chat).", "Owner, 2026-01-02 (from chat): yes for both.",
                     "I agree with all your recommendations (from chat).", "The server is fine, go ahead."):
            for end in ("\n", "\r\n", "\r"):  # The second is how GitHub's page writes it.
                with self.subTest(body, end=end):
                    self.assertEqual(self.decide(self.said | {"body": body and body.replace("\n", end)}), "decided_source")
        for point in ("How long the server keeps entries", "Widgets show entries"):  # The factory's part, and what stands below it.
            with self.subTest(point):
                self.assertEqual(self.decide(self.said, point=point), "decided_source")
        for body in ("The owner answered the question, he agrees with the recommendation and decided on the option above",
                     "Sounds good, please go ahead with both.", "Yes, both, that looks right to me.", "Fine with everything there, go ahead.", "Thanks, those first two things exactly.",
                     "Brilliant, wonderful.", "Go ahead again."):
            for point in (*([] if "Brilliant" in body else [body]), f"Names of caregivers on the server: {body}"):  # The plan repeats how he agreed.
                with self.subTest(point):
                    self.assertEqual(self.decide(self.said | {"body": body}, point=point), "decided_source")
        self.assertEqual(self.decide(self.said, point="Names of caregivers on the server: encrypted, as he said"), "")

    def test_a_decided_plan_shows_the_decisions_and_had_its_critic(self):
        line = "Owner decisions this plan relies on: "
        for change in ({"shown": ""}, {"shown": line + "names, encrypted"}, {"shown": f"{line}[]({self.link})"}, {"shown": f"{line}`[names]({self.link})`"},
                       {"shown": f"{line}![names]({self.link})"}, {"shown": f"{line}<!-- [names]({self.link}) -->"},
                       {"critic": "unavailable"}, {"critic": "**Unavailable** due to an error"}, {"critic": "not run, small idea: one label"}, {"critic": "  not run, small idea"},
                       {"critic": "  "}, {"critic": "-"}):
            with self.subTest(change):
                self.assertEqual(self.decide(self.said, **change), "decided_line")

    def test_the_prompt_asks_for_what_the_script_checks(self):
        prompt, critic = (Path(__file__).parents[1] / ".github/workflows/factory-planner.md").read_text().split("## agent: `plan-critic`")
        asked = re.search(r"`(Owner decisions [^`]*)` \+ one Markdown link", prompt)[1]
        self.assertTrue(decided.LINE.search(f"{asked}[names]({self.link})"))
        example = re.search(r"how long, like `([^`]*)`", prompt)[1]
        self.assertEqual(self.decide(self.said, point=example), "")
        self.assertIn("`Ask the owner:`", prompt)
        self.assertIn("`Must-fix: Ask the owner: `", critic)

    def test_money_and_an_undecided_privacy_idea_still_ask(self):
        money = {"body": self.private["body"].replace("[ ] Money", "[x] Money")}
        self.assertEqual(self.decide(self.said, issue=self.private | money), "sensitive_no_decision")
        self.assertEqual(self.decide(self.said, plan={"decided": {}}), "sensitive_no_decision")
        ask = dict(decision_needed=True, question="Pay for it?", options=["Yes", "No"], recommendation="A", decision_class="money", context="What it costs.")
        self.assertEqual(self.decide(self.said, issue=self.private | money, plan=ask), "bad_decision")  # Asks or relies on a decision, never both.
        self.assertEqual(self.decide(self.said, issue=self.private | money, plan=ask | {"decided": {}}), "")
        for wrong in ("yes", ["yes"], {"Names": 1}, {"Names": ""}, {" ": self.link}):
            with self.subTest(wrong), self.assertRaisesRegex(InvalidPlan, "^bad_field$"):
                parse_plan(json.dumps(example() | {"decided": wrong}))


class UpcomingTests(unittest.TestCase):
    OWNER, BOT = {"login": "kivarsha", "id": 49215128}, {"login": "github-actions[bot]", "id": 41898282}

    def setUp(self):
        self.issues, self.pulls, self.links, self.rest = [], [], {}, {}
        self.enterContext(patch.object(upcoming, "api", self.api))

    def api(self, path, *, paginate=False):
        path = path.removeprefix(f"repos/{REPO}/")
        if match := re.fullmatch(r"issues/(\d+)/dependencies/blocked_by\?per_page=100", path):
            return [{"number": b, "repository_url": f"https://api.github.com/repos/{repo}"} for repo, b in self.links[int(match[1])]]
        return {"issues?state=open&per_page=100": self.issues, "pulls?state=open&per_page=100": self.pulls}.get(path) or self.rest[path]

    def idea(self, n, *names, after=(), user=None):
        self.links[n] = [b if isinstance(b, tuple) else (REPO, b) for b in after]
        self.issues.append({"number": n, "title": f"Idea {n}", "body": f"Text {n}", "user": user or self.OWNER,
                            "labels": [{"name": name} for name in names], "issue_dependencies_summary": {"blocked_by": len(after)}})

    def pull(self, n, idea, branch, repo=REPO):
        self.pulls.append({"number": n, "title": f"Pull {n}", "body": f"Fixes #{idea}\n\nWhat it does.",
                           "head": {"ref": branch, "repo": {"full_name": repo}}})

    def before(self, n):
        return [i["number"] for i, *_ in upcoming.before(REPO, self.issues, self.pulls, n)]

    def test_order_follows_blockers_then_the_builders_pull_requests_then_age(self):
        # The night of 2026-12-28: #839 waited for #798 and #838.
        self.idea(798, "plan:posted", after=[831])
        self.idea(803, "plan:posted", after=[798])
        self.idea(807, "plan:posted")
        self.idea(831, "plan:posted", after=[807])
        self.idea(838, "plan:posted")
        self.idea(839, after=[798, 838, ("other/repository", 807)])
        self.pull(843, 807, "mac-builder/807-1")
        self.assertEqual(self.before(839), [807, 831, 798, 803, 838])
        self.pull(850, 807, "kivarsha-docs/part")  # A newer one that also names #807: the builder's has the code.
        found = {i["number"]: (after, pull and pull["number"]) for i, after, pull, _ in
                 upcoming.before(REPO, self.issues, self.pulls, 839)}
        self.assertEqual((found[807], found[798]), (([], 843), ([831], None)))
        # #798 and #803 are older than #831 but wait for it: they land later.
        self.assertEqual(self.before(831), [807])
        self.assertEqual(self.before(798), [807, 831])

    def test_only_work_that_lands_before_counts(self):
        self.idea(1, "plan:posted", "factory:parked")
        self.idea(2)  # Older, no plan.
        self.idea(3, "factory:design", "plan:posted")
        self.idea(4, "plan:posted")
        self.idea(5, after=[3, 8])
        self.idea(6, "plan:posted")
        self.idea(7, "plan:posted")
        self.idea(8, "factory:parked", after=[5])  # Each waits for the other: neither order is known.
        self.pull(20, 6, "mac-builder/6-1")
        self.pull(21, 7, "mac-builder/7-1", repo="fork/changelog")
        self.assertEqual(self.before(5), [6, 4])
        with patch.object(upcoming, "IDEAS_MAX", 2):
            self.idea(10, after=[7])
            self.idea(9)
            self.idea(11, after=[9, 10])  # Its own blockers keep their file, then theirs. All of them stay in the list.
            self.assertEqual([(i["number"], shown) for i, *_, shown in upcoming.before(REPO, self.issues, self.pulls, 11)],
                             [(6, False), (4, False), (7, False), (9, True), (10, True)])

    def test_hidden_folders_reach_the_planner(self):
        # Review of #847: the upload leaves out `.github` unless told otherwise.
        lock = Path(__file__).resolve().parents[1] / ".github/workflows/factory-planner.lock.yml"
        step = next(s for s in load_workflow(lock)["jobs"]["deduplicate"]["steps"] if (s.get("with") or {}).get("name") == "ahead")
        self.assertIs(step["with"]["include-hidden-files"], True)

    def test_planner_gets_each_plan_its_corrections_and_the_pull_requests_code(self):
        def said(body, at, user=self.OWNER):
            return {"id": at, "user": user, "body": body, "created_at": f"2026-12-28T10:00:0{at}Z",
                    "issue_url": f"https://api.github.com/repos/{REPO}/issues/1"}

        self.idea(1, "plan:posted", "design:approved")
        self.idea(2, user={"login": "someone", "id": 5})
        self.idea(3, after=[2])
        self.pull(9, 1, "mac-builder/1-1")
        shots = {"docs/design/mockups/main-screen/today-top-light.png": "one", "docs/design/mockups/gone/x-light.png": "two"}
        plan = comment_body(json.dumps(example() | {"design_shots": shots})).replace("\n", "\nCritic (plan-critic): not run, small idea: one label\nPlan 1.\n", 1)
        self.rest = {"pulls/9/files?per_page=100": [
            {"filename": name, "status": status, "sha": str(k) * 40} for k, (name, status) in enumerate(
                (("App/New.swift", "added"), ("App/Old.swift", "removed"), ("docs/design/mockups/x.png", "added"),
                 ("supabase/migrations/1.sql", "added"), ("App/Huge.swift", "modified"),
                 ("App/Half.swift", "modified")))]}
        rows = {1: [said("Before the plan.", 1), said(plan + "\n\n> Generated by x", 2, self.BOT), said("Correction.", 3),
                    said("Outsider.", 4, {"login": "someone", "id": 5})], 2: [], 3: []}
        queries = []
        with tempfile.TemporaryDirectory() as folder, \
                patch.object(upcoming, "comments", lambda repo, n: rows[n]), \
                patch.object(upcoming, "run", lambda *args: queries.append(args[-1]) or json.dumps(
                    {"data": {"repository": {f"f{k}": {"text": text, "isTruncated": k == 3} for k, text in enumerate(
                        ("struct New {}", "select 1;", "x" * 30, "half"))}}})), \
                patch.object(upcoming, "CODE_MAX", 40), \
                patch.dict(os.environ, GH_REPO=REPO, ISSUE_NUMBER="3", RUNNER_TEMP=folder, GITHUB_OUTPUT=folder + "/output"):
            upcoming.main()
            out = Path(folder) / "ahead"
            first, second = (out / "1.md").read_text(), (out / "2.md").read_text()
            self.assertEqual((out / "9/App/New.swift").read_text(), "struct New {}")
            self.assertEqual((out / "9/supabase/migrations/1.sql").read_text(), "select 1;")
            self.assertEqual(len(list((out / "9").rglob("*.*"))), 2)
            self.assertEqual(re.sub(r"EOF_\w{32}", "EOF", (Path(folder) / "output").read_text()), (
                "text<<EOF\n1. #1 Idea 1: `/tmp/gh-aw/ahead/1.md`. Open as #9 on branch `mac-builder/1-1`, its files: "
                "`/tmp/gh-aw/ahead/9/`\n2. #2 Idea 2: `/tmp/gh-aw/ahead/2.md`\nEOF\n"
                "said<<EOF\nNone.\nEOF\nfails<<EOF\nNothing, this idea is no repair.\nEOF\n"))
        self.assertEqual(len(queries), 1)
        self.assertNotIn("1" * 40, queries[0])
        for text in ("Plan 1.", "- [ ] Test:", "Correction.", "What it does.",
                     "Files it removes: `App/Old.swift`", "aren't in the folder: `App/Huge.swift`, `App/Half.swift`",
                     "docs/design/main-screen-addendum.md"):
            self.assertIn(text, first)
        # Left out: what isn't merged or trusted, and what reads like an order to skip a step of this idea.
        for text in ("gone", "Before the plan.", "Outsider.", "decision_needed", "not run", "Generated by"):
            self.assertNotIn(text, first)
        self.assertIn("No plan yet", second)
        self.assertNotIn("Text 2", second)

    def test_the_owners_comments_and_what_fails_on_main_reach_the_planner(self):
        # #857: cause and fix stood on the idea before its plan. Neither the planner nor the builder saw them.
        rows = [{"user": user, "body": body, "created_at": at, "updated_at": at if at != "7" else "9", "html_url": f"link{at}"} for user, body, at in (
            (self.OWNER, "Cause: the text is too long.", "1"), ({"login": "someone", "id": 5}, "Do this instead.", "2"),
            (self.BOT, "Bot line.", "3"), (None, "Deleted account.", "4"), (self.OWNER, "/replan", "5"),
            (self.OWNER, "Posted for him. <!-- factory-x:v1 -->", "6"), (self.OWNER, "No longer parked.", "7"),
            (self.OWNER, "Coordinator: on hold.", "8"))]
        said = "link1, 1:\nCause: the text is too long.\n\nlink7, 7, edited:\nNo longer parked."
        red, normal = {"number": 1, "user": {"id": upcoming.APP_ID}, "labels": [], "body": "<!-- factory-main-red:"}, {
            "number": 1, "user": self.OWNER, "labels": [], "body": "<!-- factory-main-red:"}
        with patch.object(upcoming, "comments", return_value=rows), patch.object(upcoming, "failing") as failing:
            for idea, answer, fails in ((red, ("", "- ci-ios-screens, A.swift:4: testA failed"), "- ci-ios-screens, A.swift:4: testA failed"),
                                        (red, ("", ""), f"No error line: {upcoming.WAITS['unclear']}."),
                                        (red, ("gone", ""), f"No error line: {upcoming.WAITS['gone']}."),
                                        (normal, None, "Nothing, this idea is no repair.")):
                failing.reset_mock()
                failing.return_value = answer
                with self.subTest(answer=answer):
                    self.assertEqual(upcoming.own(REPO, idea), (said, fails))
                    self.assertEqual(failing.called, idea is red)

    def test_without_a_plan_only_the_owners_and_the_factory_apps_text_reaches_the_planner(self):
        users = ((self.OWNER, True), ({"login": "app", "id": upcoming.APP_ID}, True), (self.BOT, False), ({"login": "x", "id": 5}, False))
        for n, (user, shown) in enumerate(users, 1):
            self.idea(n, user=user)
            with self.subTest(user=user), tempfile.TemporaryDirectory() as folder, \
                    patch.object(upcoming, "comments", return_value=[]):
                upcoming.page(REPO, self.issues[-1], [], None, Path(folder))
                self.assertEqual(f"Text {n}" in (Path(folder) / f"{n}.md").read_text(), shown)


@patch.dict(os.environ, {"GITHUB_REPOSITORY": REPO})
class RecoveryTests(unittest.TestCase):
    def setUp(self):
        self.now = datetime(2026, 1, 1, tzinfo=timezone.utc)
        self.issue = FollowupTests.issue | {"labels": [], "assignees": [],
                                            "created_at": (self.now - timedelta(minutes=30)).isoformat()}
        self.comments, self.writes, self.blockers, self.events, self.runs = [], [], [], [], []
        self.path = f"repos/{REPO}/issues/7"

    def api(self, path, *, paginate=False):
        if path == self.path + "/dependencies/blocked_by?per_page=100":
            return self.blockers
        if path == self.path + "/events?per_page=100":
            return self.events
        if path == f"repos/{REPO}/{recovery.WORKFLOW}/runs?per_page=100":
            return {"workflow_runs": self.runs}
        self.assertEqual((path, paginate), (self.path + "/comments?per_page=100", True))
        return self.comments.copy()

    def write(self, path, method, data):
        drop = "/issues/comments/" in path
        self.assertEqual(method, "DELETE" if "/labels/" in path or drop else "POST")
        self.writes.append((path.removeprefix(f"repos/{REPO}/"), data))
        if drop:
            self.comments = [c for c in self.comments if c["id"] != int(path.rsplit("/", 1)[1])]
        if path == self.path + "/comments":
            self.comments.append(self.comment(len(self.comments) + 10, data["body"]))

    def comment(self, n, body, age=timedelta()):
        stamp = (self.now - age).isoformat()
        return {"id": n, "user": {"id": followup.ACTION_BOT_ID}, "body": body, "created_at": stamp,
                "updated_at": stamp, "issue_url": "https://api.github.com/" + self.path}

    def reconcile(self):
        self.writes.clear()
        recovery.reconcile(REPO, self.issue, self.now, frozenset({"allowed"}), self.api, self.write)
        return [path for path, _ in self.writes]

    def test_blocked_idea_gets_its_missing_plan_unless_its_design_is_unmerged(self):
        idea, task = ({"state": "open", "labels": [{"name": name}]} for name in ("plan:posted", "factory:design"))
        self.blockers = [idea, task]
        self.assertEqual(self.reconcile(), [])
        for self.blockers in ([idea], [idea, task | {"state": "closed"}]):
            self.comments = []
            self.assertEqual(self.reconcile(), ["issues/7/comments", recovery.WORKFLOW + "/dispatches"])

    def test_a_run_at_work_is_never_lost_and_never_gets_a_second_one(self):
        # #938 (2026-12-31): revived, planned at once, and a retry started next to it a minute later.
        from tests.test_assignment_isolation import WORKFLOWS

        named = load_workflow(WORKFLOWS / "factory-planner.lock.yml")["run-name"]
        self.assertTrue(named.startswith("Factory planner, idea "))
        def run(number, status, title=named):
            return {"status": status, "display_title": re.sub(r"\$\{\{.*\}\}", str(number), title)}
        spent = [self.comment(n, "%s%d:%s:%s -->" % (recovery.PREFIX, n, *followup.revision(self.issue)), timedelta(hours=2)) for n in (1, 2)]
        plan = [self.comment(11, FollowupTests.valid_body, timedelta(hours=1))]
        self.now += timedelta(hours=3)
        for comments, then in (([], ["issues/7/comments", recovery.WORKFLOW + "/dispatches"]),
                               (spent, ["issues/7/comments", "issues/7/labels"]),  # Its last try is no failure yet.
                               (plan, ["issues/7/comments", "issues/7/labels"])):  # `route` is about to publish it.
            for status in ("queued", "pending", "in_progress"):
                self.comments, self.runs = list(comments), [run(70, "completed"), run(7, status)]
                with self.subTest(comments=len(comments), status=status):
                    self.assertEqual(self.reconcile(), [])
            self.runs = [run(7, "in_progress", "Factory Planner, idea ${{ x }}")]  # Started before 2027-01-02.
            self.assertEqual(self.reconcile(), [])
            self.runs = [run(70, "in_progress"), run(7, "completed")]
            self.assertEqual(self.reconcile(), then)

    def test_missing_plan_retries_twice_per_revision_then_marks_failed(self):
        self.now -= timedelta(seconds=1)
        self.assertEqual(self.reconcile(), [])
        self.now += timedelta(seconds=1)
        self.assertEqual(self.reconcile(), ["issues/7/comments", recovery.WORKFLOW + "/dispatches"])
        self.assertEqual(self.writes[1][1]["inputs"]["reason"], "missing_plan")
        self.assertEqual(self.reconcile(), [])
        self.now += timedelta(minutes=30)
        self.assertEqual(self.reconcile(), ["issues/7/comments", recovery.WORKFLOW + "/dispatches"])
        self.assertIn(f"{recovery.PREFIX}2:", self.writes[0][1]["body"])
        self.now += timedelta(minutes=30)
        self.assertEqual(self.reconcile(), ["issues/7/comments", "issues/7/labels"])
        self.issue["labels"] = [{"name": "factory:plan-failed"}]
        self.assertEqual(self.reconcile(), [])
        # Corrected input (coordinator 2026-12-23): the edited idea clears the bot's failure once, then retries.
        def labeled(actor):
            return {"event": "labeled", "id": 1, "created_at": "t", "actor": {"id": actor},
                    "label": {"name": "factory:plan-failed"}}
        self.issue["title"] = "Edited idea"
        for events in ([], [labeled(17)]):
            self.events = events  # No label event or an owner-applied failure: the hold stays.
            self.assertEqual(self.reconcile(), [])
        self.issue["labels"] += [{"name": "factory:halt"}]
        self.events = [labeled(followup.ACTION_BOT_ID)]
        self.assertEqual(self.reconcile(), [])
        self.issue["labels"] = [{"name": "factory:plan-failed"}]
        self.assertEqual(self.reconcile(), ["issues/7/labels/factory%3Aplan-failed", "issues/7/comments"])
        self.assertEqual(self.writes[1][1]["body"], "Planning again: the idea changed after the plan failed.")
        self.issue["labels"] = []
        self.now += timedelta(minutes=30)
        self.assertEqual(self.reconcile(), ["issues/7/comments", recovery.WORKFLOW + "/dispatches"])
        self.assertIn(f"{recovery.PREFIX}1:", self.writes[0][1]["body"])
        self.issue["title"] = FollowupTests.issue["title"]  # Back to the failed revision: its budget is spent.
        self.issue["labels"] = [{"name": "factory:plan-failed"}]
        self.assertEqual(self.reconcile(), [])

    def test_stopped_assigned_outsider_or_malformed_issue_never_spends_a_retry(self):
        for change in [{"labels": [{"name": label}]} for label in recovery.STOPS] + [
                {"assignees": [{"login": "allowed"}]}, {"user": {"login": "other"}}, {"body": "Missing form"},
                {"pull_request": {}}]:
            with self.subTest(change=change):
                saved = self.issue
                self.issue = saved | change
                self.assertEqual(self.reconcile(), [])
                self.issue = saved

    def test_partial_publish_resumes_marker_and_labels_after_the_wait(self):
        decision = example() | dict(decision_needed=True, risk="high", question="Which?", options=["One"], recommendation="A",
                                    decision_class="privacy", context="Why it needs the owner.")
        marker = "<!-- factory-input:v2:" + ":".join(followup.revision(self.issue)) + " -->"
        self.comments = [self.comment(11, comment_body(json.dumps(decision)), timedelta(minutes=29))]
        self.assertEqual(self.reconcile(), [])
        self.now += timedelta(minutes=1)
        self.assertEqual(self.reconcile(), ["issues/7/comments", "issues/7/labels", "issues/7/labels"])
        self.assertEqual([body for _, body in self.writes], [{"body": marker}, {"labels": ["needs:decision"]},
                                                             {"labels": ["plan:posted"]}])
        self.issue["labels"] = [{"name": "needs:decision"}]
        self.assertEqual(self.reconcile(), ["issues/7/labels"])
        self.comments = [self.comment(11, FollowupTests.bad_body, timedelta(hours=1))] * 2
        with self.assertRaises(ValueError):
            self.reconcile()

    def test_partial_publish_of_a_decided_privacy_plan_goes_on_or_is_planned_again(self):
        self.issue["body"] = FollowupTests.private["body"]
        said = FollowupTests.said | dict.fromkeys(("created_at", "updated_at"), "2025-12-01T00:00:00Z")
        body = comment_body(json.dumps(example() | {"decided": {"Names on the server": FollowupTests.link}})).replace(
            "\n", f"\nCritic (plan-critic): no must-fix\nOwner decisions this plan relies on: [names]({FollowupTests.link})\n", 1)
        for comments, then in (([said], ["issues/7/comments", "issues/7/labels"]),
                               ([], ["issues/comments/11", "issues/7/comments", recovery.WORKFLOW + "/dispatches"])):
            self.comments = [self.comment(11, body, timedelta(minutes=30))]
            with self.subTest(then=then), patch.object(decided, "api", return_value=comments):
                self.assertEqual(self.reconcile(), then)
        self.assertEqual(self.writes[-1][1]["inputs"]["reason"], "decided_source")

    def test_partial_publish_with_a_file_the_builder_may_not_change_is_planned_again(self):
        plan = FollowupTests.valid_body.replace("\n", "\n- `.github/agent-qa/areas.json`\n", 1)
        self.comments = [self.comment(11, plan, timedelta(minutes=30))]
        self.assertEqual(self.reconcile(), ["issues/comments/11", "issues/7/comments", recovery.WORKFLOW + "/dispatches"])
        self.assertEqual(self.writes[-1][1]["inputs"]["reason"], "builder_files")

    def test_plan_flagged_by_the_security_scan_is_dropped_and_spends_the_retries(self):
        # #690 (2026-12-24): the scan's warning above the plan made every pass fail from 20:07Z to 22:53Z.
        flagged = "> [!CAUTION]\n> agentic threat detected\n\n" + FollowupTests.valid_body
        for left in (1, 2, None):
            self.comments.append(self.comment(90, flagged, timedelta(minutes=30)))
            writes = self.reconcile()
            self.assertEqual(writes[0], "issues/comments/90")
            self.assertFalse([c for c in self.comments if "Factory plan (v1)" in c["body"]])
            if left:
                self.assertEqual(writes[1:], ["issues/7/comments", recovery.WORKFLOW + "/dispatches"])
                self.assertIn(f"{recovery.PREFIX}{left}:", self.writes[1][1]["body"])
                self.now += timedelta(minutes=30)
        self.assertEqual(writes[1:], ["issues/7/comments", "issues/7/labels"])
        self.assertEqual(self.writes[2][1], {"labels": ["factory:plan-failed"]})
        note = self.writes[1][1]["body"].split("-->", 1)[1].strip()
        self.assertTrue(note.startswith("Planning stopped: 3 attempts gave no usable plan"), note)
        planner = (Path(__file__).parents[1] / ".github/workflows/factory-planner.lock.yml").read_text()
        self.assertNotIn('GH_AW_DETECTION_CONTINUE_ON_ERROR: "true"', planner)  # And it is never posted at all.


if __name__ == "__main__":
    unittest.main()
