import json
import os
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from datetime import datetime, timezone

from scripts.factory import autonomy, model_resolver as r

PINS = {"opus": "claude-opus-5.5", "sonnet": "claude-sonnet-5.5", "astra": "gpt-6.2-astra", "sol": "gpt-6.2-sol"}


def model(id, **extra):
    endpoint = "/chat/completions" if id.startswith("claude") else "/responses"
    return {"id": id, "preview": False, "model_picker_enabled": True, "vendor": "OpenAI",
            "supported_endpoints": [endpoint]} | extra


class ResolverTests(unittest.TestCase):
    def test_newest_ga_that_answers_wins_and_variants_never_do(self):
        listed = [model(m) for m in PINS.values()] + [
            model("gpt-6.3-astra"), model("gpt-6-astra"), model("gpt-6.4-astra", preview=True),
            model("gpt-6.5-astra", model_picker_enabled=False), model("gpt-6.3-sol-fast"),
            model("gpt-6.3-sol", vendor="Experimental"), model("claude-opus-6", preview=True)]
        asked = []
        self.assertEqual(r.resolve(listed, PINS, lambda m: asked.append(m["id"]) or True), {"astra": "gpt-6.3-astra"})
        self.assertNotIn("gpt-6.4-astra", asked)
        # The newer model refuses the factory token: keep the pin.
        self.assertEqual(r.resolve(listed, PINS, lambda m: m["id"] != "gpt-6.3-astra"), {})

    def test_pin_that_stops_answering_falls_back_to_the_newest_older_that_answers(self):
        # Guard: a bump to gpt-6.3-astra whose role runs fail model-unavailable reverts on the next check.
        pins = PINS | {"astra": "gpt-6.3-astra"}
        listed = [model(m) for m in pins.values()] + [model("gpt-6.2-astra"), model("gpt-6-astra")]
        self.assertEqual(r.resolve(listed, pins, lambda m: m["id"] != "gpt-6.3-astra"), {"astra": "gpt-6.2-astra"})
        # Unlisted pin is still probed directly, never dropped for being missing from the list.
        unlisted = [m for m in listed if m["id"] != "gpt-6.3-astra"]
        self.assertEqual(r.resolve(unlisted, pins, lambda m: True), {})
        self.assertEqual(r.resolve(listed, pins, lambda m: False), {})

    def test_transient_errors_decide_nothing(self):
        for code in (429, 500, 503):
            error = r.urllib.error.HTTPError("u", code, "x", {}, None)
            with self.subTest(code=code), patch.object(r.urllib.request, "urlopen", side_effect=error), \
                    self.assertRaises(r.Transient):
                r.answers(model("gpt-6.3-astra"), "t")
        error = r.urllib.error.HTTPError("u", 400, "x", {}, None)
        with patch.object(r.urllib.request, "urlopen", side_effect=error):
            self.assertFalse(r.answers(model("gpt-6.3-astra"), "t"))

    def test_bump_regenerates_every_workflow_pin_from_models_yml(self):
        root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        with tempfile.TemporaryDirectory() as tmp:
            os.makedirs(f"{tmp}/.github/factory")
            os.makedirs(f"{tmp}/.github/workflows")
            for name in [".github/factory/models.yml"] + [f".github/workflows/factory-{w}.md" for w in r.WORKFLOWS]:
                with open(f"{root}/{name}", encoding="utf-8") as src, open(f"{tmp}/{name}", "w", encoding="utf-8") as dst:
                    dst.write(src.read())
            run = lambda *args: subprocess.run(  # noqa: E731
                ["ruby", f"{root}/scripts/factory/models.rb", f"{tmp}/.github/factory/models.yml", *args],
                capture_output=True, text=True)
            # The daily bump edits the live models.yml, so expected pins come from the copy, never a literal.
            opus = json.loads(run("--families").stdout)["opus"]
            self.assertEqual(run("--set", json.dumps({"astra": "gpt-9.1-astra"})).returncode, 0)
            self.assertEqual(run("--write", tmp).returncode, 0)
            self.assertEqual(run("plan_critic").stdout.strip(), "gpt-9.1-astra")
            self.assertEqual(run("planner").stdout.strip(), f"{opus}?effort=high")
            self.assertEqual(run("--check", tmp).returncode, 0)
            with open(f"{tmp}/.github/workflows/factory-planner.md", encoding="utf-8") as text:
                self.assertEqual(text.read().count("gpt-9.1-astra"), 2)
            sonnet = json.loads(run("--families").stdout)["sonnet"]
            with open(f"{tmp}/.github/workflows/factory-review.md", encoding="utf-8") as text:
                self.assertIn(f"  model: ${{{{ inputs.mode == 'last' && 'gpt-9.1-astra' || '{sonnet}' }}}}\n", text.read())
            for bad in ({"astra": "claude-opus-9"}, {"haiku": "claude-haiku-5.5"}, {"sol": "gpt-6.3-sol-fast"}):
                with self.subTest(bad=bad):
                    self.assertNotEqual(run("--set", json.dumps(bad)).returncode, 0)

    def test_daily_dispatch_once_per_utc_day(self):
        now, posted = datetime(2026, 12, 17, 23, 0, tzinfo=timezone.utc), []
        runs = {"workflow_runs": [{"created_at": "2026-12-16T23:30:00Z"}]}
        with patch.object(autonomy, "api", lambda path: runs), \
                patch.object(autonomy, "write_json", lambda path, method, payload: posted.append(path)):
            self.assertTrue(autonomy.dispatch_models("o/r", now))
            runs["workflow_runs"][0]["created_at"] = "2026-12-17T00:13:00Z"
            self.assertFalse(autonomy.dispatch_models("o/r", now))
        self.assertEqual(posted, ["repos/o/r/actions/workflows/factory-models.yml/dispatches"])


if __name__ == "__main__":
    unittest.main()
