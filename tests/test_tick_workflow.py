import unittest

from tests.test_assignment_isolation import WORKFLOWS, load_workflow


class TickWorkflowTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.workflow = load_workflow(WORKFLOWS / "factory-tick.yml")

    def test_every_restart_event_reaches_protected_main(self):
        events = self.workflow["true"]
        self.assertIn("workflow_dispatch", events)
        self.assertEqual(events["schedule"], [{"cron": "7,37 * * * *"}, {"cron": "23 4 * * *"}])
        self.assertEqual(set(events["issues"]["types"]),
                         {"opened", "labeled", "closed", "assigned", "unassigned"})
        self.assertEqual(set(events["issue_comment"]["types"]), {"created", "edited", "deleted"})
        self.assertEqual(set(events["pull_request"]["types"]), {"closed", "labeled"})
        self.assertEqual(set(events["workflow_run"]["workflows"]),
                         {"CI", "CI iOS", "Factory Planner"})
        self.assertEqual(events["workflow_run"]["types"], ["completed"])

    def test_tick_owns_automatic_reconciliation(self):
        for lane in ("watchdog", "assign", "decisions", "auto-merge", "dependabot"):
            with self.subTest(lane=lane):
                workflow = load_workflow(WORKFLOWS / f"factory-{lane}.yml")
                self.assertEqual(set(workflow.get("true", workflow.get("on"))), {"workflow_call", "workflow_dispatch"})

    def test_dashboard_relays_only_pr_signals_without_interfering_with_refreshes(self):
        dashboard = load_workflow(WORKFLOWS / "factory-dashboard.yml")
        source = dashboard["true"]["workflow_run"]
        self.assertIn(self.workflow["name"], source["workflows"])
        self.assertEqual(source["types"], ["completed"])
        jobs = dashboard["jobs"]
        wake = jobs["wake"]
        self.assertEqual(wake["if"], "github.ref == 'refs/heads/main' && github.event_name == 'workflow_run' && "
                         "github.event.workflow_run.name == 'Factory tick' && "
                         "github.event.workflow_run.path == '.github/workflows/factory-tick.yml' && "
                         "github.event.workflow_run.event == 'pull_request'")
        self.assertEqual(wake["permissions"], {"actions": "write"})
        self.assertEqual(wake["steps"], [{"env": {"GH_TOKEN": "${{ github.token }}"},
                         "run": 'gh workflow run factory-tick.yml --repo "$GITHUB_REPOSITORY" --ref main'}])
        self.assertIn("github.event.workflow_run.name == 'Factory tick' && "
                      "github.event.workflow_run.event == 'pull_request' && format('-wake-{0}', github.run_id)",
                      dashboard["concurrency"]["group"])
        self.assertIn("(github.event.workflow_run.name != 'Factory tick' || "
                      "github.event.workflow_run.event != 'pull_request')", jobs["budget"]["if"])
        self.assertNotIn("needs", wake)
        self.assertEqual(jobs["build"]["needs"], "budget")
        self.assertIn("needs.budget.outputs.reporting == 'true'", jobs["build"]["if"])
        self.assertEqual(jobs["deploy"]["needs"], "build")

    def test_duplicates_coalesce_only_with_equivalent_pending_runs(self):
        self.assertEqual(self.workflow["concurrency"], {
            "group": "${{ (inputs.dry_run || github.event.workflow_run.display_title == 'Factory smoke probe') "
                     "&& format('factory-tick-smoke-{0}', github.run_id) || "
                     "github.ref == 'refs/heads/main' && github.event_name != 'pull_request' "
                     "&& 'factory-tick' || 'factory-tick-signal' }}",
            "cancel-in-progress": False,
        })
        jobs = self.workflow["jobs"]
        for sweep in ("watchdog", "assign", "decisions", "dependabot", "retro"):
            call = jobs[sweep]
            guard = ("github.ref == 'refs/heads/main' && github.event_name != 'pull_request' "
                     "&& github.event.workflow_run.display_title != 'Factory smoke probe'")
            forwarded = {"tick": True, "dry_run": "${{ inputs.dry_run == true }}"}
            if sweep == "assign":
                self.assertEqual(call["if"], "${{ !cancelled() && " + guard + " }}")
                self.assertEqual(call["needs"], "watchdog")
                self.assertEqual(call["with"], {**forwarded, "recovery_clear":
                                 "${{ needs.watchdog.outputs.recovery_clear == 'true' && github.run_attempt == 1 }}"})
            elif sweep == "retro":
                self.assertEqual(call["needs"], "budget")
                self.assertEqual(call["if"], "${{ !cancelled() && " + guard +
                                 " && (inputs.dry_run || needs.budget.outputs.reporting == 'true') }}")
                self.assertEqual(call["with"], forwarded)
            else:
                self.assertEqual(call["if"], guard)
                self.assertNotIn("needs", call)
                self.assertEqual(call["with"], forwarded)
            names = {"watchdog": ("FACTORY_APP_PRIVATE_KEY", "GH_AW_AGENT_TOKEN"),
                     "assign": ("GH_AW_AGENT_TOKEN",)}.get(sweep, ())
            self.assertEqual(call.get("secrets", {}), {key: "${{ secrets." + key + " }}" for key in names})
        inventory = jobs["inventory"]
        self.assertEqual(set(jobs["budget"]["needs"]), {"watchdog", "assign", "decisions", "dependabot"})
        self.assertEqual(set(inventory["needs"]), {"watchdog", "assign", "decisions", "dependabot", "budget", "retro"})
        self.assertIn("!cancelled()", inventory["if"])
        self.assertIn("github.event.workflow_run.display_title != 'Factory smoke probe'", inventory["if"])
        self.assertEqual(inventory["concurrency"], {
            "group": "${{ inputs.dry_run && format('factory-watchdog-smoke-{0}', github.run_id) || 'factory-watchdog' }}",
            "cancel-in-progress": False,
        })

    def test_restart_sleeps_and_dispatches_without_a_racy_run_lookup(self):
        restart = self.workflow["jobs"]["restart"]
        self.assertEqual(restart["needs"], "inventory")
        self.assertEqual(restart["permissions"], {"actions": "write", "contents": "read"})
        self.assertIn("needs.inventory.outputs.pending != 'false'", restart["if"])
        self.assertIn("github.event.workflow_run.display_title != 'Factory smoke probe'", restart["if"])
        self.assertIn("!inputs.dry_run", restart["if"])
        checkout, dispatch = restart["steps"]
        self.assertEqual(checkout["with"], {"ref": "main", "persist-credentials": False})
        self.assertEqual(dispatch["run"].splitlines(), ["sleep 300", "python3 -m scripts.factory.tick --restart"])
