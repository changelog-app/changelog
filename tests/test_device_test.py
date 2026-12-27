from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from scripts.factory import canary, decisions, device_test as d

REPO, SHA, AFTER, OLD = "example/repo", "a" * 40, "f" * 40, "e" * 40
BOT, OWNER, APP = {"id": 41898282}, {"id": 17, "login": "lead"}, {"id": canary.APP_ID, "login": canary.APP_LOGIN,
                                                                  "type": "Bot"}
SHOT = "https://github.com/user-attachments/assets/{:08d}-0000-0000-0000-000000000000"
CHECK = {"issue": 288, "title": "two-phone practice timer", "after": AFTER, "setup": "Two phones.",
         "steps": ["Install build {build} on both.", "Lock both phones."], "expected": "One timer each.",
         "evidence": {"images": 2, "note": "light and dark"}, "complete": True, "covers": [285]}
NOW = datetime(2026, 12, 23, 12, tzinfo=timezone.utc)


def at(hours):
    return (NOW - timedelta(hours=hours)).strftime("%Y-%m-%dT%H:%M:%SZ")


class DeviceTestTests(unittest.TestCase):
    """Owner-approved 2026-12-23 (zero-interventions plan): device checks on the source issue, #288 pilot."""

    def setUp(self):
        self.issue = {"number": 288, "state": "open", "labels": [], "title": "Show the feed timer"}
        self.linked, self.linked_notes = {"number": 285, "state": "open", "labels": []}, []
        self.comments, self.posts, self.app, self.ideas, self.events = [], [], [], [], []
        self.runs, self.jobs, self.contained = [], {}, {(AFTER, SHA)}
        self.enterContext(patch.dict("os.environ", FACTORY_OWNER_LOGIN="lead"))
        self.enterContext(patch.object(d, "api", self.api))
        self.enterContext(patch.object(d, "write_json", self.write))

    def api(self, path, **_):
        if path == f"repos/{REPO}/issues/288":
            return self.issue
        if path == f"repos/{REPO}/issues/285":
            return self.linked
        if path.startswith(f"repos/{REPO}/issues/285/comments?"):
            return list(self.linked_notes)
        if path.startswith(f"repos/{REPO}/issues/288/comments?"):
            return list(self.comments)
        if path.startswith(f"repos/{REPO}/issues?creator="):
            return list(self.ideas)
        if path.startswith(f"repos/{REPO}/issues?labels=factory%3Ahalt"):
            return []
        if path.startswith(f"repos/{REPO}/labels?"):
            return [{"name": d.LABEL}, {"name": canary.DEVICE_LABEL}]
        if path.startswith(f"repos/{REPO}/actions/workflows/ci.yml/runs?"):
            return {"workflow_runs": self.runs}
        if "/jobs?" in path:
            return {"jobs": self.jobs[int(path.split("/runs/")[1].split("/")[0])]}
        if "/compare/" in path:
            base, head = path.split("/compare/")[1].split("?")[0].split("...")
            return {"status": "ahead" if (base, head) in self.contained else "diverged"}
        if path.endswith("/events?per_page=100"):
            return self.events
        self.fail(path)

    def write(self, path, method, body):
        self.posts.append((path.removeprefix(f"repos/{REPO}/"), method, body.get("body", body.get("labels"))))
        if path.endswith("/285/comments"):
            self.linked_notes.append(self.note(BOT, body["body"], 0, 800 + len(self.linked_notes)))
            return
        if path.endswith("/comments") and method == "POST":
            self.comments.append(self.note(BOT, body["body"], 0, 900 + len(self.comments)))
        if path.endswith("/labels") and method == "POST":
            self.issue["labels"].append({"name": body["labels"][0]})
        if "/labels/" in path and method == "DELETE":
            self.issue["labels"] = [x for x in self.issue["labels"] if x["name"] != d.LABEL]

    def app_write(self, method, path, body):
        self.app.append((method, path.removeprefix(f"repos/{REPO}/")))
        if path.endswith("/issues"):
            issue = {"number": 700, "title": body["title"], "body": body["body"], "user": APP, "state": "open",
                     "labels": [{"name": name} for name in body["labels"]],
                     "repository_url": f"https://api.github.com/repos/{REPO}"}
            self.ideas.append(issue)
            return issue
        return {}

    @staticmethod
    def note(user, body, hours, n, edited=False):
        return {"id": n, "user": user, "body": body, "created_at": at(hours),
                "updated_at": at(hours - 1) if edited else at(hours)}

    def upload(self, build, sha=SHA, step=True, superseded=False, hours=1):
        steps = [{"name": d.UPLOAD, "conclusion": "success"}]
        if step:
            steps.append({"name": d.UPLOADED + sha, "conclusion": "skipped" if superseded else "success"})
        self.runs.insert(0, {"id": build, "run_attempt": 1, "run_number": build, "path": d.CI, "head_branch": "main",
                             "event": "push", "head_sha": sha, "created_at": at(hours)})
        self.jobs[build] = [{"name": "testflight", "conclusion": "success", "steps": steps}]

    def sweep(self, hours=0):
        self.posts.clear()
        return d.main(REPO, NOW + timedelta(hours=hours), self.app_write, self.config)

    def test_card_after_upload_then_pass_with_evidence_closes_the_source(self):
        self.upload(2099, OLD)
        self.upload(2100, SHA, superseded=True)  # #606: green but nothing uploaded.
        self.assertEqual(self.sweep(), {288: None})  # Newest real upload predates the check's commit.
        self.upload(2101, SHA)
        self.assertEqual(self.sweep(), {288: "card"})
        card = self.comments[-1]["body"]
        self.assertTrue(card.startswith("**TestFlight build 2101: two-phone practice timer**"))
        self.assertIn("1. Install build 2101 on both.", card)
        self.assertNotIn("@", card)  # No mention on the card.
        self.assertTrue(card.endswith(f"<!-- factory-device-test:v1:288:2101:{SHA} -->"))
        self.assertEqual(self.issue["labels"], [{"name": "needs:test"}])
        self.assertEqual(self.sweep(), {288: "waiting"})
        self.assertEqual(self.posts, [])
        replies = [self.note({"id": 5, "login": "someone"}, "PASS 2101", 0, 1001),       # Not the owner.
                   self.note(OWNER, "PASS 2101", 0, 1002, edited=True),                  # Edited.
                   self.note(OWNER, "PASS 2100", 0, 1003),                               # Stale build.
                   self.note(OWNER, "👍", 0, 1004),                                       # No emoji result.
                   self.note(OWNER, "PASS 2101\n" + SHOT.format(1), 0, 1005)]            # One screenshot of two.
        self.comments += replies
        for _ in range(2):
            self.assertEqual(self.sweep(), {288: "waiting"})
        notes = [c["body"] for c in self.comments if "factory-device-test-note" in c["body"]]
        self.assertEqual([n.rsplit(":", 1)[1] for n in notes], ["edited -->", "stale -->", "evidence -->"])
        self.comments.append(self.note(OWNER, "PASS 2101\n" + SHOT.format(1) + "\n" + SHOT.format(2), 0, 1006))
        self.assertEqual(self.sweep(), {288: "pass"})
        self.assertTrue(self.comments[-1]["body"].endswith("<!-- factory-device-test-result:v1:288:2101:pass:1006 -->"))
        self.assertEqual(self.issue["labels"], [])
        # Closed as completed: parked dependents resume. #285's trial rode on this run: one linked result, closed.
        self.assertEqual(self.app, [("PATCH", "issues/285"), ("PATCH", "issues/288")])
        self.assertEqual([n["body"] for n in self.linked_notes], [
            "The device check on #288 passed on TestFlight build 2101: https://github.com/example/repo/issues/288"
            "#issuecomment-1006\n\n<!-- factory-device-test-linked:v1:285:288:2101:passed -->"])
        self.assertEqual(self.sweep(), {288: None})

    def test_fail_files_one_fix_idea_and_a_fresh_card_waits_for_the_fix(self):
        self.upload(2101, SHA)
        self.sweep()
        self.comments.append(self.note(OWNER, "FAIL 2101: step 2, no timer on B <@x> `rm`", 0, 1001))
        for _ in range(2):
            self.sweep()
        self.assertEqual([m for m, path in self.app if path == "issues"], ["POST"])
        idea = self.ideas[0]
        self.assertEqual(canary.device_fail(idea), (288, 2101))
        self.assertTrue(canary.verified(idea))
        self.assertIn("Owner notes: step 2, no timer on B x rm. Result: https://github.com/example/repo/issues/288"
                      "#issuecomment-1001", idea["body"])
        self.assertIn("Fix idea: #700.", self.comments[-1]["body"])
        self.assertEqual(len(self.linked_notes), 1)  # #285 hears once, stays open, gets no card of its own.
        self.assertIn("failed on TestFlight build 2101", self.linked_notes[0]["body"])
        self.assertEqual(self.issue["labels"], [])
        self.assertEqual(self.app[-1][0], "POST")  # The source stays open.
        fix = "c" * 40
        self.upload(2102, "d" * 40)
        self.contained |= {(AFTER, "d" * 40)}
        self.assertEqual(self.sweep(), {288: None})  # Fix idea still open.
        idea |= {"state": "closed", "state_reason": "completed", "closed_at": at(2)}
        self.events = [{"event": "closed", "commit_id": fix}]
        self.assertEqual(self.sweep(), {288: None})  # Newest upload lacks the fix commit.
        self.contained |= {(fix, "d" * 40)}
        self.assertEqual(self.sweep(), {288: "card"})
        self.assertIn("<!-- factory-device-test:v1:288:2102:", self.comments[-1]["body"])

    def test_reminder_once_after_a_day_and_no_card_beside_a_decision_or_halt(self):
        self.upload(2101, SHA)
        self.issue["labels"] = [{"name": "needs:decision"}]
        self.assertEqual(self.sweep(), {288: None})
        self.issue["labels"] = []
        self.sweep(hours=-30)  # Card posted 30 h before NOW.
        self.comments[-1] |= {"created_at": at(30), "updated_at": at(30)}
        for _ in range(2):
            self.sweep()
        reminders = [c["body"] for c in self.comments if "factory-device-test-reminder" in c["body"]]
        self.assertEqual(reminders, ["@lead Build 2101 is still waiting for your device check above.\n\n"
                                     "<!-- factory-device-test-reminder:v1:288:2101 -->"])
        with patch.object(self, "api", lambda path, **kw: [{"number": 1}] if "factory%3Ahalt" in path else self.fail()):
            self.enterContext(patch.object(d, "api", self.api))
            self.assertEqual(self.sweep(), {})

    def test_a_card_moved_to_simulators_gets_no_label_and_no_reminder(self):
        """#652: its card asked for an erase on a phone with real data, so its entry left `checks`."""
        self.upload(2101, SHA)
        self.sweep()
        self.issue["labels"] = []
        path = Path(self.enterContext(tempfile.TemporaryDirectory()), "checks.json")
        path.write_text(json.dumps({"checks": [CHECK | {"issue": 5}], "simulators": [288]}))
        self.assertEqual(d.device_issues(path), {5, 288})  # Still no close by merge and no follow-up idea.
        path.write_text(json.dumps({"checks": [], "simulators": [288]}))
        self.posts.clear()
        self.assertEqual(d.main(REPO, NOW + timedelta(hours=30), self.app_write, path), {})
        self.assertEqual((self.posts, self.app, self.issue["labels"]), ([], [], []))

    def test_results_stay_out_of_decision_replies_and_parse_strictly(self):
        self.assertEqual(d.reply("pass 12"), ("PASS", 12, ""))
        self.assertEqual(d.reply("FAIL 12: step 1\nmore"), ("FAIL", 12, "step 1"))
        self.assertEqual(d.reply("PASS 12 (from chat)"), ("PASS", 12, ""))
        for text in ("PASS 12 but step 3 failed", "PASS", "👍", "Looks fine, PASS 12"):
            self.assertIsNone(d.reply(text), text)
        card = {"created_at": at(1)}
        owner = {"id": 1, "user": {"login": "lead"}, "created_at": at(0), "updated_at": at(0), "body": "PASS 12"}
        with patch.dict("os.environ", FACTORY_OWNER_LOGIN="lead"):
            self.assertEqual(decisions.replies([owner], card), ([], []))
            self.assertEqual(len(decisions.replies([owner | {"body": "B"}], card)[0]), 1)

    def test_repository_config_is_valid_and_bad_entries_fail(self):
        self.assertEqual([c["issue"] for c in d.checks()], [288])
        self.assertEqual(d.device_issues(), {288, 652})
        for bad in ({"after": "abc"}, {"steps": []}, {"title": "@owner"}, {"complete": "yes"}, {"covers": [288]},
                    {"evidence": {"images": 20, "note": "x"}}):
            with self.subTest(bad=bad), tempfile.TemporaryDirectory() as tmp:
                path = Path(tmp, "checks.json")
                path.write_text(json.dumps({"checks": [CHECK | bad]}))
                with self.assertRaises((ValueError, KeyError, TypeError)):
                    d.checks(path)

    @property
    def config(self):
        path = Path(self.enterContext(tempfile.TemporaryDirectory()), "checks.json")
        path.write_text(json.dumps({"checks": [CHECK]}))
        return path


if __name__ == "__main__":
    unittest.main()
