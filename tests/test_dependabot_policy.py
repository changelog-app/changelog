import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from scripts.factory.dependabot_policy import classify
from tests.factory_fixtures import REPO


ROOT = Path(__file__).resolve().parents[1]


class DependabotPolicyTests(unittest.TestCase):
    def test_classifies_patch_and_minor_as_routine(self):
        body = (
            "Updates `actions/checkout` from 4.4.0 to 4.4.1\n"
            "Updates `swift-format` from 600.0.0 to 600.1.0"
        )
        self.assertEqual(classify(body), "routine")

    def test_classifies_major_and_firebase_major_separately(self):
        self.assertEqual(classify("Updates `actions/checkout` from 4.4.0 to 7.0.1"), "major")
        self.assertEqual(classify("Updates `firebase-ios-sdk` from 10.1.0 to 11.0.0"), "firebase-major")

    def test_unrecognized_update_fails_closed(self):
        with self.assertRaises(ValueError):
            classify("Dependabot grouped an update but supplied no version transition.")

    def test_probe_reads_all_pages_and_classifies_only_eligible_pulls(self):
        pull = {"user": {"id": 49699333, "login": "dependabot[bot]"}, "state": "open", "draft": False,
                "base": {"ref": "main"}, "head": {"repo": {"full_name": "example/factory"}},
                "labels": [], "body": "Updates `swift-format` from 1.0 to 2.0"}
        pages = [[pull | {"draft": True, "body": None}], [pull]]
        result = subprocess.run(
            ["python3", "-m", "scripts.factory.dependabot_policy", "--inventory"],
            cwd=ROOT, env=os.environ | {"GH_REPO": "example/factory"}, input=json.dumps(pages),
            capture_output=True, check=True, text=True,
        )
        self.assertEqual(result.stdout, "tier=major\n")

    def test_dispatch_and_tick_reconcile_live_dependabot_prs(self):
        triage = json.loads(subprocess.check_output(
            ["ruby", "-ryaml", "-rjson", "-e", 'puts JSON.generate(YAML.safe_load_file(ARGV[0]).dig("jobs", "triage"))',
             str(ROOT / ".github/workflows/factory-dependabot.yml")],
        ))
        self.assertEqual(triage["permissions"]["pull-requests"], "write")
        script = next(step["run"] for step in triage["steps"] if step.get("name") == "Classify live Dependabot updates")
        sha = "a" * 40
        pull = {"user": {"id": 49699333, "login": "dependabot[bot]"}, "state": "open", "draft": False,
                "base": {"ref": "main"}, "head": {"repo": {"full_name": REPO}, "sha": sha},
                "body": "Updates `actions/checkout` from 4.4.0 to 7.0.1\n\n"
                "Updates `actions/upload-artifact` from 4.6.2 to 7.0.2"}
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            mock = root / "gh"
            mock.write_text(
                "#!/bin/sh\n"
                "case \"$*\" in\n"
                "  'api --paginate '*'/pulls?'*) printf '%s\\n' \"${NUMBERS:-8}\" ;;\n"
                f"  'api repos/{REPO}/pulls/7') exit 1 ;;\n"
                f"  'api repos/{REPO}/pulls/8') cat \"$RUNNER_TEMP/pull.json\" ;;\n"
                f"  'api repos/{REPO}/commits/{sha}') cat \"$RUNNER_TEMP/head.json\" ;;\n"
                f"  'api repos/{REPO}/issues/comments/2') cat \"$RUNNER_TEMP/comment.json\" ;;\n"
                "  'api users/factory-lead') echo '{\"type\":\"User\",\"id\":42,\"login\":\"factory-lead\"}' ;;\n"
                "  'api --paginate --slurp '*'/issues/8/comments?'*) cat \"$RUNNER_TEMP/comments.json\" ;;\n"
                "  'api --paginate --slurp '*'/issues/8/events?'*) cat \"$RUNNER_TEMP/events.json\" ;;\n"
                "  'label create '*|'issue edit '*|'issue comment '*) echo \"$*\" >> \"$RUNNER_TEMP/writes\" ;;\n"
                "  *) exit 1 ;;\n"
                "esac\n"
            )
            mock.chmod(0o755)
            env = os.environ | {"PATH": f"{root}:{os.environ['PATH']}", "RUNNER_TEMP": directory,
                                "GH_REPO": REPO, "EVENT_NAME": "workflow_dispatch",
                                "GITHUB_OUTPUT": str(root / "output")}
            (root / "comments.json").write_text("[[]]")
            head_date = "2027-01-01T12:00:00Z"
            (root / "head.json").write_text(json.dumps({"commit": {"committer": {"date": head_date}}}))
            writes = root / "writes"
            for labels in ([{"name": "needs:decision"}], []):
                with self.subTest(labels=labels):
                    writes.write_text("")
                    (root / "pull.json").write_text(json.dumps(pull | {"labels": labels}))
                    subprocess.run(["bash", "-c", script], cwd=ROOT, env=env, check=True)
                    if labels:
                        self.assertIn("reasons=8:needs_decision\n", (root / "output").read_text())
                    self.assertEqual(writes.read_text().splitlines(), [] if labels else [
                        "label create factory:major-pending --color c26b00 --force",
                        f"issue edit 8 --repo {REPO} --add-label factory:major-pending",
                        f"issue comment 8 --repo {REPO} --body <!-- factory-dependabot-major:v1:{sha} -->",
                    ])

            env.update(EVENT_NAME="tick", NUMBERS="7\n8")
            writes.write_text("")
            (root / "output").write_text("")
            self.assertNotEqual(subprocess.run(["bash", "-c", script], cwd=ROOT, env=env).returncode, 0)
            self.assertIn("issue edit 8 ", writes.read_text())
            self.assertEqual((root / "output").read_text(), "reasons=7:dependabot_error\nskipped=7\ngh_operations=7\n")

            env.update(NUMBERS="8")
            for tier, body, marker, author, reply, label in [
                ("major", pull["body"], "major", 198982749, "Factory major review complete.", "factory:major-pending"),
                ("firebase", "Updates `firebase-ios-sdk` from 10.1 to 11.0", "decision", 49215128,
                 "/approve", "needs:decision"),
            ]:
                with self.subTest(tier=tier):
                    comments = [[{"body": f"<!-- factory-dependabot-{marker}:v1:{sha} -->", "user": {"id": 41898282},
                                  "id": 1, "created_at": "2027-01-01T00:00:00Z", "updated_at": "2027-01-01T00:00:00Z"},
                                 {"body": reply, "user": {"id": author}, "id": 2,
                                  "created_at": "2027-01-02T00:00:00Z", "updated_at": "2027-01-02T00:00:00Z"}]]
                    (root / "comments.json").write_text(json.dumps(comments))
                    event = {"id": 3, "actor": {"id": 41898282}, "label": {"name": label},
                             "event": "labeled", "created_at": "2027-01-01"}
                    (root / "events.json").write_text(json.dumps([[event]]))
                    for current in (label, "factory:dependabot-ready"):
                        writes.write_text("")
                        (root / "pull.json").write_text(json.dumps(pull | {"body": body, "labels": [{"name": current}]}))
                        subprocess.run(["bash", "-c", script], cwd=ROOT, env=env, check=True)
                        if current == label:
                            self.assertIn(f"--remove-label {label}", writes.read_text())
                            self.assertIn("--add-label factory:dependabot-ready", writes.read_text())
                        else:
                            self.assertEqual(writes.read_text(), "")
                    # A later hold cannot be cleared by replaying the old approval.
                    (root / "events.json").write_text(json.dumps([[event | {"created_at": "2027-01-03"}]]))
                    (root / "pull.json").write_text(json.dumps(pull | {"body": body, "labels": [{"name": label}]}))
                    subprocess.run(["bash", "-c", script], cwd=ROOT, env=env, check=True)
                    self.assertEqual(writes.read_text(), "")

            label = "factory:major-pending"
            phrase = "Factory major review complete."
            receipt_date = "2027-01-01T00:00:00Z"
            fresh = "2027-01-02T00:00:00Z"
            receipt = {"id": 1, "user": {"id": 41898282}, "body": f"<!-- factory-dependabot-major:v1:{sha} -->",
                       "created_at": receipt_date, "updated_at": receipt_date}
            event = {"id": 3, "actor": {"id": 41898282}, "label": {"name": label},
                     "event": "labeled", "created_at": receipt_date}
            (root / "events.json").write_text(json.dumps([[event]]))
            (root / "pull.json").write_text(json.dumps(pull | {"labels": [{"name": label}]}))
            for name, body, author, timestamp, accepted in [
                ("plain", phrase, 198982749, fresh, True),
                ("quoted reply", f"> @copilot review this\n\n{phrase}", 198982749, fresh, True),
                ("trailing quote", f"{phrase}\r\n  > quoted text\r\n \r\n", 198982749, fresh, True),
                ("quote only", f"> {phrase}", 198982749, fresh, False),
                ("trailing text", f"{phrase}\nExtra text", 198982749, fresh, False),
                ("wrong author", phrase, 49215128, fresh, False),
                ("stale", phrase, 198982749, "2027-01-01T06:00:00Z", False),
                ("same time as head", phrase, 198982749, head_date, False),
            ]:
                reply = {"id": 2, "body": body, "user": {"id": author},
                         "created_at": timestamp, "updated_at": timestamp}
                (root / "comment.json").write_text(json.dumps(reply))
                (root / "comments.json").write_text(json.dumps([[receipt, reply]]))
                for trigger in ("issue_comment", "tick"):
                    with self.subTest(case=name, trigger=trigger):
                        writes.write_text("")
                        subprocess.run(
                            ["bash", "-c", script], cwd=ROOT, check=True,
                            env=env | {"EVENT_NAME": trigger, "PR_NUMBER": "8", "COMMENT_ID": "2"},
                        )
                        self.assertEqual(writes.read_text().splitlines(), [
                            f"issue edit 8 --repo {REPO} --remove-label factory:major-pending",
                            "label create factory:dependabot-ready --color 146b3a --force",
                            f"issue edit 8 --repo {REPO} --add-label factory:dependabot-ready",
                        ] if accepted else [])

            label = "needs:decision"
            firebase = pull | {"body": "Updates `firebase-ios-sdk` from 10.1 to 11.0", "labels": [{"name": label}]}
            (root / "pull.json").write_text(json.dumps(firebase))
            receipt["body"] = f"<!-- factory-dependabot-decision:v1:{sha} -->"
            for author in (42, 49215128):
                reply = {"id": 2, "body": "/approve", "user": {"id": author, "login": "factory-lead"},
                         "created_at": fresh, "updated_at": fresh}
                (root / "comment.json").write_text(json.dumps(reply))
                (root / "comments.json").write_text(json.dumps([[receipt, reply]]))
                writes.write_text("")
                subprocess.run(
                    ["bash", "-c", script], cwd=ROOT, check=True,
                    env=env | {"EVENT_NAME": "issue_comment", "PR_NUMBER": "8", "COMMENT_ID": "2",
                               "FACTORY_OWNER_LOGIN": "Factory-Lead"},
                )
                self.assertEqual(writes.read_text().splitlines(), [
                    f"issue edit 8 --repo {REPO} --remove-label needs:decision",
                    "label create factory:dependabot-ready --color 146b3a --force",
                    f"issue edit 8 --repo {REPO} --add-label factory:dependabot-ready",
                ] if author == 42 else [])

    def test_config_excludes_generated_locks_and_limits_grouped_updates(self):
        result = subprocess.run(
            ["ruby", "-ryaml", "-rjson", "-e",
             'puts JSON.generate(YAML.safe_load(File.read(ARGV[0]))["updates"])',
             str(ROOT / ".github/dependabot.yml")],
            check=True, stdout=subprocess.PIPE, text=True,
        )
        actions, swift = json.loads(result.stdout)
        self.assertIn("**/*.lock.yml", actions["exclude-paths"])
        self.assertEqual([actions["open-pull-requests-limit"], swift["open-pull-requests-limit"]], [3, 3])
        self.assertEqual(actions["cooldown"]["default-days"], 7)
        self.assertEqual(swift["cooldown"]["default-days"], 7)
        self.assertEqual(
            {kind for group in actions["groups"].values() for kind in group["update-types"]},
            {"major", "minor", "patch"},
        )
        self.assertEqual(
            {kind for group in swift["groups"].values() for kind in group["update-types"]},
            {"major", "minor", "patch"},
        )

    def test_dependabot_triage_uses_trusted_events_and_live_api_state(self):
        source = (ROOT / ".github/workflows/factory-dependabot.yml").read_text()
        self.assertNotIn("pull_request_target:", source)
        self.assertIn("workflow_run:", source)
        self.assertIn("workflow_dispatch:", source)
        self.assertIn("commits/$RUN_SHA/pulls", source)
        self.assertIn('ref: main', source)
        self.assertNotIn("GH_AW_AGENT_TOKEN", source)


if __name__ == "__main__":
    unittest.main()
