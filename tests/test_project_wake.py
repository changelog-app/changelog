import json
import os
import tempfile
import unittest
from datetime import datetime, timezone
from unittest.mock import patch

from scripts.factory import autonomy, project_wake as pw

NOW = datetime(2026, 12, 23, 9, 30, tzinfo=timezone.utc)


def run(created, status="completed"):
    return {"created_at": created, "status": status}


class ProjectWakeTests(unittest.TestCase):
    def call(self, runs, halted=False, enabled=True):
        writes = []
        def api(path):
            if "issues?labels=factory%3Ahalt" in path:
                return [{"number": 1}] if halted else []
            return {"workflow_runs": runs}
        result = pw.dispatch("example/project", NOW, api, lambda *args: writes.append(args), enabled)
        return result, writes

    def test_dispatches_only_when_overdue_idle_enabled_and_not_halted(self):
        old = [run("2026-12-23T08:24:00Z")]
        result, writes = self.call(old)
        self.assertEqual(result, NOW)
        self.assertEqual(writes, [("repos/example/project/actions/workflows/factory-project.yml/dispatches", "POST",
                                   {"ref": "main"})])
        for runs, kw in (([run("2026-12-23T08:40:00Z")], {}),                       # recent, any outcome
                         ([run("2026-12-23T08:00:00Z", "queued")], {}),             # one already waiting
                         ([run("2026-12-23T07:00:00Z", "in_progress")], {}),        # one already running
                         (old, {"halted": True}), (old, {"enabled": False})):
            with self.subTest(runs=runs, kw=kw):
                self.assertEqual(self.call(runs, **kw), (None, []))

    def test_first_run_is_due(self):
        self.assertTrue(pw.due([], NOW))

    def test_every_autonomy_wake_asks_once_with_the_sync_switch(self):
        steps = ["open_findings", "main_ci", "dispatch_agent_qa", "dispatch_models", "nightly", "qa_age"]
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as event:
            json.dump({}, event)
        for value, enabled in (("on", True), ("", False)):
            with self.subTest(value=value), patch.dict(os.environ, GH_REPO="example/project", EVENT="issues",
                                                         GITHUB_EVENT_PATH=event.name, FACTORY_PROJECT_SYNC=value), \
                    patch.object(autonomy.device_test, "main", return_value=0), \
                    patch.object(pw, "dispatch", return_value=None) as ask:
                with patch.multiple(autonomy, **{name: (lambda *a, **k: False) for name in steps}):
                    autonomy.main(["daily"])
                self.assertEqual(ask.call_count, 1)
                self.assertEqual(ask.call_args.args[-1], enabled)
        os.unlink(event.name)


if __name__ == "__main__":
    unittest.main()
