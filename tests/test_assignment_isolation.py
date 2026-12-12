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
    ("factory-assign.yml", "assign"): "3e5b2795a29e8f2f33c9785fd271e09764449a0cd411d75ddaee3827763b7de2",
    ("factory-canary.yml", "hashes"): "9edec7411754eefc25a28586061b2ae929c90853f4c893929c33ef4044a7c384",
    ("factory-watchdog.yml", "nudge"): "04503dcc68bc9cd074e03e683ea026b576b3b4a74e3fae00d2d5f5c0dd610e13",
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
    def test_assignment_secret_is_referenced_only_by_isolated_jobs(self):
        found = set()
        paths = sorted([*WORKFLOWS.glob("*.yml"), *WORKFLOWS.glob("*.yaml")])
        for path in paths:
            workflow = load_workflow(path)
            self.assertNotRegex(
                json.dumps({k: v for k, v in workflow.items() if k != "jobs"}),
                re.compile("GH_AW_AGENT_TOKEN", re.IGNORECASE),
            )
            for name, job in workflow["jobs"].items():
                environment = job.get("environment")
                if isinstance(environment, dict):
                    environment = environment.get("name")
                self.assertTrue(environment is None or isinstance(environment, str), (path, name))
                self.assertFalse(isinstance(environment, str) and "${{" in environment, (path, name))
                if path.name == "factory-watchdog.yml" and name in {"prepare", "arm"}:
                    self.assertEqual(job.get("uses"), "./.github/workflows/factory-auto-merge.yml")
                    self.assertEqual(job.get("secrets"), {
                        "FACTORY_APP_PRIVATE_KEY": "${{ secrets.FACTORY_APP_PRIVATE_KEY }}",
                    }, (path, name))
                else:
                    self.assertNotIn("uses", job, (path, name))
                self.assertFalse(str(job.get("secrets", "")).lower() == "inherit", (path, name))
                key = (path.name, name)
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
                self.assertEqual(len(job.get("steps", [])), 1)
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
