import copy
import hashlib
import json
from pathlib import Path
import re
import subprocess
import unittest


ROOT = Path(__file__).resolve().parents[1]
WORKFLOWS = ROOT / ".github/workflows"
ASSIGNMENT_JOBS = {
    ("factory-assign.yml", "assign"): "db88a0bf3b3c442e18655773b82f3da8bcea347ff669fdc7b524776f6915ef96",
    ("factory-canary.yml", "hashes"): "fb8f7807cf06b2f204c4d038ebc6d89554d566c4b1acbac5f44df61f3cd26be5",
    ("factory-watchdog.yml", "nudge"): "780a9f78e311c40339aaba61d21d1043107f24fe61fd1988dc5c93b16c0d6920",
}
CALL_SECRETS = {
    "factory-assign.yml": ("GH_AW_AGENT_TOKEN",),
    "factory-watchdog.yml": ("FACTORY_APP_PRIVATE_KEY", "GH_AW_AGENT_TOKEN"),
    "factory-auto-merge.yml": ("FACTORY_APP_PRIVATE_KEY",),
}
CALL_TARGETS = {
    **{("factory-tick.yml", name): f"factory-{name}.yml"
       for name in ("assign", "watchdog", "decisions", "dependabot", "retro")},
    **{("factory-watchdog.yml", phase): "factory-auto-merge.yml" for phase in ("prepare", "arm")},
}


def expressions(value):
    if isinstance(value, str):
        yield from re.findall(r"\$\{\{(.*?)\}\}", value, re.DOTALL)
    elif isinstance(value, dict):
        for key, entry in value.items():
            yield from expressions(key)
            yield from expressions(entry)
    elif isinstance(value, list):
        for entry in value:
            yield from expressions(entry)


def static_secret_access(expression):
    remaining = re.sub(r"\bsecrets\s*\.\s*[a-z_][a-z0-9_]*\b", "", expression, flags=re.IGNORECASE)
    return not re.search(r"\bsecrets\b", remaining, re.IGNORECASE)


def reviewed_job(job, key):
    digest = hashlib.sha256(json.dumps(job, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
    return digest == ASSIGNMENT_JOBS.get(key)


def load_workflow(path):
    result = subprocess.run(
        ["ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.safe_load_file(ARGV[0]))", str(path)],
        check=True, stdout=subprocess.PIPE, text=True,
    )
    return json.loads(result.stdout)


class AssignmentIsolationTests(unittest.TestCase):
    def assert_reviewed_call(self, key, job):
        target = CALL_TARGETS[key]
        self.assertEqual(job.get("uses"), "./.github/workflows/" + target)
        bindings = {name: "${{ secrets." + name + " }}" for name in CALL_SECRETS.get(target, ())}
        self.assertEqual(job.get("secrets", {}), bindings)
        rest = {k: v for k, v in job.items() if k != "secrets"}
        self.assertNotRegex(json.dumps(rest), re.compile(r"\bsecrets\b|GH_AW_AGENT_TOKEN|FACTORY_APP_PRIVATE_KEY", re.I))
        guard = ("github.ref == 'refs/heads/main' && github.event_name != 'pull_request' "
                 "&& github.event.workflow_run.display_title != 'Factory smoke probe'")
        dry_run = "${{ inputs.dry_run == true }}"
        if key == ("factory-tick.yml", "assign"):
            self.assertEqual(rest["if"], "${{ !cancelled() && " + guard + " }}")
            self.assertEqual(rest["needs"], "watchdog")
            self.assertEqual(rest["with"], {"tick": True, "dry_run": dry_run, "recovery_clear":
                             "${{ needs.watchdog.outputs.recovery_clear == 'true' && github.run_attempt == 1 }}"})
        elif key[0] == "factory-tick.yml":
            self.assertEqual(rest["if"], guard)
            self.assertEqual(rest["with"], {"tick": True, "dry_run": dry_run})
        elif key[1] == "prepare":
            self.assertEqual(rest["needs"], "watchdog")
            self.assertEqual(rest["if"], "${{ !cancelled() && needs.watchdog.outputs.tick == 'true' && github.run_attempt == 1 }}")
            self.assertEqual(rest["with"], {"phase": "prepare", "dry_run": dry_run, "recovery_clear":
                             "${{ needs.watchdog.outputs.recovery_clear == 'true' }}"})
        else:
            self.assertEqual(rest["needs"], "elect")
            self.assertEqual(rest["if"], "needs.elect.outputs.valid == 'true' && github.run_attempt == 1")
            self.assertEqual(rest["with"], {
                "phase": "arm", "dry_run": dry_run,
                **{k: "${{ needs.elect.outputs." + k + " }}" for k in ("candidate", "head", "base")},
            })

    def test_assignment_secret_is_referenced_only_by_isolated_jobs(self):
        found = set()
        calls = set()
        paths = sorted([*WORKFLOWS.glob("*.yml"), *WORKFLOWS.glob("*.yaml")])
        for path in paths:
            workflow = load_workflow(path)
            metadata = {k: v for k, v in workflow.items() if k != "jobs"}
            triggers = metadata.get("on", metadata.get("true"))
            if isinstance(triggers, dict):
                declared = (triggers.get("workflow_call") or {}).pop("secrets", {})
                self.assertEqual(declared, {name: {"required": True} for name in CALL_SECRETS.get(path.name, ())})
            self.assertNotRegex(
                json.dumps(metadata), re.compile("GH_AW_AGENT_TOKEN|FACTORY_APP_PRIVATE_KEY", re.IGNORECASE),
            )
            for name, job in workflow["jobs"].items():
                environment = job.get("environment")
                if isinstance(environment, dict):
                    environment = environment.get("name")
                self.assertTrue(environment is None or isinstance(environment, str), (path, name))
                self.assertFalse(isinstance(environment, str) and "${{" in environment, (path, name))
                key = (path.name, name)
                if key in CALL_TARGETS:
                    self.assert_reviewed_call(key, job)
                    self.assertIsNone(environment)
                    calls.add(key)
                    continue
                self.assertNotIn("uses", job, key)
                self.assertNotIn("secrets", job, key)
                if isinstance(environment, str) and environment.casefold() == "factory-assign":
                    self.assertIn(key, ASSIGNMENT_JOBS)
                if not re.search("GH_AW_AGENT_TOKEN", json.dumps(job), re.IGNORECASE):
                    self.assertFalse(isinstance(environment, str) and environment.casefold() == "factory-assign")
                    continue
                found.add(key)
                self.assertIn(key, ASSIGNMENT_JOBS)
                self.assertEqual(environment, "factory-assign")
                self.assertEqual(job.get("permissions"), {"checks": "read", "pull-requests": "read"} if name == "nudge" else {})
                self.assertEqual(job.get("runs-on"), "ubuntu-24.04")
                self.assertEqual(len(job.get("steps", [])), {"assign": 3, "hashes": 2}.get(name, 1))
                if name == "hashes":
                    real, smoke = job["steps"]
                    self.assertEqual(real["if"], "${{ !inputs.dry_run }}")
                    self.assertEqual(smoke["if"], "inputs.dry_run")
                    self.assertEqual(smoke["env"], {"HAS_CREDENTIAL": "${{ secrets.GH_AW_AGENT_TOKEN != '' }}"})
                if name == "assign":
                    probe = job["steps"][1]
                    self.assertEqual(probe["shell"], "python3 -I {0}")
                    self.assertEqual(probe["env"], {
                        "GH_TOKEN": "${{ secrets.GH_AW_AGENT_TOKEN }}",
                        "FACTORY_OWNER_LOGIN": "${{ vars.FACTORY_OWNER_LOGIN || 'kivarsha' }}",
                    })
                step = job["steps"][0]
                self.assertNotIn("uses", step)
                self.assertIsInstance(step.get("run"), str)
                binding = "ASSIGNMENT_CANARY" if name == "hashes" else "GH_TOKEN"
                if name == "nudge":
                    binding = "COMMENT_TOKEN"
                    self.assertEqual(step["env"]["GH_TOKEN"], "${{ github.token }}")
                self.assertEqual(step["env"][binding], "${{ secrets.GH_AW_AGENT_TOKEN }}")
                self.assertTrue(reviewed_job(job, key), (path, name))
        self.assertEqual(found, set(ASSIGNMENT_JOBS))
        self.assertEqual(calls, set(CALL_TARGETS))

    def test_forwarding_rejects_other_gates_targets_and_secret_access(self):
        key = ("factory-tick.yml", "assign")
        original = load_workflow(WORKFLOWS / key[0])["jobs"][key[1]]
        for changed in (
            {"uses": "./.github/workflows/factory-decisions.yml"},
            {"if": "true"}, {"secrets": "inherit"}, {"secrets": {}},
            {"secrets": {"GH_AW_AGENT_TOKEN": "${{ secrets.FACTORY_APP_PRIVATE_KEY }}"}},
            {"secrets": original["secrets"] | {"OTHER": "${{ secrets.OTHER }}"}},
            {"with": {"tick": "${{ secrets.GH_AW_AGENT_TOKEN != '' }}"}},
        ):
            with self.subTest(changed=changed), self.assertRaises(AssertionError):
                self.assert_reviewed_call(key, original | changed)

    def test_secret_access_is_static_across_workflows(self):
        for path in [*WORKFLOWS.glob("*.yml"), *WORKFLOWS.glob("*.yaml")]:
            workflow = load_workflow(path)
            for expression in expressions(workflow):
                self.assertTrue(static_secret_access(expression), (path, expression))

    def test_rejects_dynamic_secret_access(self):
        for expression in ("toJSON(secrets)", "secrets['GH_AW_AGENT_TOKEN']",
                           "fromJSON(toJSON(secrets)).GH_AW_AGENT_TOKEN", "format('{0}', secrets)"):
            self.assertFalse(static_secret_access(expression))
        self.assertTrue(static_secret_access("secrets.GITHUB_TOKEN || secrets.COPILOT_GITHUB_TOKEN"))

    def test_isolated_job_rejects_unreviewed_script_env_and_action_changes(self):
        for key in ASSIGNMENT_JOBS:
            original = load_workflow(WORKFLOWS / key[0])["jobs"][key[1]]
            for mutation in ("repo script", "env", "composite action"):
                with self.subTest(key=key, mutation=mutation):
                    altered = copy.deepcopy(original)
                    if mutation == "repo script":
                        altered["steps"][0]["run"] += "\n./scripts/untrusted"
                    elif mutation == "env":
                        altered["steps"][0]["env"]["EXTRA"] = "${{ secrets.COPILOT_GITHUB_TOKEN }}"
                    else:
                        altered["steps"].append({"uses": "./.github/actions/untrusted"})
                    self.assertFalse(reviewed_job(altered, key))

    def test_live_planner_does_not_reference_assignment_secret(self):
        for name in ("factory-planner.md", "factory-planner.lock.yml"):
            text = (WORKFLOWS / name).read_text()
            self.assertNotRegex(text, re.compile("GH_AW_AGENT_TOKEN", re.IGNORECASE))
            for expression in expressions(text):
                self.assertTrue(static_secret_access(expression), (name, expression))
