import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from tests.factory_fixtures import REPO


WORKFLOW = Path(__file__).resolve().parents[1] / ".github/workflows/factory-auto-merge.yml"
SHA = "a" * 40
BASE = "b" * 40
OTHER_SHA = "c" * 40
TRUSTED = ["factory/invariants", "factory/privacy", "factory/plan-scope", "factory/review"]
ARM = f"pr merge 7 --repo {REPO} --auto --merge --match-head-commit {SHA}"
DISARM = f"pr merge 7 --repo {REPO} --disable-auto"
READY = f"pr ready 7 --repo {REPO}"
CLOSE = f"pr close 7 --repo {REPO} --comment Closing this draft because Copilot marked the work blocked."
DRAFT = f"pr ready 7 --repo {REPO} --undo"
REPO_OWNER, REPO_NAME = REPO.split("/")
LINK = {"number": 9, "repository": {"owner": {"login": REPO_OWNER}, "name": REPO_NAME}}
NOTICE = "Copilot reported blocked work in #7. The issue stays open for manual review."
KEPT = "Keeping this draft open because it contains changes beyond toolchain pins. The blocker needs manual review."
PR_NOTICE = f"api --method POST repos/{REPO}/issues/7/comments -f body={KEPT} --silent"
LEGACY = {"enabled_by": {"login": "github-actions[bot]"}}
WORK = [
    {"event": event, "created_at": f"2026-01-01T00:0{i}:00Z", "performed_via_github_app": {"id": 1143301}}
    for i, event in enumerate(("copilot_work_started", "copilot_work_finished"))
]
CHECKS = [{"name": name, "state": "SUCCESS"} for name in ("ci-core", "ci-ios")]
RUNS = [{"name": item["name"], "status": "completed", "conclusion": "success", "app": {"id": 1}}
        for item in CHECKS]
PINS = [{"context": name, "integration_id": 123} for name in TRUSTED]
BOUND = [{"name": name, "status": "completed", "conclusion": "success", "app": {"id": 123},
          "head_sha": SHA, "external_id": f"factory:v1:7:{BASE}:{SHA}"} for name in TRUSTED]


class AutoMergeWorkflowTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        source = subprocess.run(
            ["ruby", "-ryaml", "-rjson", "-e",
             'puts JSON.generate(YAML.safe_load(File.read(ARGV[0])))',
             str(WORKFLOW)], check=True, stdout=subprocess.PIPE, text=True,
        )
        workflow = json.loads(source.stdout)
        cls.triggers = workflow.get("on", workflow.get("true"))
        cls.relay = workflow["jobs"]["relay"]
        cls.job = workflow["jobs"]["enable"]
        cls.steps = {step["name"]: step for step in cls.job["steps"]}
        cls.script = cls.steps["Reconcile native auto-merge"]["run"]

    def execute(
        self, pull, *, run_sha=SHA, conclusion="success", event_name="workflow_run",
        phase="arm", candidate="7", head=SHA, base=BASE, main=BASE, failed_merge_state=None, using_app=True,
        verified=False, timeline=WORK, inline=(), checks=CHECKS, runs=RUNS, after_checks=None,
        after_ready=None, required=("ci-core", "ci-ios"), after_disarm=None, sweep=(7,), ready_timeline=None,
        pins=(), merge_state="CLEAN", after_arm=None, fail_api="", writer="", ready_runs=None, extra_rules=(),
        ready_rules=None, second_runs=None, second_pull=None, second_checks=None, checks_exit=0,
        links=(), issue=None, issue_comments=(), parked_label_exists=True, file_pages=((),), pr_comments=(),
        after_files=None, recovery_clear=True,
    ):
        with tempfile.TemporaryDirectory(dir=Path.cwd()) as directory:
            root = Path(directory)
            (root / "pull.json").write_text(json.dumps(pull))
            if second_pull is not None:
                (root / "pull-8.json").write_text(json.dumps(second_pull))
            (root / "after.json").write_text(json.dumps(failed_merge_state or pull))
            for name, value in {
                "timeline": [timeline], "inline": [inline], "checks": checks,
                "runs": [{"check_runs": runs, "total_count": len(runs)}],
                "rules": [[{"type": "required_status_checks", "parameters": {
                    "required_status_checks": [{"context": n, "integration_id": 1} for n in required] + list(pins),
                }}, *extra_rules]], "after-ready": after_ready or pull | {"draft": False},
                "after-disarm": after_disarm or pull | {"auto_merge": None},
                "merge-state": {"mergeStateStatus": merge_state, "headRefOid": SHA, "baseRefOid": BASE},
                "after-arm": after_arm or pull | {"state": "closed"},
                "links": {"closingIssuesReferences": links},
                "issue": issue or {"state": "open", "labels": []}, "issue-comments": [issue_comments],
                "files": file_pages, "pr-comments": [pr_comments],
            }.items():
                (root / name).write_text(json.dumps(value))
            if after_checks is not None:
                (root / "after-checks").write_text(json.dumps(after_checks))
            if after_files is not None:
                (root / "after-files").write_text(json.dumps(after_files))
            if ready_timeline is not None:
                (root / "ready-timeline").write_text(json.dumps([ready_timeline]))
            if ready_runs is not None:
                (root / "ready-runs").write_text(json.dumps([{"check_runs": ready_runs, "total_count": len(ready_runs)}]))
            if second_runs is not None:
                (root / "second-runs").write_text(json.dumps([{"check_runs": second_runs, "total_count": len(second_runs)}]))
            if second_checks is not None:
                (root / "second-checks").write_text(json.dumps(second_checks))
            if ready_rules is not None:
                (root / "ready-rules").write_text(json.dumps(ready_rules))
            gh = root / "gh"
            gh.write_text(
                "#!/bin/sh\n"
                "cd \"$FIXTURE_ROOT\" || exit 1\n"
                "case \"$*\" in *\"$FAIL_API\"*) [ -z \"$FAIL_API\" ] || exit 1 ;; esac\n"
                "case \"$1\" in\n"
                "  api)\n"
                "    case \"$*\" in\n"
                "      *\"issues/9/\"*|*\"issues/9\"|*\"labels/factory%3Aparked\"*) "
                "[ \"$GH_TOKEN\" = workflow-token ] || exit 1; "
                "case \"$*\" in *\"--method POST\"*) printf '%s\\n' \"$*\" >> calls ;; "
                "*\"comments?\"*) cat issue-comments ;; *\"issues/9\") cat issue ;; "
                "*) [ \"$PARKED_LABEL_EXISTS\" = true ] ;; esac ;;\n"
                "      *\"pulls?state=open&base=main&per_page=100\"*) printf '%s\\n' \"$SWEEP\" ;;\n"
                "      *\"issues/\"*\"/timeline?per_page=100\") cat timeline ;;\n"
                "      *\"issues/7/comments\"*) [ \"$GH_TOKEN\" = app-token ] || exit 1; "
                "case \"$*\" in *\"--method POST\"*) printf '%s\\n' \"$*\" >> calls ;; *) cat pr-comments ;; esac ;;\n"
                "      *\"pulls/\"*\"/comments?per_page=100\") cat inline ;;\n"
                "      *\"pulls/7/files?per_page=100\") [ ! -f after-files ] || mv after-files pull.json; cat files ;;\n"
                "      *\"rules/branches/main\") cat rules ;;\n"
                "      *\"git/ref/heads/main --jq .object.sha\") echo \"$MAIN_SHA\" ;;\n"
                "      'api apps/github-actions --jq .id') echo 15368 ;;\n"
                f"      *\"commits/{SHA}/check-runs?filter=latest&per_page=100\"|"
                f"*\"commits/{OTHER_SHA}/check-runs?filter=latest&per_page=100\") cat runs ;;\n"
                "      *pulls/7|*pulls/8) nr=${2##*/}; if [ -f failed ]; then cat after.json; "
                "elif [ -f \"armed-$nr\" ]; then [ \"$FAIL_API\" != after-arm ] && cat after-arm; "
                "elif [ -f \"disarmed-$nr\" ]; then cat after-disarm; "
                "elif [ -f \"pull-$nr.json\" ]; then "
                "if [ -f \"ready-$nr\" ]; then jq '.draft = false' \"pull-$nr.json\"; else cat \"pull-$nr.json\"; fi; "
                "elif [ -f \"ready-$nr\" ]; then cat after-ready; else cat pull.json; fi ;;\n"
                "      *) echo \"unmatched API: $*\" >&2; exit 1 ;;\n"
                "    esac ;;\n"
                "  label) [ \"$GH_TOKEN\" = workflow-token ] || exit 1; printf '%s\\n' \"$*\" >> calls ;;\n"
                "  pr) [ \"$GH_TOKEN\" = app-token ] || exit 1; shift; "
                "if [ \"$1\" = view ]; then case \"$*\" in "
                "*'--json closingIssuesReferences') cat links ;; "
                "*'--json mergeStateStatus,baseRefOid,headRefOid') cat merge-state ;; *) exit 1 ;; esac; exit; fi; "
                "if [ \"$1\" = checks ]; then [ ! -f after-checks ] || mv after-checks pull.json; "
                "if [ \"$2\" = 8 ] && [ -f second-runs ]; then mv second-runs runs; fi; "
                "if [ \"$2\" = 8 ] && [ -f second-checks ]; then cat second-checks; else cat checks; fi; "
                "exit \"$CHECKS_EXIT\"; fi; printf 'pr %s\\n' \"$*\" >> calls; "
                "if [ \"$FAIL_MERGE\" = true ]; then touch failed; exit 1; fi; "
                "case \"$*\" in ready*) touch \"ready-$2\"; [ ! -f ready-timeline ] || mv ready-timeline timeline; "
                "[ ! -f ready-rules ] || mv ready-rules rules; "
                "[ ! -f ready-runs ] || mv ready-runs runs ;; *--match-head-commit*) touch \"armed-$2\" ;; "
                "*--disable-auto) touch \"disarmed-$2\" ;; esac ;;\n"
                "  *) exit 1 ;;\n"
                "esac\n"
            )
            gh.chmod(0o755)
            env = os.environ | {
                "PATH": f"{root}:{os.environ['PATH']}", "FIXTURE_ROOT": str(root),
                "GITHUB_OUTPUT": str(root / "output"),
                "PHASE": phase, "CANDIDATE": candidate, "HEAD": head, "BASE": base, "MAIN_SHA": main,
                "GH_REPO": REPO, "EVENT_NAME": event_name,
                "RUN_SHA": run_sha, "RUN_CONCLUSION": conclusion,
                "ALLOWED_AUTHORS": '["kivarsha"]',
                "FACTORY_APP_ID": writer, "FAIL_API": fail_api,
                "CHECKS_EXIT": str(checks_exit),
                "MIGRATION_VERIFIED": str(verified).lower(),
                "SWEEP": "\n".join(map(str, sweep)),
                "FAIL_MERGE": str(failed_merge_state is not None).lower(),
                "GH_TOKEN": "app-token" if using_app else "",
                "ISSUE_TOKEN": "workflow-token",
                "PARKED_LABEL_EXISTS": str(parked_label_exists).lower(),
                "RECOVERY_CLEAR": str(recovery_clear).lower(),
            }
            result = subprocess.run(["bash", "-c", self.script], env=env, capture_output=True, text=True)
            calls = (root / "calls").read_text().splitlines() if (root / "calls").exists() else []
            outputs = dict(line.split("=", 1) for line in (root / "output").read_text().splitlines()) \
                if (root / "output").exists() else {}
            self.nominees = json.loads(outputs["nominees"]) if "nominees" in outputs else None
            self.skipped = outputs.get("skipped", "").split()
            self.reasons = outputs.get("reasons", "").split()
            self.operations = int(outputs.get("gh_operations", 0))
            return result.returncode, calls

    def eligible_pull(self, **overrides):
        pull = {
            "state": "open", "base": {"ref": "main", "sha": BASE}, "head": {
                "sha": SHA, "repo": {"full_name": REPO},
            },
            "draft": False, "labels": [], "changed_files": 0,
            "user": {"login": "kivarsha", "type": "User", "id": 1},
            "auto_merge": None,
        }
        pull.update(overrides)
        return pull

    def test_sweep_arms_the_live_head_even_when_trigger_is_stale(self):
        status, calls = self.execute(self.eligible_pull())
        self.assertEqual(status, 0)
        self.assertEqual(calls, [ARM])

        status, calls = self.execute(self.eligible_pull(), run_sha=OTHER_SHA, conclusion="failure")
        self.assertEqual(status, 0)
        self.assertEqual(calls, [ARM])

    def test_prepare_readies_and_nominates_draft_after_ci(self):
        pull = self.eligible_pull(draft=True, assignees=[{"id": 198982749}])
        pending_checks = [CHECKS[0], CHECKS[1] | {"state": "IN_PROGRESS"}]
        pending_runs = [RUNS[0], RUNS[1] | {"status": "in_progress", "conclusion": None}]
        self.assertEqual(self.execute(pull, checks=pending_checks, runs=pending_runs), (0, []))
        self.assertEqual(self.reasons, ["7:checks_waiting"])

        self.assertEqual(self.execute(pull, phase="prepare"), (0, [READY]))
        self.assertEqual(self.nominees, {"7": SHA})
        self.assertEqual(self.reasons, [])

    def test_only_exact_factory_revert_can_enter_merge_lane(self):
        labels = [{"name": "factory:revert"}, {"name": "factory:unblocker"}]
        app = {"type": "Bot", "id": 368122559, "login": "changelog-factory[bot]"}
        pull = self.eligible_pull(user=app, labels=labels)
        pull["head"]["ref"] = "fix/smoke-revert-123"
        self.assertEqual(self.execute(pull), (0, [ARM]))
        for amended in (
            {"user": app | {"id": 42}}, {"user": app | {"login": "other[bot]"}},
            {"head": pull["head"] | {"ref": "fix/smoke-revert-123-other"}},
            {"head": pull["head"] | {"repo": {"full_name": "example/fork"}}},
            {"labels": labels[:1]}, {"labels": labels[1:]},
            {"labels": labels + [{"name": "factory:halt"}]},
        ):
            with self.subTest(amended=amended):
                self.assertEqual(self.execute(pull | amended), (0, []))

    def test_prepare_preserves_eligible_queued_pr_and_filters_unsafe_heads(self):
        queued = self.eligible_pull(auto_merge={"enabled_by": {"login": "factory-app[bot]"}})
        halted = queued | {"labels": [{"name": "factory:halt"}]}
        self.assertEqual(self.execute(queued, phase="prepare", sweep=(7, 8), second_pull=halted),
                         (0, [DISARM.replace(" 7 ", " 8 ")]))
        self.assertEqual(self.nominees, {"7": SHA})
        self.assertEqual(self.hardened(queued, phase="prepare"), (0, []))
        self.assertEqual(self.nominees, {"7": SHA})

    def test_bootstrap_binds_candidate_to_live_head_and_main(self):
        for options in ({"head": OTHER_SHA}, {"base": OTHER_SHA}, {"main": OTHER_SHA}, {"candidate": "9"}):
            with self.subTest(options=options):
                self.assertEqual(self.execute(self.eligible_pull(auto_merge=LEGACY), **options), (0, [DISARM]))
                self.assertEqual(self.execute(self.eligible_pull(), **options), (0, []))
        self.assertEqual(self.execute(self.eligible_pull(auto_merge=LEGACY), verified=True,
                                      after_disarm=self.eligible_pull(base={"ref": "main", "sha": OTHER_SHA})),
                         (0, [DISARM]))
        armed = self.eligible_pull(auto_merge={"enabled_by": {"login": "factory-app[bot]"}})
        self.assertEqual(self.execute(armed, main=OTHER_SHA), (0, [DISARM]))
        self.assertEqual(self.execute(armed, fail_api="/git/ref/heads/main"), (1, [DISARM]))

    def test_pinned_behind_head_can_be_nominated_but_only_arms_after_update(self):
        behind = self.eligible_pull(mergeable_state="behind")
        behind["head"]["sha"] = OTHER_SHA
        behind["base"]["sha"] = OTHER_SHA
        other = self.eligible_pull(mergeable_state="clean")
        for request, writes in ((None, []), ({"enabled_by": {"login": "factory-app[bot]"}}, [DISARM])):
            with self.subTest(request=request):
                self.assertEqual(self.hardened(behind | {"auto_merge": request}, phase="prepare",
                                               sweep=(7, 8), second_pull=other), (0, writes))
                self.assertEqual(self.nominees, {"7": OTHER_SHA, "8": SHA})
        self.assertEqual(self.hardened(behind, head=OTHER_SHA, merge_state="BEHIND"), (0, []))
        self.assertEqual(self.hardened(self.eligible_pull(mergeable_state="clean")), (0, [ARM]))
        self.assertEqual(self.execute(behind, phase="prepare"), (0, []))
        self.assertEqual(self.nominees, {"7": OTHER_SHA})

    def test_arm_sweeps_non_candidate_first_and_fails_closed(self):
        queued = self.eligible_pull(auto_merge=LEGACY)
        other_disarm = DISARM.replace(" 7 ", " 8 ")
        self.assertEqual(self.execute(self.eligible_pull(), sweep=(7, 8), second_pull=queued),
                         (0, [other_disarm, ARM]))
        rotated = self.eligible_pull(head=queued["head"] | {"sha": OTHER_SHA})
        self.assertEqual(self.execute(queued, candidate="8", head=OTHER_SHA, sweep=(8, 7), second_pull=rotated),
                         (0, [DISARM, ARM.replace(" 7 ", " 8 ").replace(SHA, OTHER_SHA)]))
        for failure in ("pulls/8", other_disarm):
            with self.subTest(failure=failure):
                status, calls = self.execute(queued, sweep=(7, 8), second_pull=queued, fail_api=failure)
                self.assertNotEqual(status, 0)
                self.assertIn(DISARM, calls)
                self.assertNotIn(ARM, calls)
        for candidate, status in (("", 0), ("bad", 1)):
            self.assertEqual(self.execute(queued, candidate=candidate, head="", base="", sweep=(7, 8)),
                             (status, [DISARM, other_disarm]))

    def test_surviving_completion_reconciles_both_open_prs(self):
        pull = self.eligible_pull(draft=True, assignees=[{"id": 198982749}])
        second = pull | {"head": pull["head"] | {"sha": OTHER_SHA}}
        # PR 7's pending completion was replaced by PR 8's. Only PR 8's event runs.
        self.assertEqual(self.execute(pull, phase="prepare", run_sha=OTHER_SHA, sweep=(7, 8), second_pull=second),
                         (0, [READY, READY.replace(" 7 ", " 8 ")]))
        self.assertEqual(self.nominees, {"7": SHA, "8": OTHER_SHA})
        self.assertEqual(self.execute(pull, phase="prepare", run_sha=OTHER_SHA, conclusion="failure", sweep=(7, 8),
                                      second_checks=[CHECKS[0] | {"state": "FAILURE"}],
                                      second_pull=second | {"draft": False, "auto_merge": LEGACY}),
                         (0, [READY, DISARM.replace(" 7 ", " 8 ")]))
        self.assertEqual(self.nominees, {"7": SHA})

    def test_direct_events_only_relay_to_main(self):
        self.assertEqual(set(self.triggers), {"workflow_dispatch", "workflow_call"})
        self.assertIn("!inputs.phase", self.relay["if"])
        self.assertIn("!inputs.dry_run", self.relay["if"])
        self.assertEqual(self.steps["Reconcile native auto-merge"]["if"], "${{ !inputs.dry_run }}")
        probe = self.steps["Read merge queue with the writer token"]
        self.assertEqual(probe["if"], "inputs.dry_run")
        self.assertEqual(probe["env"], {"GH_TOKEN": "${{ steps.app-token.outputs.token }}"})
        self.assertEqual(probe["run"], 'gh api --paginate "repos/$GITHUB_REPOSITORY/pulls?state=open&base=main&per_page=100" --silent')
        self.assertIn("refs/heads/main", self.relay["if"])
        self.assertEqual(self.relay["steps"][0]["run"],
                         'gh workflow run factory-watchdog.yml --repo "$GH_REPO" --ref main -f merge_only=true')
        self.assertIn("inputs.phase == 'prepare' || inputs.phase == 'arm'", self.job["if"])
        self.assertIn("github.run_attempt == 1", self.job["if"])

    def test_superseded_completion_never_overrides_live_required_checks(self):
        queued = self.eligible_pull(auto_merge={"enabled_by": {"login": "factory-app[bot]"}})
        self.assertNotIn("RUN_CONCLUSION", self.steps["Reconcile native auto-merge"]["env"])
        for state, exit_code in (("IN_PROGRESS", 8), ("SUCCESS", 0), ("FAILURE", 1), ("CANCELLED", 1)):
            checks = [CHECKS[0], CHECKS[1] | {"state": state}]
            red = exit_code == 1
            opts = {"checks": checks, "checks_exit": exit_code, "conclusion": "cancelled"}
            with self.subTest(state=state):
                self.assertEqual(self.execute(queued, phase="prepare", **opts), (0, [DISARM] if red else []))
                self.assertEqual(self.nominees, {} if red else {"7": SHA})
                self.assertEqual(self.execute(queued, **opts), (0, [DISARM] if red else []))
                self.assertEqual(self.execute(self.eligible_pull(), **opts), (0, [] if red else [ARM]))

    def test_migrates_one_legacy_arm_only_with_verified_working_app(self):
        pull = self.eligible_pull(auto_merge=LEGACY)
        self.assertEqual(self.execute(pull, verified=False), (0, []))
        self.assertEqual(self.execute(pull, checks=[CHECKS[0] | {"state": "FAILURE"}], verified=False), (0, [DISARM]))
        for login in ("owner", "factory-app[bot]"):
            self.assertEqual(self.execute(self.eligible_pull(auto_merge={"enabled_by": {"login": login}}),
                                          verified=True), (0, []))
        self.assertEqual(self.execute(pull, event_name="schedule", verified=True, sweep=(7, 8)),
                         (0, [DISARM.replace(" 7 ", " 8 "), DISARM, ARM]))
        self.assertEqual(self.execute(pull, verified=True, after_disarm=self.eligible_pull(
            labels=[{"name": "factory:halt"}])), (0, [DISARM]))

    def test_halt_disables_existing_auto_merge(self):
        status, calls = self.execute(self.eligible_pull(
            labels=[{"name": "factory:halt"}],
            auto_merge={"enabled_at": "2026-01-01T00:00:00Z"},
        ))
        self.assertEqual(status, 0)
        self.assertEqual(calls, [DISARM])

    def test_merge_race_only_ignores_failures_when_pull_is_closed(self):
        pull = self.eligible_pull(auto_merge=LEGACY)
        status, calls = self.execute(pull, verified=True, failed_merge_state=pull | {"state": "closed"})
        self.assertEqual(status, 0)
        self.assertEqual(calls, [DISARM])

        status, calls = self.execute(pull, verified=True, failed_merge_state=pull)
        self.assertNotEqual(status, 0)
        self.assertEqual(calls, [DISARM])

    def test_uses_trusted_events_without_pull_request_target_or_checkout(self):
        source = WORKFLOW.read_text()
        self.assertNotIn("pull_request_target:", source)
        self.assertIn("workflow_call:", source)
        self.assertNotIn("schedule:", source)
        self.assertNotIn("actions/checkout", source)

    def test_mint_failure_never_falls_back_to_workflow_token(self):
        secret = "FACTORY_APP_PRIVATE_KEY"
        self.assertEqual(self.triggers["workflow_call"]["secrets"], {secret: {"required": True}})
        self.assertEqual(self.job["environment"], "factory-write")
        self.assertEqual(self.steps["Mint factory write token"]["with"]["private-key"], "${{ secrets.FACTORY_APP_PRIVATE_KEY }}")
        self.assertNotIn("continue-on-error", self.steps["Mint factory write token"])
        env = self.steps["Reconcile native auto-merge"]["env"]
        self.assertEqual(env["GH_TOKEN"], "${{ steps.app-token.outputs.token }}")
        status, calls = self.execute(self.eligible_pull(), using_app=False)
        self.assertNotEqual(status, 0)
        self.assertEqual(calls, [])

    def test_prepare_skips_failed_ready_but_evaluates_next_pr(self):
        draft = self.eligible_pull(draft=True, assignees=[{"id": 198982749}])
        self.assertEqual(self.execute(draft, phase="prepare", sweep=(7, 8), second_pull=draft,
                                      fail_api="pr ready 7"), (0, [READY.replace(" 7 ", " 8 ")]))
        self.assertEqual(self.skipped, ["7"])
        self.assertEqual(self.nominees, {"8": SHA})
        self.assertGreater(self.operations, 2)

    def test_only_completed_authorized_drafts_mark_ready(self):
        pull = self.eligible_pull(draft=True, assignees=[{"id": 198982749}])
        self.assertEqual(self.execute(pull), (0, [READY, ARM]))
        self.assertEqual(self.execute(pull | {"assignees": []}), (0, []))
        for label in ("factory:parked", "needs:decision", "factory:rejected"):
            self.assertEqual(self.execute(pull | {"labels": [{"name": label}]}), (0, []))
        self.assertEqual(self.execute(pull | {"draft": False, "title": "Blocked: storage",
                                               "auto_merge": LEGACY}), (0, [DISARM]))
        for change in ({"title": "Blocked: storage"}, {"head": pull["head"] | {"sha": "b" * 40}},
                       {"assignees": []}, {"labels": [{"name": "factory:halt"}]}):
            with self.subTest(change=change):
                self.assertEqual(self.execute(pull, after_checks=pull | change), (0, []))
                self.assertEqual(self.execute(pull, after_ready=pull | change | {"draft": False}), (0, [READY]))

    def test_blocked_draft_parks_linked_issue_before_closing_even_on_red_ci(self):
        pull = self.eligible_pull(draft=True, title="Blocked: storage", assignees=[{"id": 198982749}])
        self.assertEqual(self.execute(pull, links=[LINK], recovery_clear=False), (0, []))
        self.assertEqual(self.execute(
            pull, conclusion="failure", links=[LINK], parked_label_exists=False,
        ), (0, [
            f"label create factory:parked --repo {REPO}",
            f"api --method POST repos/{REPO}/issues/9/labels -f labels[]=factory:parked --silent",
            f"api --method POST repos/{REPO}/issues/9/comments -f body={NOTICE} --silent",
            CLOSE,
        ]))

    def test_blocked_draft_only_updates_a_single_open_local_issue(self):
        pull = self.eligible_pull(draft=True, title="Blocked: storage", user={"id": 198982749, "type": "Bot"})
        external = LINK | {"repository": {"owner": {"login": f"{REPO_OWNER}-fork"}, "name": REPO_NAME}}
        for options in ({"links": [external]}, {"links": [LINK, LINK | {"number": 10}]},
                        {"links": [LINK], "issue": {"state": "open", "labels": [{"name": "factory:halt"}]}},
                        {"links": [LINK], "issue": {"state": "closed", "labels": []}}):
            with self.subTest(options=options):
                self.assertEqual(self.execute(pull, event_name="schedule", **options), (0, [CLOSE]))
        self.assertEqual(self.execute(pull, links=[LINK], issue_comments=[{"user": {"id": 41898282}, "body": NOTICE}],
                                      issue={"state": "open", "labels": [{"name": "factory:parked"}]}), (0, [CLOSE]))

    def test_blocked_draft_with_only_toolchain_pin_closes(self):
        pull = self.eligible_pull(draft=True, title="Blocked: storage", assignees=[{"id": 198982749}],
                                  changed_files=1)
        self.assertEqual(self.execute(pull, file_pages=[[{"filename": ".swift-version", "status": "added"}]]),
                         (0, [CLOSE]))

    def test_blocked_pr_with_real_work_parks_and_keeps_draft(self):
        pull = self.eligible_pull(draft=True, title="Blocked: storage", assignees=[{"id": 198982749}],
                                  changed_files=2)
        files = [[{"filename": ".swift-version", "status": "modified"}],
                 [{"filename": "App/Feature.swift", "status": "removed"}]]
        parked = [f"api --method POST repos/{REPO}/issues/9/labels -f labels[]=factory:parked --silent",
                  f"api --method POST repos/{REPO}/issues/9/comments -f body={NOTICE} --silent"]
        self.assertEqual(self.execute(pull, file_pages=files, links=[LINK]), (0, parked + [PR_NOTICE]))
        self.assertEqual(self.execute(pull | {"draft": False}, file_pages=files, links=[LINK]),
                         (0, [DRAFT] + parked + [PR_NOTICE]))
        renamed = [[{"filename": ".swift-version", "previous_filename": "App/Feature.swift", "status": "renamed"}]]
        self.assertEqual(self.execute(pull | {"changed_files": 1}, file_pages=renamed), (0, [PR_NOTICE]))
        self.assertEqual(self.execute(pull, file_pages=files,
                                      pr_comments=[{"user": {"id": 41898282}, "body": KEPT}]), (0, []))

    def test_blocked_draft_with_unverified_diff_never_closes(self):
        pull = self.eligible_pull(draft=True, title="Blocked: storage", assignees=[{"id": 198982749}],
                                  changed_files=2)
        for options in ({"file_pages": [[{"filename": ".swift-version", "status": "added"}]]},
                        {"fail_api": "/files?"}):
            with self.subTest(options=options):
                self.assertEqual(self.execute(pull, links=[LINK], **options), (1, []))
                self.assertEqual(self.skipped, ["7"])

    def test_blocked_draft_with_stale_diff_never_closes(self):
        pull = self.eligible_pull(draft=True, title="Blocked: storage", assignees=[{"id": 198982749}])
        updated = pull | {"head": pull["head"] | {"sha": OTHER_SHA}, "changed_files": 1}
        self.assertEqual(self.execute(pull, links=[LINK], after_files=updated), (0, []))

    def test_blocked_closure_respects_author_scope_and_halt(self):
        pull = self.eligible_pull(draft=True, title="Blocked: storage", assignees=[{"id": 198982749}])
        for change in ({"assignees": []}, {"labels": [{"name": "factory:halt"}]},
                       {"head": pull["head"] | {"repo": {"full_name": f"{REPO_OWNER}-fork/{REPO_NAME}"}}}):
            with self.subTest(change=change):
                self.assertEqual(self.execute(pull | change, links=[LINK]), (0, []))

    def test_ambiguous_session_or_non_green_required_checks_keep_draft(self):
        pull = self.eligible_pull(draft=True, user={"id": 198982749, "type": "Bot"})
        mention = {"event": "reviewed", "submitted_at": WORK[-1]["created_at"], "body": "@copilot revise"}
        for options in (
            {"timeline": WORK[:1]}, {"timeline": WORK + [mention]},
            {"timeline": WORK + [{"event": "convert_to_draft", "created_at": WORK[-1]["created_at"]}]},
            {"timeline": [WORK[0], WORK[1] | {"performed_via_github_app": {"id": 1}}]},
            {"inline": [mention | {"updated_at": WORK[-1]["created_at"]}]},
            {"checks": [CHECKS[0] | {"state": "FAILURE"}]}, {"checks": CHECKS[:1]}, {"required": ("ci-core", "ci-ios", "extra")},
            {"runs": RUNS + [RUNS[1] | {"status": "queued"}]},
            {"runs": [RUNS[0], RUNS[1] | {"app": {"id": 2}}]},
        ):
            with self.subTest(options=options):
                self.assertEqual(self.execute(pull, **options), (0, []))
                self.assertEqual(self.reasons, ["7:session_waiting" if {"timeline", "inline"} & options.keys()
                                                else "7:checks_waiting"])

    def test_new_request_after_ready_blocks_later_sweeps_and_disarms_existing_request(self):
        pull = self.eligible_pull(assignees=[{"id": 198982749}])
        pending = WORK + [{"event": "commented", "created_at": "2026-01-01T00:02:00Z", "body": "@copilot revise"}]
        self.assertEqual(self.execute(pull | {"draft": True}, ready_timeline=pending), (0, [READY]))
        for timeline in (pending, WORK + [WORK[0] | {"created_at": "2026-01-01T00:03:00Z"}]):
            self.assertEqual(self.execute(pull, timeline=timeline, event_name="schedule"), (0, []))
            self.assertEqual(self.execute(pull | {"auto_merge": LEGACY}, timeline=timeline), (0, [DISARM]))
        self.assertEqual(self.execute(pull | {"assignees": []}, timeline=[], event_name="schedule"), (0, [ARM]))

    def hardened(self, pull=None, **options):
        opts = {"pins": PINS, "checks": CHECKS + [{"name": n, "state": "SUCCESS"} for n in TRUSTED],
                "runs": RUNS + BOUND}
        return self.execute(pull or self.eligible_pull(), **(opts | options))

    def test_large_rules_and_required_checks_do_not_overflow_argv(self):
        names = [f"synthetic-{n:04d}-" + "x" * 100 for n in range(1200)]
        checks = CHECKS + [{"name": name, "state": "SUCCESS"} for name in names]
        runs = RUNS + [{"name": name, "status": "completed", "conclusion": "success", "app": {"id": 1}}
                       for name in names]
        self.assertEqual(self.execute(self.eligible_pull(), required=("ci-core", "ci-ios", *names),
                                      checks=checks, runs=runs), (0, [ARM]))

    def test_only_complete_dedicated_app_pins_allow_enforcement(self):
        queued = self.eligible_pull(auto_merge={"enabled_by": {"login": "owner"}})
        self.assertEqual(self.hardened(queued, writer="124"), (0, []))
        self.assertEqual(self.hardened(queued, main=OTHER_SHA), (0, [DISARM]))
        self.assertEqual(self.hardened(queued, merge_state="BEHIND"), (0, [DISARM]))
        for options in ({"pins": PINS[:1]}, {"pins": PINS + PINS[:1]}, {"writer": "123"},
                        {"pins": [p | {"integration_id": None} for p in PINS]},
                        {"pins": [p | {"integration_id": 15368} for p in PINS]},
                        {"pins": PINS[:3] + [PINS[3] | {"integration_id": 124}]},
                        {"extra_rules": [{"type": "merge_queue"}]}):
            with self.subTest(options=options):
                status, calls = self.hardened(queued, **options)
                self.assertNotEqual(status, 0)
                self.assertEqual(calls, [DISARM])

    def test_bound_runs_must_be_unique_successful_and_current_for_this_pr(self):
        queued = self.eligible_pull(auto_merge=LEGACY)
        for replacement in ([], [BOUND[0], BOUND[0]], [BOUND[0] | {"app": {"id": 999}}],
                            [BOUND[0] | {"status": "in_progress"}], [BOUND[0] | {"conclusion": "failure"}],
                            [BOUND[0] | {"head_sha": BASE}], [BOUND[0] | {"external_id": f"factory:v1:8:{BASE}:{SHA}"}],
                            [BOUND[0] | {"external_id": f"factory:v1:7:{SHA}:{SHA}"}]):
            with self.subTest(replacement=replacement):
                self.assertEqual(self.hardened(queued, verified=True, runs=RUNS + BOUND[1:] + replacement), (0, [DISARM]))

    def test_enforced_rechecks_at_ready_and_arm(self):
        draft = self.eligible_pull(draft=True, assignees=[{"id": 198982749}])
        changed = draft | {"base": {"ref": "main", "sha": "c" * 40}}
        self.assertEqual(self.hardened(draft), (0, [READY, ARM]))
        self.assertEqual(self.hardened(draft, after_checks=changed), (0, []))
        self.assertEqual(self.hardened(draft, after_ready=changed | {"draft": False}), (0, [READY]))
        self.assertEqual(self.hardened(draft, ready_runs=RUNS), (0, [READY]))
        new_rules = [[{"type": "required_status_checks", "parameters": {"required_status_checks": PINS}}]]
        self.assertEqual(self.execute(draft, ready_rules=new_rules), (0, [READY]))
        self.assertEqual(self.hardened(after_checks=changed | {"draft": False}), (0, []))
        for state in ("BEHIND", "BLOCKED", "UNKNOWN"):
            self.assertEqual(self.hardened(merge_state=state), (0, []))
        self.assertEqual(self.hardened(after_arm=self.eligible_pull(auto_merge=LEGACY)), (0, [ARM, DISARM]))

    def test_enforced_legacy_migration_requires_verified_app_and_one_slot(self):
        legacy = self.eligible_pull(auto_merge=LEGACY)
        self.assertEqual(self.hardened(legacy, verified=False), (0, [DISARM]))
        second_runs = RUNS + [run | {"external_id": f"factory:v1:8:{BASE}:{SHA}"} for run in BOUND]
        self.assertEqual(self.hardened(legacy, verified=True, event_name="schedule", sweep=(7, 8), second_runs=second_runs),
                         (0, [DISARM.replace("merge 7", "merge 8"), DISARM, ARM]))

    def test_enforced_api_failures_withdraw_unsafe_requests(self):
        legacy = self.eligible_pull(auto_merge=LEGACY)
        for path in ("rules/branches/main", "apps/github-actions", f"api repos/{REPO}/pulls/7",
                     "check-runs?", "pr checks", "pr view", "after-arm"):
            with self.subTest(path=path):
                _, calls = self.hardened(legacy, verified=True, fail_api=path)
                self.assertEqual(calls, [DISARM, ARM, DISARM] if path == "after-arm" else [DISARM])


if __name__ == "__main__":
    unittest.main()
