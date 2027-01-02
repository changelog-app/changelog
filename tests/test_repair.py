import contextlib
from datetime import datetime, timedelta, timezone
import io
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

from tests.test_assignment_isolation import WORKFLOWS, load_workflow
from tests.factory_fixtures import FAILED_SESSION, RESTARTED, SUCCEEDED

REPO = "example/repo"
HEAD, BASE = "a" * 40, "b" * 40
RECENT = (datetime.now(timezone.utc) - timedelta(minutes=30)).strftime("%Y-%m-%dT%H:%M:%SZ")
LONG_AGO = (datetime.now(timezone.utc) - timedelta(hours=7)).strftime("%Y-%m-%dT%H:%M:%SZ")
REPOSITORY = {"full_name": REPO}
DESIGN = [{"name": "factory:design"}]
PR = {"number": 7, "state": "open", "title": "Synthetic", "assignees": [], "labels": DESIGN,  # Copilot repairs only designs.
      "user": {"id": 198982749, "type": "Bot"}, "mergeable_state": "dirty",
      "head": {"sha": HEAD, "ref": "copilot/x", "repo": REPOSITORY}, "base": {"sha": BASE, "repo": REPOSITORY, "ref": "main"}}
OWNER = {"id": 17, "login": "lead"}


class RepairTests(unittest.TestCase):
    def setUp(self):
        steps = load_workflow(WORKFLOWS / "factory-controller.yml")["jobs"]["repair"]["steps"]
        self.worker = {"__name__": "fixture"}
        exec(steps[0]["run"], self.worker)
        self.enterContext(patch.dict(os.environ, FACTORY_OWNER_LOGIN="lead"))

    def test_failed_copilot_session_ends_it_and_reposts_the_last_request_once(self):
        # #409: session died 20:08:27Z after 9 s; PR read "session running", no nudge; request re-posted by hand 22:31Z.
        def note(body, at):
            return {"user": OWNER, "body": body, "created_at": at, "updated_at": at}
        ask = note("@copilot Fix the failing ci-core test.", "2026-12-18T20:05:00Z")
        comments, pr = [ask], PR | {"mergeable_state": "clean"}
        def api(path, **_):
            return comments if "/comments?" in path else FAILED_SESSION if "/timeline?" in path else pr
        def post(path, token, body):
            comments.append(note(body, "2026-12-18T20:30:00Z"))
            return comments[-1]
        green = [{"check_runs": [{"id": 5, "name": "ci-core", "app": {"id": 15368}, "head_sha": HEAD,
                                  "status": "completed", "conclusion": "success"}]}]
        self.worker.update(api=api, queue=lambda *_: "clear", api_pages=lambda _: green, credential=post,
                           park=lambda *_: None, detail=lambda *_: "")
        self.assertTrue(self.worker["idle"](FAILED_SESSION))
        self.assertFalse(self.worker["idle"]([*FAILED_SESSION, RESTARTED]))
        self.assertFalse(self.worker["idle"]([*FAILED_SESSION, RESTARTED, SUCCEEDED | {"event": "copilot_work_finished_x"}]))
        for _ in range(2):
            self.worker["repair"](pr, REPO, [], 17, "synthetic")
        self.assertEqual([c["body"] for c in comments[1:]], [f"{ask['body']}\n\n<!-- factory-copilot-retry:v1:{HEAD} -->"])
        comments[1:] = [note("@copilot Fix ci-core.", "2026-12-18T22:31:00Z")]  # Owner already re-posted.
        self.worker["repair"](pr, REPO, [], 17, "synthetic")
        self.assertEqual(len(comments), 2)

    def test_ci_state_and_detail_read_the_newest_run_per_check_across_suites(self):
        # #553 1e94dfb 2026-12-22: a close/reopen left red runs in old suites beside the green one.
        def run(i, name, status="completed", conclusion="success"):
            return {"id": i, "name": name, "app": {"id": 15368}, "head_sha": HEAD, "status": status,
                    "conclusion": conclusion}
        new = [run(4, "ci-core"), run(5, "ci-ios-test")]
        pages = [{"check_runs": new}, {"check_runs": [run(1, "ci-core", conclusion="failure"),
                                                      run(2, "ci-ios-test", conclusion="failure")]}]
        self.worker.update(api_pages=lambda _: pages, api=lambda *_, **__: [])
        self.assertEqual(self.worker["ci_state"](REPO, HEAD), "done")
        self.assertEqual(self.worker["detail"](REPO, HEAD, set()), "")
        new[1] = run(6, "ci-ios-test", "in_progress", None)  # A newer run still open blocks.
        self.assertEqual(self.worker["ci_state"](REPO, HEAD), "running")

    def test_one_post_per_head_two_per_pr_then_park_and_no_post_after_halt_or_session_start(self):
        comments, timeline = [], []
        red = PR | {"mergeable_state": "clean"}
        latest = red
        def api(path, **_):
            return comments if "/comments?" in path else timeline if "/timeline?" in path else latest
        def post(path, token, body):
            self.assertEqual((path, token), (f"repos/{REPO}/issues/7/comments", "synthetic"))
            comments.append({"user": OWNER, "body": body, "created_at": "t", "updated_at": "t"})
            return comments[-1]
        parked = []
        def runs(path):
            head = path.split("/commits/")[1].split("/")[0]
            return [{"check_runs": [{"id": 5, "name": "ci-core", "app": {"id": 15368}, "head_sha": head,
                                     "status": "completed", "conclusion": "failure"}]}]
        self.worker.update(api=api, queue=lambda *_: "clear", api_pages=runs, credential=post,
                           park=lambda issue, head: parked.append((issue, head)), detail=lambda *_: "")
        def wake():
            self.worker["repair"](latest, REPO, [], 17, "synthetic")
        for label in ("factory:halt", "factory:parked", "needs:decision", "factory:major-pending", "factory:stalled"):
            latest = red | {"labels": [{"name": label}]}
            wake()
        latest = red
        timeline.append({"event": "copilot_work_started", "created_at": "t", "performed_via_github_app": {"id": 1143301}})
        wake()
        self.assertEqual(comments, [])
        timeline.clear()
        for head, count in [(HEAD, 1), (HEAD, 1), ("c" * 40, 2), ("d" * 40, 2)]:
            latest = red | {"head": PR["head"] | {"sha": head}}
            wake()
            self.assertEqual(len(comments), count)
        self.assertEqual(parked, [(f"repos/{REPO}/issues/7", "d" * 40)])
        # #252: labelling a PR via the issues API needs pull-requests: write; read-only made park 403 silently.
        self.assertEqual(load_workflow(WORKFLOWS / "factory-controller.yml")["jobs"]["repair"]["permissions"]["pull-requests"],
                         "write")
        comments.clear()
        self.worker["api"] = Mock(side_effect=[[], [], [], red, [], red, [], [], red | {"labels": [{"name": "factory:halt"}]}])
        self.worker["repair"](red, REPO, [], 17, "synthetic")
        self.assertFalse(comments)

    def test_red_shard_of_an_open_ci_run_waits_for_stop_and_nothing_parks_before_it(self):
        # #679 02:47Z: ci-ios-screens failed, the run was still open, so `stop` saw no red and repair parked the PR for a
        # simulator failure. #684 00:36Z: parked the same way before its diagnosis.
        comments, parked = [], []
        def post(path, token, body):
            comments.append({"user": OWNER, "body": body, "created_at": "t", "updated_at": "t"})
            return comments[-1]
        def runs(path):
            sha = path.split("/commits/")[1].split("/")[0]
            return [{"check_runs": [{"id": i, "name": name, "app": {"id": 15368}, "status": "completed", "head_sha": sha,
                                     "conclusion": "failure" if name == red else "success"}
                                    for i, name in enumerate(("ci-core", "ci-ios-screens"), 5)]}]
        self.worker.update(api=lambda path, **_: comments if "/comments?" in path else [] if "/timeline?" in path else latest,
                           queue=lambda *_: "clear", api_pages=runs, credential=post, detail=lambda *_: "",
                           park=lambda issue, head: parked.append(head[0]))
        def wake(sha, held=None):
            nonlocal latest
            latest = PR | {"mergeable_state": "clean", "head": PR["head"] | {"sha": sha * 40}}
            before = len(comments)
            self.worker["repair"](latest, REPO, [], 17, "synthetic", held)
            return len(comments) - before
        latest, red = None, "ci-ios-screens"
        self.assertEqual([wake("a", "running"), wake("a"), wake("b", "running"), wake("b")], [0, 1, 0, 1])
        red = "ci-core"  # Its push saves the Mac jobs that still run.
        comments.pop()
        self.assertEqual((wake("b", "running"), wake("c", "running"), parked), (1, 0, []))
        self.assertEqual((wake("c"), parked), (0, ["c"]))

    def test_a_failed_diagnosis_frees_the_head(self):
        from scripts.factory import diagnose
        comments = []
        def bot(body):
            return {"user": {"id": 41898282}, "body": body, "created_at": "t", "updated_at": "t"}
        def post(path, token, body):
            comments.append({"user": OWNER, "body": body, "created_at": "t", "updated_at": "t"})
            return comments[-1]
        def runs(path):
            return [{"check_runs": [{"id": 5, "name": "ci-ios-test", "app": {"id": 15368}, "status": "completed",
                                     "head_sha": path.split("/commits/")[1].split("/")[0], "conclusion": "failure"}]}]
        self.worker.update(api=lambda path, **_: comments if "/comments?" in path else [] if "/timeline?" in path else latest,
                           queue=lambda *_: "clear", api_pages=runs, credential=post, detail=lambda *_: "\n\nFailed: ci-ios-test.")
        def wake(sha, held=None):
            nonlocal latest
            latest = PR | {"mergeable_state": "clean", "head": PR["head"] | {"sha": sha * 40}}
            before = len(comments)
            self.worker["repair"](latest, REPO, [], 17, "synthetic", held)
            return len(comments) - before
        latest = None
        # #684: the head waits for its diagnosis; once that failed, conflict repair or a nudge may go.
        comments[:] = [bot(diagnose.REQUEST.format("f" * 40))]
        self.assertEqual(wake("f"), 0)
        comments.append(bot(f"x\n\n<!-- factory-diagnose-failed:v1:{'f' * 40} -->"))
        self.assertEqual(wake("f"), 1)
        comments[:] = [*comments[:2], comments[0]]  # Asked again.
        self.assertEqual(wake("f"), 0)

    def test_conflict_gets_own_budget_one_per_main_sha_three_per_head_never_park(self):
        # #296, #291: DIRTY after main moved (#248, #252), parked because red-CI rounds had spent the budget.
        # #240: a merge_conflict removal forms no merge group (beforeCommit null).
        event = {"__typename": "RemovedFromMergeQueueEvent", "reason": "MERGE_CONFLICT",
                 "actor": {"login": "github-merge-queue", "databaseId": 1}, "beforeCommit": None}
        live = [PR]
        def removed():
            return {"data": {"repository": {"pullRequest": {"headRefOid": live[0]["head"]["sha"], "mergeQueueEntry": None,
                    "autoMergeRequest": None, "timelineItems": {"nodes": [event]}}}}}
        red_nudges = [{"user": OWNER, "body": self.worker["message"](7, h, self.worker["PROBLEM"]),
                       "created_at": "t", "updated_at": "t"} for h in ("c" * 40, "d" * 40)]
        comments, parked, main = list(red_nudges), [], ["e" * 40]
        def api(path, **_):
            if path.endswith("/commits/main"):
                return {"sha": main[0]}
            return comments if "/comments?" in path else [] if "/timeline?" in path else live[0]
        def post(path, token, body):
            comments.append({"user": OWNER, "body": body, "created_at": "t", "updated_at": "t"})
            return comments[-1]
        self.worker.update(api=api, run=lambda *_: json.dumps(removed()), credential=post,
                           api_pages=lambda _: [{"check_runs": []}], park=lambda *a: parked.append(a))
        for sha in ("e" * 40, "e" * 40, "f" * 40, "1" * 40, "2" * 40):
            main[0] = sha
            self.worker["repair"](PR, REPO, [], 17, "synthetic")
        nudges = [c["body"] for c in comments[2:]]
        self.assertEqual(nudges, [self.worker["conflict_text"](7, HEAD, s) for s in ("e" * 40, "f" * 40, "1" * 40)])
        self.assertTrue(nudges[0].startswith(f"@copilot `main` moved to {'e' * 40} and PR #7 now conflicts"))
        self.assertEqual(parked, [])
        self.assertEqual(self.worker["budget"](comments, 7, HEAD, 17), {"c" * 40, "d" * 40})
        # #328: Copilot resolved 3 nudges (new head each), then sat DIRTY 74 min. A resolved nudge is progress.
        live[0] = PR | {"head": PR["head"] | {"sha": "9" * 40}}
        main[0] = "3" * 40
        self.worker["repair"](live[0], REPO, [], 17, "synthetic")
        self.assertEqual(comments[-1]["body"], self.worker["conflict_text"](7, "9" * 40, "3" * 40))
        main[0] = "1" * 40  # Never twice for one main SHA, even on a new head.
        live[0] = PR | {"head": PR["head"] | {"sha": "8" * 40}}
        self.worker["repair"](live[0], REPO, [], 17, "synthetic")
        self.assertEqual(len(comments), 6)

    def test_one_request_lists_every_failed_test_of_both_shards(self):
        # Coordinator 2026-12-25: Copilot can't run the app; #679 got one failure per round.
        def note(message, title=""):
            return {"annotation_level": "failure", "path": "QuickLogUITests/A.swift", "start_line": 7, "title": title, "message": message}
        names = [f"QuickLogScreenshotTests.test{c}" for c in "ABCDEF"]
        many = "Tests failed: " + ", ".join(f"{n}{i}" for i in range(9) for n in names) + "."  # Longer than an assertion's cap.
        notes = {5: [note("Process completed with exit code 65."), note(many),
                     *[note(f"{n} is wrong", n) for n in names[:4]]],
                 6: [note("Process completed with exit code 65."), note(f"Tests failed: {', '.join(names[4:])}."),
                     *[note(f"{n} is wrong", n) for n in names[4:]]]}
        failed = {"app": {"id": 15368}, "head_sha": HEAD, "status": "completed", "conclusion": "failure"}
        self.worker.update(api=lambda path, **_: notes[int(path.split("/check-runs/")[1].split("/")[0])],
                           api_pages=lambda _: [{"check_runs": [failed | {"id": 5, "name": "ci-ios-test"},
                                                                failed | {"id": 6, "name": "ci-ios-screens"}]}])
        text = self.worker["detail"](REPO, HEAD, None)
        for n, job in zip(names, ["ci-ios-test"] * 4 + ["ci-ios-screens"] * 2):
            self.assertIn(f"\n- {job} QuickLogUITests/A.swift:7: {n}: {n} is wrong", text)
        self.assertIn(many, text)
        self.assertNotIn("exit code", text)
        self.assertTrue(text.endswith("These are all failed tests of these jobs. Fix them all in one push."), text)
        full = notes[6]
        core = {"id": 7, "name": "ci-core"}  # It stops at its first red command, so the names it gives are no full list.
        for named, end in (("", "Fix them all in one push."), ("SyncFixtureTests", "so later tests may fail too.")):
            notes[7] = [note("Process completed with exit code 1."), *[note("wrong", named)] * bool(named)]
            with patch.dict(self.worker, api_pages=lambda _: [{"check_runs": [failed | core, failed | {"id": 6, "name": "ci-ios-screens"}]}]):
                self.assertTrue(self.worker["detail"](REPO, HEAD, None).endswith(end), named)
        for short in ([note("Fast fail: ci-ios-test failed first; this shard stopped.")], full[2:],  # Stopped; no list.
                      [*full, note("A test run ended early (exit 1), so later tests did not run; this shard stopped.")]):
            notes[6] = short
            self.assertTrue(self.worker["detail"](REPO, HEAD, None).endswith("CI stopped early, so later tests may fail too."))

    def test_a_builder_pr_gets_two_fix_rounds_that_start_by_themselves_once_switched_on(self):
        # Owner 2026-12-28 (ADR 0026).
        old, ids = "c" * 40, iter(range(100, 999))
        def bot(body, minutes=60, **more):
            at = (datetime.now(timezone.utc) - timedelta(minutes=minutes)).strftime("%Y-%m-%dT%H:%M:%SZ")
            return {"id": next(ids), "user": {"id": 41898282}, "body": body, "created_at": at, "updated_at": at} | more
        def reviewed(head, verdict="must-fix", minutes=60, name="review", **more):
            answer = bot(f"Factory {name} (v1) {head}\n\nVerdict: {verdict}\n\nMust-fix:\n- x\n", minutes, **more)
            return [answer, bot(f"<!-- factory-review-result:v1:5:{answer['id']} -->")]
        def spent(head, minutes=90):
            return bot(f"Fix round 1 of 2.\n\n<!-- factory-builder-fix:v1:{head} -->", minutes)
        clean = PR | {"mergeable_state": "clean", "labels": [], "user": {"id": 368122559, "type": "Bot", "login": "app"},
                      "head": PR["head"] | {"ref": "mac-builder/70-900"}}
        done = {"name": "ci-core", "app": {"id": 15368}, "head_sha": HEAD, "id": 5, "status": "completed", "conclusion": "success"}
        red, runs = done | {"conclusion": "failure"}, []
        def rounds(comments=(), pr=clean, check=done, held=(), idea=(), builds=(), timeline=(), live=None, switch="on", fails=None, more=(), halted=(), checked=(7,), queue="clear", mac=((7, HEAD, "e" * 40, False),)):
            """(note, who was asked): `builder` with the idea's number, `copilot`, `repair` for a design, or nobody."""
            said, asked = [], []
            def api(path, **_):
                number = int(re.search(r"/(?:pulls|issues)/([78])\b|$", path)[1] or 0)
                path = re.sub(r"/(pulls|issues)/8\b", r"/\1/7", path)
                for end, answer in ((f"pulls/{7}", (live or pr) if said_pulls else pr), ("comments?per_page=100", list(comments)), ("commits/main", {"sha": "e" * 40}),
                                    ("issues/70", {"state": "open", "labels": [{"name": "factory:parked"}]} | dict(idea)),
                                    ("issues?labels=factory%3Ahalt&state=open&per_page=1", list(halted)), ("runs?per_page=100", {"workflow_runs": list(builds)}), ("timeline?per_page=100", list(timeline))):
                    if path.endswith(end):
                        if end.startswith("pulls"):
                            said_pulls.append(path)
                            return answer | {"number": number}
                        return answer
                self.fail(path)
            def gh(args, input, env, check, **_):
                self.assertEqual((args[-3], env["GH_TOKEN"], check), (f"repos/{REPO}/actions/workflows/mac-builder.yml/dispatches", "his", True))
                asked.append(("builder", json.loads(input)["inputs"]["issue"]))
                if fails:
                    raise fails
            def credential(path, token, body=None):
                if body is None:
                    return {"id": 17, "login": "lead", "type": "User"}
                asked.append(("copilot", body))
                if fails:
                    raise fails
            said_pulls = []
            self.worker.update(api=api, api_pages=lambda _: [{"check_runs": [*more, check]}], run=lambda *args: said.append(args[-1]) or "{}",
                               subprocess=Mock(run=gh, SubprocessError=subprocess.SubprocessError),
                               credential=credential, queue=lambda *_: queue,
                               repair=lambda *_: asked.append(("repair", "")), owner_id=lambda _: 17)
            env = {"COMMENT_TOKEN": "his", "GITHUB_REPOSITORY": REPO, "FACTORY_ALLOWED_AUTHORS": '["lead", "kivarsha"]', "BUILDER_FIXES": switch,
                   "CHECKED": json.dumps([[n, HEAD, *held] for n in checked]), "CONFLICTS": json.dumps(mac) if mac else ""}
            with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stdout(io.StringIO()), \
                    patch.dict(os.environ, env | {"GITHUB_OUTPUT": f"{folder}/out"}):
                self.worker["main"]()
                out = Path(folder, "out")  # A start, confirmed or not: builder-restart waits for the next pass.
                self.assertEqual(out.read_text() if out.exists() else "", "started=true\n" * [who for who, _ in asked].count("builder"))
            rounds = [text for text in said if "factory-builder-fix" in text]
            self.assertEqual(len(rounds), len([who for who, _ in asked if who != "repair"]))  # A note for each start, before it.
            return "".join(said), asked
        build = [("builder", "70")]
        said, asked = rounds(reviewed(HEAD))
        self.assertEqual(asked, build)
        self.assertTrue(said.endswith(f"<!-- factory-builder-fix:v1:{HEAD} -->"))
        self.assertIn("Fix round 1 of 2 for the must-fix list", said)
        self.assertIn("Fix round 2 of 2", rounds([spent(old), *reviewed(HEAD)])[0])
        self.assertEqual(rounds(check=red)[1], build)
        fresh = bot(f"<!-- factory-review-requested:v1:{HEAD} -->", 10)
        answer = reviewed(HEAD, minutes=5)[0]
        receipt = bot(f"<!-- factory-review-result:v1:{fresh['id']}:{answer['id']} -->", 4)
        self.assertEqual(rounds([fresh, answer, receipt])[1], build)
        lost = bot(f"<!-- factory-review-requested:v1:{HEAD} -->", 45)  # Asked 45 minutes ago: counts as failed.
        self.assertEqual(rounds([lost], check=red)[1], build)
        self.assertEqual(rounds(check=red, held=["compile"])[1], build)
        self.assertEqual(rounds(reviewed(HEAD), check=red, held=["infra"])[1], build)  # The must-fix is reason enough.
        # Noted before it failed or timed out: never a second start, and the pull request says so.
        late = subprocess.TimeoutExpired("gh", 30)
        for options, end in (({"comments": reviewed(HEAD)}, late), ({"comments": reviewed(HEAD)}, subprocess.CalledProcessError(1, "gh")),
                             ({"pr": clean | {"mergeable_state": "dirty"}}, late), ({"pr": clean | {"mergeable_state": "dirty"}}, RuntimeError())):
            said, asked = rounds(**options, fails=end)
            self.assertEqual((len(asked), said.count("Fix round 1 of 2"), "didn't confirm" in said), (1, 1, True), end)
            # The Mac builder doesn't take a conflict outside app files, Copilot takes any. `@copilot` itself would hold the merge.
            self.assertEqual(("Start the Mac builder by hand for #70" in said, "ask it to merge `main`" in said, "@copilot" in said),
                             ("pr" not in options, "pr" in options, False))
        self.assertEqual(rounds(reviewed(HEAD), checked=(7, 8))[1], build)  # Two of them, and GitHub lists no run yet: one start.
        self.assertEqual(rounds([bot("Factory review (v1) x"), *reviewed(HEAD, "clean"), *reviewed(HEAD, name="last review")])[1], build)
        mine = clean | {"user": {"id": 17, "type": "User", "login": "lead"}}  # Opened by hand.
        self.assertEqual(rounds(reviewed(HEAD), pr=mine)[1], build)
        dirty = clean | {"mergeable_state": "dirty"}
        self.assertEqual(rounds(reviewed(HEAD), pr=dirty)[1], build)  # That run merges `main` as well.
        self.assertEqual(rounds(pr=dirty, check=red)[1], build)
        self.assertEqual(rounds(pr=dirty)[1], [("copilot", self.worker["conflict_text"](7, HEAD, "e" * 40))])
        # 2026-12-29: both changed an app source file (`repair.for_mac`), so someone has to run the app. For exactly this version.
        said, asked = rounds(pr=dirty, mac=[[7, HEAD, "e" * 40, True]])
        self.assertEqual((asked, "Fix round 1 of 2 for merge conflict: starting the Mac builder." in said), (build, True))
        self.assertIn("switched off. Start the Mac builder by hand for #70.", rounds(pr=dirty, mac=[[7, HEAD, "e" * 40, True]], switch="")[0])
        for moved in ([], [[7, old, "e" * 40, True]], [[8, HEAD, "e" * 40, True]], [[7, HEAD, "f" * 40, False]]):  # Next pass.
            self.assertEqual(rounds(pr=dirty, mac=moved), ("", []))
        # Owner 2026-12-28: next to other builds, never twice for one idea. Copilot's merge needs no Mac.
        other, twin = ({"status": "in_progress", "display_title": f"Mac builder, idea {n}"} for n in (170, "070, newest version"))
        self.assertEqual(rounds(pr=dirty, builds=[other, twin])[1][0][0], "copilot")
        self.assertEqual(rounds(reviewed(HEAD), builds=[other, other | {"status": "queued"}, twin | {"status": "completed"}])[1], build)
        self.assertEqual(rounds(reviewed(HEAD), builds=[other], checked=(7, 8))[1], build)
        halt, running = [{"name": "factory:halt"}], done | {"status": "in_progress", "conclusion": None}
        asked_now = bot(f"<!-- factory-review-requested:v1:{HEAD} -->", 5)
        for why, options in (
                ("nothing to fix", {}), ("a clean review", {"comments": reviewed(HEAD, "clean")}),
                ("a review of an older version", {"comments": reviewed(old)}),
                ("a person's review", {"comments": reviewed(HEAD, user={"id": 9})}), ("not checked yet", {"comments": reviewed(HEAD)[:1]}),
                ("edited", {"comments": reviewed(HEAD, updated_at="x")}),
                ("this version's round may still be under way", {"comments": [spent(HEAD, 30), *reviewed(HEAD)]}),
                ("its build ended just now and starts again", {"comments": [spent(HEAD), *reviewed(HEAD)], "builds": [twin | {"status": "completed", "updated_at": fresh["created_at"]}]}),
                ("the last round is being built", {"comments": [spent(old), spent("d" * 40), *reviewed(HEAD)], "builds": [twin]}),
                ("cleared by the last review", {"comments": [*reviewed(HEAD), *reviewed(HEAD, "clean", name="last review")]}),
                ("review still running", {"comments": [asked_now], "check": red}),
                ("second review of the same version", {"comments": [*reviewed(HEAD), asked_now]}),
                ("last review", {"comments": [*reviewed(HEAD), bot(f"Text.\n\n<!-- factory-last-review-requested:v1:{HEAD} -->", 5)]}),
                ("ci-core still running", {"comments": reviewed(HEAD), "check": running}),
                ("ci-core still running, another one failed", {"check": running, "more": [red | {"name": "ci-ios-test"}]}),
                ("infra", {"check": red, "held": ["infra"]}), ("flake", {"check": red, "held": ["flake"]}),
                ("shared", {"check": red, "held": ["shared"]}), ("not judged yet", {"check": red, "held": ["running"]}),
                ("its own idea's build", {"comments": reviewed(HEAD), "builds": [other, twin | {"status": "queued"}]}),
                ("Copilot at work", {"comments": reviewed(HEAD), "timeline": [RESTARTED]}),
                ("Copilot was done", {"pr": clean | {"assignees": [{"id": 198982749}]}, "timeline": [RESTARTED, SUCCEEDED]}),
                ("its round started just now, then he switched fixes off", {"comments": [spent(HEAD, 1), *reviewed(HEAD)], "switch": ""}),
                ("halted, wherever the label sits", {"comments": reviewed(HEAD), "halted": [{"number": 9}]}),
                ("a conflict while halted", {"pr": dirty, "halted": [{"number": 9}]}),
                ("switched off while halted", {"comments": reviewed(HEAD), "switch": "", "halted": [{"number": 9}]}),
                ("a stop label", {"comments": reviewed(HEAD), "pr": clean | {"labels": halt}}),
                ("parked", {"comments": reviewed(HEAD), "pr": clean | {"labels": [{"name": "factory:parked"}]}}),
                ("another branch", {"comments": reviewed(HEAD), "pr": clean | {"head": clean["head"] | {"ref": "fix/privacy-revert-1"}}}),
                ("a fork", {"comments": reviewed(HEAD), "pr": clean | {"head": clean["head"] | {"repo": {"full_name": "someone/repo"}}}}),
                ("a stranger", {"comments": reviewed(HEAD), "pr": clean | {"user": {"id": 9, "type": "User", "login": "x"}}}),
                ("a person's own", {"comments": reviewed(HEAD), "pr": mine | {"head": mine["head"] | {"ref": "fix/x"}}}),
                ("halted meanwhile", {"comments": reviewed(HEAD), "live": clean | {"labels": halt}}),
                ("pushed meanwhile", {"comments": reviewed(HEAD), "live": clean | {"head": clean["head"] | {"sha": old}}})):
            with self.subTest(why):
                self.assertEqual(rounds(**options), ("", []))
        # Owner 2026-12-29 (ADR 0026): Copilot repairs no app change. No round → held, once per version, with the way on.
        copilots, edited = {"assignees": [{"id": 198982749}]}, spent("d" * 40)
        by_hand = mine | copilots | {"head": mine["head"] | {"ref": "copilot/fix-1"}}
        stuck, answer = f"<!-- factory-builder-stuck:v1:{HEAD} -->", reviewed(HEAD)
        disputed = [spent(HEAD), *answer, bot(f"Wrong: https://x/7#issuecomment-{answer[0]['id']}\n\n{stuck}", 2, html_url="https://x/1")]
        just_ended = twin | {"status": "completed", "updated_at": fresh["created_at"]}
        for more in ([], [lost]):  # Admission asks for the next review, and once more if that fails.
            self.assertEqual(rounds([*disputed, *more], builds=[just_ended]), ("", []))
        for pr in (mine | copilots, clean | copilots):  # Copilot may stay assigned after a merge it did.
            self.assertEqual(rounds(reviewed(HEAD), pr=pr)[1], build)
        for code, words, options in (
                ("fixes_off", "the factory review asks for a fix, and automatic fix rounds are switched off. Start the Mac builder by hand for #70.",
                 {"comments": reviewed(HEAD), "switch": ""}),
                ("fixes_off", "it conflicts with `main`, and automatic fix rounds are switched off. Mention Copilot", {"pr": dirty, "switch": ""}),
                ("fixes_used", "a required check failed, and both automatic fix rounds are used. Start",
                 {"comments": [spent(old) | {"updated_at": "x"}, edited | {"body": edited["body"] + " Hm."}], "check": red}),
                ("fixes_used", "it conflicts", {"comments": [spent(old), spent("d" * 40)], "pr": dirty}),
                ("fix_failed", "ended without a new one. Start", {"comments": [spent(HEAD), *reviewed(HEAD)]}),
                ("fix_failed", "ended without a new one. Mention", {"comments": [spent(HEAD)], "pr": dirty}),
                # #892: its Mac said why, so at once. Only a review that alone is in the way gets that as an answer (below).
                ("fix_failed", "ended without a new one: [why](https://x/1). Start", {"comments": [*disputed, bot("Third try.\n\n" + stuck, 1, html_url="https://x/1")], "builds": [just_ended]}),
                ("fix_failed", "[why](https://x/1)", {"comments": disputed, "builds": [just_ended], "check": red}),
                ("fix_failed", "[why](https://x/1)", {"comments": disputed, "pr": dirty}),
                ("fix_failed", "[why](https://x/1)", {"comments": [*disputed, *reviewed(HEAD)]}),  # The next review sees it the same way.
                ("fix_failed", "[why](https://x/1)", {"comments": [*disputed, lost, lost]}),
                ("idea_stopped", "its idea #70 is closed or rejected", {"comments": reviewed(HEAD), "idea": {"labels": [{"name": "factory:rejected"}]}}),
                ("session_failed", "Copilot's last session here failed", {"pr": mine | copilots, "timeline": FAILED_SESSION}),
                ("session_failed", "Take Copilot off the assignees", {"pr": by_hand, "timeline": FAILED_SESSION}),
                ("session_failed", "If Copilot opened it", {"pr": by_hand | {"user": {"id": 198982749, "type": "Bot"}, "assignees": []}, "timeline": FAILED_SESSION}),
                ("idea_stopped", "its idea #70 is closed or rejected", {"check": red, "idea": {"state": "closed"}}),
                ("queue", "failed in the merge queue, together with", {"queue": "failed"}),
                ("by_hand", "the factory review asks for a fix, and this isn't the Mac builder's pull request", {"comments": reviewed(HEAD), "pr": by_hand}),
                ("by_hand", "a required check failed", {"check": red, "pr": by_hand | {"mergeable_state": "dirty"}}),
                ("by_hand", "a required check failed", {"check": red, "pr": by_hand | {"user": {"id": 198982749, "type": "Bot"}}, "switch": ""})):
            with self.subTest(code, words=words):
                said, asked = rounds(**options)
                self.assertEqual((asked, said.startswith("body=Held: "), said.endswith(f"\n\n<!-- factory-held:v1:{HEAD}:{code} -->")), ([], True, True), said)
                self.assertIn(words, said)
                self.assertNotIn("@", said)
                told = {"comments": [*options.get("comments", ()), bot(said.removeprefix("body="))]}
                self.assertEqual(rounds(**options | told), ("", []))
        design = ("repair", "")
        for mac in ((), [[7, HEAD, "e" * 40, False]]):  # Only the merge: see `repair`. `stop` looks at the builder's alone.
            self.assertEqual(rounds(pr=by_hand | {"mergeable_state": "dirty"}, mac=mac), ("", [design]))
        self.assertEqual(rounds(reviewed(HEAD), pr=by_hand | {"labels": DESIGN}), ("", [design]))
        self.assertEqual(rounds(reviewed(HEAD), pr=mine | copilots | {"labels": DESIGN})[1], build)  # The label alone makes no design.

    def test_copilot_only_merges_main_into_what_is_no_design(self):
        comments, timeline = [], []
        pr = PR | {"labels": []}
        def api(path, **_):
            return comments if "/comments?" in path else timeline if "/timeline?" in path else {"sha": "e" * 40} if path.endswith("/main") else pr
        def post(path, token, body):
            comments.append({"user": OWNER, "body": body, "created_at": "2026-12-18T20:05:00Z", "updated_at": "2026-12-18T20:05:00Z"})
            return comments[-1]
        red = [{"check_runs": [{"id": 5, "name": "ci-core", "app": {"id": 15368}, "head_sha": HEAD, "status": "completed", "conclusion": "failure"}]}]
        self.worker.update(api=api, queue=lambda *_: "clear", api_pages=lambda _: red, credential=post, detail=lambda *_: "")
        def wake():
            self.worker["repair"](pr, REPO, [], 17, "synthetic")
            return [c["body"] for c in comments]
        merge = self.worker["conflict_text"](7, HEAD, "e" * 40)
        self.assertEqual((wake(), wake()), ([merge], [merge]))
        timeline[:] = FAILED_SESSION  # That session died: the same request once more, as for a design.
        self.assertEqual(wake()[1:], [f"{merge}\n\n<!-- factory-copilot-retry:v1:{HEAD} -->"])
        comments[:] = [{"user": OWNER, "body": "@copilot Fix the failing test.", "created_at": "2026-12-18T20:05:00Z", "updated_at": "x"}]
        pr["mergeable_state"] = "clean"
        self.assertEqual(len(wake()), 1)  # Any other request isn't repeated, and a red check gets none.
        pr["mergeable_state"] = "dirty"
        joint = self.worker["conflict_text"](7, HEAD, "e" * 40, f"{self.worker['FIX']}x\n\n<!-- factory-review-fix:v1:{HEAD} -->")
        comments[0]["body"] = joint  # An old one that asks for both.
        self.assertEqual(wake(), [joint, f"{merge}\n\n<!-- factory-copilot-retry:v1:{HEAD} -->"])  # Only its merge again.

    def test_a_build_without_a_mac_starts_again_and_a_cancelled_one_never(self):
        # Owner 2026-12-28 (ADR 0026). Run shapes: 52284928193 (dropped after 15 minutes) and 52220434637 (he cancelled it).
        jobs, ids = load_workflow(WORKFLOWS / "factory-controller.yml")["jobs"], iter(range(999, 1, -1))  # Newest first.
        self.assertEqual(jobs["builder-restart"]["needs"], ["wake", "repair", "assignment-plan", "assign"])  # Never two starts at once.
        worker = {"__name__": "fixture"}
        exec(jobs["builder-restart"]["steps"][0]["run"].replace('os.environ["GITHUB_REPOSITORY"]', repr(REPO)), worker)
        gh = Mock(return_value=Mock(stdout="[]"))  # His token only where it is asked for: the start below.
        with patch.dict(os.environ, GH_TOKEN="own", START_TOKEN="his"), patch.object(subprocess, "run", gh):
            worker["api"]("issues/70/comments", body={"body": "x"})
            worker["api"]("x", body={"ref": "main"}, token="START_TOKEN")
        self.assertEqual([call.kwargs["env"]["GH_TOKEN"] for call in gh.call_args_list], ["own", "his"])
        self.assertEqual(jobs["builder-restart"]["permissions"], {"actions": "read", "checks": "read", "issues": "write"})
        dropped = "The job was not acquired by Runner of type hosted even after multiple attempts"
        his = "The run was canceled by @someone."
        def run(idea=70, hours=1.0, conclusion="failure", notes=(dropped,), runner="", steps=(), job="cancelled", start="success",
                push="skipped", title="Mac builder, idea {}, newest version", **more):
            at, end = ((datetime.now(timezone.utc) - timedelta(hours=n)).strftime("%Y-%m-%dT%H:%M:%SZ") for n in (hours, hours - 0.25))
            return {"id": next(ids), "updated_at": end, "run_attempt": 1, "status": "completed", "conclusion": conclusion, "actor": {"id": 49215128},
                    "display_title": title.format(idea), "created_at": at, "run_started_at": at, "jobs": [
                        {"id": next(ids), "name": name, "conclusion": end, "runner_name": machine, "steps": list(done), "notes": notes}
                        for name, end, machine, done in (("start", start, "Linux", [1]), ("build", job, runner, steps), ("push", push, "", []))]} | more
        said = []  # Comments on the idea. They stay from one wake to the next.
        def started(*runs, state="open", labels=("factory:parked",), halted=(), then=None, more=0, appears=2, before=(), build="", blockers=0, dropped="", waits="", first="", refused=""):
            """Ideas started, for these runs, newest first, or `told`. `then`: what GitHub lists at the second look. `build`: the planned
            idea `assign` checked."""
            made, looks = [], []
            said[:] = before
            def api(path, *options, body=None, token="GH_TOKEN"):
                self.assertEqual(token, "START_TOKEN" if path.endswith("/dispatches") else "GH_TOKEN")
                if re.fullmatch(r"issues/7\d/comments", path):  # The idea, never its pull request.
                    return said.append({"user": {"id": 41898282}, "body": body["body"]})
                if path.endswith("/comments?per_page=100"):
                    self.assertEqual(options, ("--paginate", "--slurp"))
                    return [[{"user": None, "body": None}], list(said)]
                if body:
                    self.assertEqual((path, body["ref"], set(body["inputs"])), ("actions/workflows/mac-builder.yml/dispatches", "main", {"issue"}))
                    return made.append(int(body["inputs"]["issue"]))
                if "/runs?" in path:
                    self.assertRegex(path, r"mac-builder\.yml/runs\?created=%3E%3D20\d\d-\d\d-\d\dT[\d:]+Z&per_page=100$")
                    looks.append(1)
                    now = list(then if then is not None and len(looks) == 2 else runs)
                    return {"total_count": len(now) + more, "workflow_runs": [{"id": 1000}] * (len(made) and len(looks) > appears) + now}
                if path == "issues?labels=factory%3Ahalt&state=open&per_page=1":
                    return list(halted)
                if path.startswith("issues/"):
                    return {"state": state, "labels": [{"name": name} for name in labels], "updated_at": "2026-12-28T21:00:00Z",
                            "issue_dependencies_summary": {"blocked_by": blockers}}
                key = int(path.split("/")[1 if "annotations" in path else 2].split("?")[0])
                if "annotations" in path:
                    return [{"message": note} for r in runs for j in r["jobs"] if j["id"] == key for note in j["notes"]]
                return {"jobs": next(r["jobs"] for r in runs if r["id"] == key)}
            worker.update(api=api, time=Mock())
            log = io.StringIO()
            with contextlib.redirect_stdout(log), patch.dict(os.environ, BUILD=build, DROPPED=dropped, WAITS=waits, FIRST=first, REFUSED=refused):
                worker["main"]()
            told = len(said) - len(before)
            self.assertEqual((len(re.findall("No Mac for #|Planned idea #|Build of #|waits\\.", log.getvalue())), log.getvalue().count("::warning::")), (len(made) + told, told * (not dropped and not waits and not refused)))
            return made + ["told"] * told
        self.assertEqual(started(run()), [70])
        old = "Mac builder pilot, idea {}, newest version"  # Before 2027-01-02. Both names are one row.
        self.assertEqual(started(run(title=old)), [70])
        self.assertEqual(started(*[run(hours=n, **({"title": old} if n > 3 else {})) for n in range(1, 7)]), ["told"])
        plain = "Mac builder, idea {}"
        for why, one in (("he cancelled it while it waited", run(conclusion="cancelled", notes=[his])),
                         ("cancelled just as it was dropped", run(conclusion="cancelled")),
                         ("cancelled, whatever GitHub calls the run", run(notes=[his])), ("both", run(notes=[dropped, his])),
                         ("no word from GitHub", run(notes=[])),
                         ("it had a Mac", run(runner="GitHub Actions 1")), ("a step ran", run(steps=[1])),
                         ("the Mac died", run(job="failure", runner="GitHub Actions 1", steps=[1])),
                         ("built, then no Linux machine", run(job="success", runner="GitHub Actions 1", steps=[1], push="cancelled")),
                         ("he started it again himself", run(run_attempt=2)),
                         ("refused on Linux", run(start="failure", job="skipped")), ("it worked", run(conclusion="success", job="success")),
                         ("still waiting", run(status="queued", conclusion=None)), ("someone else's", run(actor={"id": 7})),
                         ("he typed more than the number, or it is from before the mark", run(title=plain))):
            with self.subTest(why):
                self.assertEqual(started(one), [])
        self.assertEqual(started(run(), state="closed"), [])
        self.assertEqual(started(run(), labels=["factory:rejected"]), [])
        self.assertEqual(started(run(), halted=[{"number": 9}]), [])  # Wherever the label sits.
        # What came after a dropped run decides: he cancelled the new start, however he typed the number, or gave inputs of his own.
        for title in ("Mac builder, idea {}, newest version", "Mac builder, idea 0{}, newest version"):
            self.assertEqual(started(run(conclusion="cancelled", notes=[his], title=title), run(hours=2)), [])
        self.assertEqual(started(run(conclusion="success", job="success", title=plain), run(hours=2)), [])
        # Five more starts, counted from his: a run that had a Mac, or one he cancelled, begins a new count. The end is said.
        self.assertEqual(started(*[run(hours=n) for n in range(1, 6)]), [70])
        self.assertEqual(started(*[run(hours=n) for n in range(1, 7)]), ["told"])
        self.assertEqual(started(run(), run(hours=2, conclusion="cancelled", notes=[his]), *[run(hours=n) for n in range(3, 9)]), [70])
        self.assertEqual(started(run(), run(hours=24.1)), ["told"])
        self.assertEqual(started(run(hours=24.1, run_started_at=run()["run_started_at"])), ["told"])
        self.assertIn(" in 1 try since ", said[0]["body"])
        # Owner 2026-12-28: said once on the idea. Not again on the next wake, nor when the first run is older than the list goes.
        row = [run(hours=n) for n in range(30, 36)]
        self.assertEqual(started(*row), ["told"])
        first = datetime.fromisoformat(row[-1]["created_at"])
        self.assertEqual(said[0]["body"], f"GitHub had no free Mac for this idea in 6 tries since {first:%B %-d, %H:%M} UTC. The factory has "
                         "stopped trying.\n\nTo start the build by hand, open [Actions > Mac builder]"
                         f"(https://github.com/{REPO}/actions/workflows/mac-builder.yml), choose **Run workflow** and type only the idea's number, 70."
                         f"\n\n<!-- factory-no-mac:v1:{row[0]['id']} -->")
        told = list(said)
        self.assertEqual((started(*row, before=told), started(*row[:-1], before=told)), ([], []))
        self.assertEqual(started(*row, before=[told[0] | {"user": {"id": 7}}]), ["told"])  # Someone else's words don't count.
        # A start by hand after it is a new row, with five starts and a comment of its own.
        again = [run(hours=n) for n in range(1, 7)]
        self.assertEqual(started(again[-1], *row, before=told), [70])
        self.assertEqual(started(*again, *row, before=told), ["told"])
        self.assertIn(" in 6 tries since ", said[1]["body"])
        self.assertEqual(started(*again, *row, before=list(said)), [])
        self.assertEqual(started(run(conclusion="cancelled", notes=[his]), *row), [])  # He cancelled the last one: no word at all.
        # One start per wake, whoever waits longest first, next to any number of builds, but never twice for one idea.
        self.assertEqual(started(run(71), run(70, hours=2)), [70])
        busy = {"status": "in_progress", "conclusion": None}
        self.assertEqual(started(run(71, **busy), run(72, **busy | {"status": "queued"}), run(70, hours=2)), [70])
        self.assertEqual(started(run(70, **busy), run(70, hours=2)), [])
        again = run(70, hours=3, run_attempt=2, **busy)  # An older one, started again by hand.
        self.assertEqual((started(run(70), again), started(run(71), run(70, hours=2), again)), ([], [71]))
        # Finished work gets the next Mac (`assignment.finishing`): a first build waits, a fix round (71) starts again.
        first = '["#868\'s tests", [71]]'
        self.assertEqual((started(run(), first=first), started(run(71), run(70, hours=2), first=first)), ([], [71]))
        self.assertEqual(started(run(), first='["", [71]]'), [70])
        # Held back, it isn't given up for its age. Five more tries without a Mac stay five.
        self.assertEqual((started(run(hours=24.1), first=first), started(*[run(hours=n) for n in range(1, 7)], first=first)), ([], ["told"]))
        self.assertEqual((jobs["builder-restart"]["steps"][0]["env"]["FIRST"], jobs["assignment-plan"]["outputs"]["first"]),
                         ("${{ needs.assignment-plan.outputs.first }}", "${{ steps.select.outputs.first }}"))
        # He started it once more while it waited for its Mac: that one only stopped, the first is still lost. Cancelled: he wants none.
        refused = {"start": "failure", "job": "skipped"}
        self.assertEqual(started(run(hours=0.9, **refused), run()), [70])
        self.assertEqual(started(run(hours=0.9, conclusion="cancelled", notes=[his]), run()), [])
        self.assertEqual(started(run(hours=0.5, **refused), run()), [])  # Refused later, for shared files.
        self.assertEqual(started(run(hours=0.9), *[run(hours=n) for n in range(1, 6)]), ["told"])  # A lost one always counts.
        # He started, or started and cancelled, one while this looked. More runs than one page: nobody can count them.
        lost = run(hours=2)
        self.assertEqual(started(lost, then=[run(conclusion="cancelled", notes=[his]), lost]), [])
        for wrong in ({"more": 1}, {"appears": 99}):  # The second: started, but GitHub doesn't list it yet, so the next wake must not trust the list.
            with self.assertRaises(SystemExit):
                started(run(), **wrong)
        # Owner 2026-12-28: a planned idea of his starts here too, after `assign` checked it, if nothing starts again in this pass.
        planned, refusal = "71 2026-12-28T21:00:00Z 0", {"start": "failure", "job": "skipped"}
        for why, runs, options, made in (
                ("no build in two days", [], {}, [71]), ("next to another", [run(70, hours=0.5, **busy)], {}, [71]),
                ("refused on Linux hours ago", [run(71, hours=2, **refusal)], {}, [71]),
                ("a lost build goes first", [run(70)], {}, [70]), ("halted", [], {"halted": [{"number": 9}]}, []),
                ("edited, labeled, closed or commented on since", [], {"build": "71 2026-12-28T20:59:59Z 0"}, []),
                ("blocked since: that moves no `updated_at`", [], {"blockers": 1}, []),
                ("blocked by the one it stands on", [], {"blockers": 1, "build": "71 2026-12-28T21:00:00Z 1"}, [71]),
                ("another blocker since", [], {"blockers": 2, "build": "71 2026-12-28T21:00:00Z 1"}, []),
                ("he started and cancelled it since", [run(71, hours=0.5, conclusion="cancelled", notes=[his])], {}, []),
                ("he started a refused one again and cancelled it", [run(71, hours=2, run_attempt=2, conclusion="cancelled",
                                                                         run_started_at=run()["updated_at"])], {}, []),
                ("he starts one just now", [], {"then": [run(72, **busy)]}, []), ("nothing chosen", [], {"build": ""}, [])):
            with self.subTest(why):
                self.assertEqual(started(*runs, **{"build": planned} | options), made)
        with self.assertRaises(SystemExit):
            started(build=planned, appears=99)
        # The pull request a build stood on was closed without a merge: said once on the idea, not while anything is halted.
        self.assertEqual(started(dropped="[[72, 950, 10]]"), ["told"])
        self.assertEqual(said[0]["body"], "This idea was built on top of #10, and that pull request was closed without a merge. So this build is "
                         "dropped, and the idea waits to be built again.\n\n<!-- factory-dropped:v1:950 -->")
        self.assertEqual(started(dropped="[[72, 950, 10]]", before=list(said)), [])
        self.assertEqual(started(dropped="[[72, 950, 10]]", halted=[{"number": 9}]), [])
        self.assertEqual(started(dropped="[]", build=planned), [71])
        gone, files = ('[[72, "%s", "its job passed"]]' % key for key in ("gone", "files"))  # A repair of `main` no Mac may start on: once per reason.
        self.assertEqual(started(waits=gone, build=planned), [71, "told"])
        self.assertIn("No Mac starts on this by itself: its job passed.", said[-1]["body"])
        self.assertEqual(started(waits=gone, before=list(said)), [])
        self.assertEqual(started(waits=files, before=list(said)), ["told"])
        no = '[[71, "refused", "the last check refused it"]]'  # By `assign`: said once, and a lost build of another idea still starts.
        self.assertEqual(started(run(), refused=no), [70, "told"])
        self.assertEqual(said[-1]["body"], "This idea waits: the last check refused it. The mistake is in the factory. This starts by "
                         "itself once that is repaired.\n\n<!-- factory-repair-waits:v1:refused -->")
        self.assertEqual(started(refused=no, before=list(said)), [])
        self.assertEqual(jobs["builder-restart"]["steps"][0]["env"]["REFUSED"], "${{ needs.assign.outputs.refused }}")
        self.assertEqual(jobs["builder-restart"]["steps"][0]["env"]["WAITS"], "${{ needs.assignment-plan.outputs.waits }}")
        self.assertEqual(jobs["assignment-plan"]["outputs"]["waits"], "${{ steps.select.outputs.waits }}")
        self.assertEqual((jobs["builder-restart"]["steps"][0]["env"]["DROPPED"], jobs["assignment-plan"]["outputs"]["dropped"]),
                         ("${{ needs.assignment-plan.outputs.dropped }}", "${{ steps.select.outputs.dropped }}"))
        self.assertEqual(jobs["builder-restart"]["steps"][0]["env"]["BUILD"], "${{ needs.assign.outputs.build }}")
        self.assertIn("|| needs.assign.outputs.refused != '' || needs.assign.outputs.build != '')", jobs["builder-restart"]["if"])  # On any event that assigns.
        self.assertEqual(jobs["assign"]["outputs"], {"build": "${{ steps.verify.outputs.build }}", "refused": "${{ steps.verify.outputs.refused }}"})
        self.assertEqual(jobs["assignment-plan"]["steps"][-1]["env"]["BUILDER_STARTS"], "${{ vars.MAC_BUILDER_STARTS }}")
        controller = (WORKFLOWS / "factory-controller.yml").read_text()  # The end of a build wakes it.
        self.assertIn("Mac builder", load_workflow(WORKFLOWS / "factory-controller.yml")["true"]["workflow_run"]["workflows"])
        self.assertIn("workflow_run.path == '.github/workflows/mac-builder.yml' && github.event.workflow_run.head_branch == 'main'", controller)
        self.assertEqual(load_workflow(WORKFLOWS / "mac-builder.yml")["name"], "Mac builder")

    def test_repair_requests_count_from_a_restart(self):
        def ask(sha):
            return {"user": OWNER, "created_at": "t", "updated_at": "t", "body": self.worker["message"](7, sha * 40, self.worker["CHECKS"])}
        restart = {"user": {"id": 41898282}, "created_at": "t", "updated_at": "t",
                   "body": "Restarted.\n\n<!-- factory-full-list:v1:" + "d" * 40 + " -->"}
        self.assertEqual(self.worker["budget"]([ask("c"), ask("d"), restart, ask("e")], 7, HEAD, 17), {"e" * 40})
        self.assertEqual(len(self.worker["budget"]([ask("c"), ask("d"), restart | {"user": {"id": 5}}], 7, HEAD, 17)), 2)

    def test_park_notice_names_no_owner_step_and_matches_auto_unpark(self):
        from scripts.factory import parking
        calls = []
        self.worker["run"] = lambda *args: calls.append(args)
        self.worker["park"](f"repos/{REPO}/issues/7", HEAD)
        body = calls[1][-1].removeprefix("body=")
        self.assertNotIn("Owner", body)
        self.assertTrue(parking.REPAIR_PARK.fullmatch(body), body)

    def test_nudge_names_failed_jobs_and_first_failure_annotations(self):
        # #253: two rounds on one XCTest assertion; the bare nudge let Copilot chase SwiftLint instead.
        comments = []
        notes = [{"annotation_level": "notice", "path": ".github", "start_line": 1, "message": "Runner capacity"},
                 {"annotation_level": "failure", "path": "QuickLogUITests/QuickLogScreenshotTests.swift",
                  "start_line": 373, "message": "XCTAssertTrue failed @copilot `x`\nnext Visible: " + "Stop · " * 200}]
        def api(path, **_):
            if "/annotations" in path:
                return notes
            return comments if "/comments?" in path else [] if "/timeline?" in path else latest
        def post(path, token, body):
            comments.append({"user": OWNER, "body": body, "created_at": "t", "updated_at": "t"})
            return comments[-1]
        def runs(head):
            failed = {"id": 5, "name": "ci-ios-test", "app": {"id": 15368}, "head_sha": head,
                      "status": "completed", "conclusion": "failure",
                      "details_url": f"https://github.com/{REPO}/actions/runs/77/job/5"}
            return [{"check_runs": [failed, failed | {"id": 6, "name": "ci-ios"}]}]  # The gate mirrors its shard.
        latest = PR | {"mergeable_state": "clean"}
        self.worker.update(api=api, queue=lambda *_: "clear", credential=post,
                           api_pages=lambda path: runs(path.split("/commits/")[1].split("/")[0]))
        for held in ("infra", "flake"):  # `stop` re-ran it (retro 2026-12-19): never a Copilot round.
            self.worker["repair"](latest, REPO, [], 17, "synthetic", held)
        self.assertEqual(comments, [])
        self.worker["repair"](latest, REPO, [], 17, "synthetic")
        first = comments[0]["body"]
        line = next(x for x in first.split("\n") if x.startswith("- ci-ios-test "))
        # Coordinator 2026-12-23: the assertion and the labels on screen (xcfail.py), up to 700 characters.
        self.assertTrue(line.startswith("- ci-ios-test QuickLogUITests/QuickLogScreenshotTests.swift:373: "
                                        "XCTAssertTrue failed copilot x next Visible: Stop · Stop"), line)
        self.assertEqual(len(line.split(": ", 1)[1]), 700)
        self.assertIn(f"\nScreenshot and UI tree at failure: artifact ci-ios-failure in https://github.com/{REPO}"
                      "/actions/runs/77\n\n<!-- factory-watchdog:nudge:", first)
        self.assertNotIn("Runner capacity", first)
        self.assertNotIn("previous attempt", first)
        latest = PR | {"mergeable_state": "clean", "head": PR["head"] | {"sha": "c" * 40}}
        self.worker["repair"](latest, REPO, [], 17, "synthetic")
        self.assertEqual(len(comments), 2)
        self.assertIn("The previous attempt did not fix this failure.", comments[1]["body"])

    def test_timed_out_job_is_a_failure_with_its_annotation_in_the_nudge(self):
        comments, notes = [], {9: [{"annotation_level": "failure", "path": ".github", "start_line": 1,
                                    "message": "The job has exceeded the maximum execution time of 30m0s"}],
                               10: [{"annotation_level": "failure", "message": "The operation was canceled."}]}
        def api(path, **_):
            if "/annotations" in path:
                return notes[int(path.split("/check-runs/")[1].split("/")[0])]
            return comments if "/comments?" in path else [] if "/timeline?" in path else latest
        def post(path, token, body):
            comments.append({"user": OWNER, "body": body, "created_at": "t", "updated_at": "t"})
            return comments[-1]
        run = {"id": 9, "name": "ci-ios-test", "app": {"id": 15368}, "head_sha": HEAD, "status": "completed",
               "conclusion": "cancelled"}
        latest = PR | {"mergeable_state": "blocked"}
        for check, nudged in ((run | {"id": 10}, False), (run, True)):
            self.worker.update(api=api, queue=lambda *_: "clear", credential=post,
                               api_pages=lambda _, check=check: [{"check_runs": [check]}])
            self.worker["repair"](latest, REPO, [], 17, "synthetic")
            self.assertEqual(len(comments), int(nudged))
        self.assertIn("Failed: ci-ios-test.\n- ci-ios-test .github:1: The job has exceeded the maximum execution time of 30m0s",
                      comments[0]["body"])

    def test_build_critic_must_fix_gets_one_linked_copilot_round(self):
        url = f"https://github.com/{REPO}/pull/7#issuecomment-55"
        verdict = {"user": {"id": 41898282}, "created_at": "t", "updated_at": "t", "html_url": url,
                   "body": f"Factory review (v1) {HEAD}\n\nVerdict: must-fix\n\nMust-fix:\n- x\n\nNits:\n- none\n\n"
                           "> Generated by Factory review"}
        comments, posts = [verdict], []
        def api(path, **_):
            return comments if "/comments?" in path else [] if "/timeline?" in path else PR
        def post(path, token, body):
            posts.append(body)
            comments.append({"user": OWNER | {"id": 17}, "body": body, "created_at": "t", "updated_at": "t"})
            return comments[-1]
        self.worker.update(api=api, credential=post, queue=lambda *_: "wait", api_pages=lambda _: [{"check_runs": []}])
        for _ in range(2):
            self.worker["repair"](PR, REPO, [], 17, "synthetic")
        self.assertEqual(posts, [f"@copilot Fix the must-fix items in the factory review: {url}\n\n"
                                 f"<!-- factory-review-fix:v1:{HEAD} -->"])
        for forged in ({"user": {"id": 5}}, {"updated_at": "later"}, {"body": verdict["body"].replace("Verdict: must-fix", "Verdict: clean")}):
            comments[:] = [verdict | forged]
            self.assertIsNone(self.worker["review_fix"](comments, REPO, 7, HEAD, 17))

    def test_conflicting_pr_gets_its_review_fix_and_the_merge_in_one_request(self):
        # #585: a merge-only push cost an iPhone round and left the review's finding in place.
        from scripts.factory import flow_fetch, guardrail_report, parking, review
        main, moved, old = "e" * 40, "f" * 40, "c" * 40
        url = f"https://github.com/{REPO}/pull/7#issuecomment-55"
        def row(body, user=17):
            return {"id": 55, "user": {"id": user, "login": "lead"}, "created_at": LONG_AGO, "updated_at": LONG_AGO, "body": body,
                    "html_url": url}
        verdict = row(f"Factory review (v1) {HEAD}\n\nVerdict: must-fix\n\nMust-fix:\n- x\n", 41898282)
        fix = f"@copilot Fix the must-fix items in the factory review: {url}\n\n<!-- factory-review-fix:v1:{HEAD} -->"
        merge = self.worker["conflict_text"]
        both = merge(7, HEAD, main, fix)
        def wake(rows, mains=(main,), pulls=(PR,), queue="clear", pr=PR):
            """Posts of one wake; `mains`, `pulls` and lists of comments are successive reads, the last one repeats."""
            rows = [list(r) for r in rows] if isinstance(rows[0], list) else [list(rows)]
            posts, mains, pulls = [], list(mains), list(pulls)
            def api(path, **_):
                if path.endswith("/commits/main"):
                    return {"sha": mains.pop(0) if len(mains) > 1 else mains[0]}
                if "/timeline?" in path:
                    return []
                reads = rows if "/comments?" in path else pulls
                return reads.pop(0) if len(reads) > 1 else reads[0]
            def post(path, token, body):
                posts.append(body)
                return row(body)
            self.worker.update(api=api, credential=post, queue=lambda *_: queue, api_pages=lambda _: [{"check_runs": []}])
            self.worker["repair"](pr, REPO, [], 17, "synthetic")
            return posts
        self.assertEqual(wake([verdict]), [both])
        self.assertTrue(both.startswith(fix + "\n\nDo this in the same push: `main` moved to "))
        self.assertEqual(both.count("@copilot"), 1)
        # Every reader sees both receipts, so neither request goes out again.
        self.assertEqual(self.worker["conflicts"]([row(both)], 7, 17), {(HEAD, main)})
        self.assertEqual(parking.CONFLICT_NUDGE.search(both).groups(), (HEAD, main))
        self.assertEqual(guardrail_report.CONFLICT.search(both)[1], HEAD)
        self.assertTrue(flow_fetch.AUTOMATION.search(both))
        self.assertIn(review.FIX + HEAD, both)
        self.assertEqual(wake([verdict, row(both)]), [])
        self.assertEqual(self.worker["conflicts"]([row("x" + both), row(both.replace(HEAD, old, 1))], 7, 17), set())
        # Only one of the two is allowed: that one goes alone, as before.
        self.assertEqual(wake([verdict, row(merge(7, old, main))]), [fix])
        self.assertEqual(wake([verdict, *(row(merge(7, HEAD, c * 40)) for c in "123")]), [fix])
        self.assertEqual(wake([verdict], queue="wait"), [fix])
        self.assertEqual(wake([verdict, row(fix)]), [merge(7, HEAD, main)])
        clean = PR | {"mergeable_state": "clean"}
        self.assertEqual(wake([verdict], pulls=[clean], pr=clean), [fix])
        # Head, main or the conflict changed before the post: nothing now, the next wake decides again.
        pushed = PR | {"head": PR["head"] | {"sha": old}}
        for mains in ([main, moved], [main, main, moved]):
            self.assertEqual(wake([verdict], mains=mains), [])
        for last in (pushed, clean, PR | {"labels": [{"name": "factory:halt"}]}):
            for before in range(1, 4):
                self.assertEqual(wake([verdict], pulls=[PR] * before + [last]), [])
        for first in (pushed, PR | {"labels": [{"name": "factory:halt"}]}):
            self.assertEqual(wake([verdict], pulls=[first]), [])  # Not even the review round alone.
        newer = verdict | {"id": 56, "html_url": url.replace("55", "56")}
        self.assertEqual(wake([[verdict], [verdict], [verdict], [verdict, newer]]), [])  # Another verdict replaced this one.
        # A PR restarted for its full failure list (#712), its branch update refused by the conflict: the diagnosis asked
        # for before the restart no longer holds this version, and one asked for since doesn't hold a joint request.
        restart = row(f"Restarted.\n\n<!-- factory-full-list:v1:{HEAD} -->", 41898282)
        waiting = row(f"Asked.\n\n<!-- factory-diagnose-requested:v1:{HEAD} -->", 41898282)
        self.assertEqual(wake([waiting, verdict, restart]), [both])
        self.assertEqual(wake([verdict, restart, waiting]), [both])
        self.assertEqual(wake([waiting, verdict, restart, row(both)]), [])
        self.assertEqual(wake([waiting, restart]), [merge(7, HEAD, main)])
        # Failure lists never decided merge requests, so a restart doesn't ask twice for the same `main`.
        self.assertEqual(wake([verdict, row(merge(7, HEAD, main)), restart]), [fix])

    def test_a_design_gets_one_round_for_a_checked_must_fix(self):
        from scripts.factory import review
        ids = iter(range(100, 900))
        def row(body, user=41898282, at="12:00:00"):
            i = next(ids)
            return {"id": i, "user": {"id": user, "login": "lead"}, "created_at": f"2026-12-24T{at}Z",
                    "updated_at": f"2026-12-24T{at}Z", "body": body, "html_url": f"https://github.com/{REPO}/pull/7#issuecomment-{i}"}
        def checked(c, at="12:09:00"):
            asked = row(review.REQUEST.format(c["body"].split("\n")[0].rsplit(" ", 1)[1]))
            return [asked, c, row(f"<!-- factory-review-result:v1:{asked['id']}:{c['id']} -->", at=at)]
        def verdict(head):
            return row(f"Factory review (v1) {head}\n\nVerdict: must-fix\n\nMust-fix:\n- x\n\nNits:\n- none\n")
        one, two = (c * 40 for c in "12")
        ask = lambda rows, head: self.worker["review_fix"](rows, REPO, 7, head, 17)
        def fix(head):
            return row(f"@copilot x\n\n<!-- factory-review-fix:v1:{head} -->", 17)
        # After its boundary only for an answer the review's route job checked in time.
        bound = row(review.BOUND)
        self.assertIsNone(ask([bound, verdict(one)], one))
        self.assertIn(f"factory-review-fix:v1:{one}", ask([bound, *checked(verdict(one))], one))
        self.assertIsNone(ask([bound, *checked(verdict(one), "12:30:00")], one))  # Admission calls this receipt late.
        self.assertIn(f"factory-review-fix:v1:{one}", ask([verdict(one), bound], one))  # Evidence from before it stands.
        self.assertIsNone(ask([bound, *checked(verdict(one)), fix(one), *checked(verdict(two))], two))

    def test_critic_must_fix_and_red_ci_on_one_head_share_one_round(self):
        # Retro 2026-12-17: the critic now runs beside CI; Copilot fixes both in one round.
        ago = lambda minutes: (datetime.now(timezone.utc) - timedelta(minutes=minutes)).strftime("%Y-%m-%dT%H:%M:%SZ")
        url = f"https://github.com/{REPO}/pull/7#issuecomment-55"
        verdict = {"user": {"id": 41898282}, "created_at": ago(5), "updated_at": ago(5), "html_url": url,
                   "body": f"Factory review (v1) {HEAD}\n\nVerdict: must-fix\n\nMust-fix:\n- x\n\nNits:\n- none"}
        comments, posts, runs = [verdict], [], []
        def api(path, **_):
            return (comments if "/comments?" in path else [] if "/timeline?" in path or "/annotations?" in path
                    else PR | {"mergeable_state": "clean"})
        def post(path, token, body):
            posts.append(body)
            comments.append({"user": OWNER | {"id": 17}, "body": body, "created_at": ago(0), "updated_at": ago(0)})
            return comments[-1]
        def job(name, status, conclusion=None):
            return {"id": 5, "name": name, "app": {"id": 15368}, "head_sha": HEAD, "status": status, "conclusion": conclusion}
        self.worker.update(api=api, credential=post, queue=lambda *_: "clear", api_pages=lambda _: [{"check_runs": runs}])
        repair = lambda: self.worker["repair"](PR | {"mergeable_state": "clean"}, REPO, [], 17, "synthetic")
        runs[:] = [job("ci-core", "in_progress"), job("ci-ios-test", "queued")]
        repair()
        self.assertEqual(posts, [])  # Must-fix waits for this head's ci-core.
        runs[:] = [job("ci-core", "completed", "failure"), job("ci-ios-test", "queued")]
        for _ in range(2):
            repair()
        self.assertEqual(posts, [f"@copilot Fix the must-fix items in the factory review: {url} Also fix the failed "
                                 f"required checks on this head.\n\nFailed: ci-core.\n\n<!-- factory-review-fix:v1:{HEAD} -->"])
        # Owner 2026-12-18: green ci-core → the round goes now; the iOS shards (held by ci_paths) are not awaited.
        comments[:], posts[:] = [verdict], []
        runs[:] = [job("ci-core", "completed", "success"), job("ci-ios-test", "in_progress")]
        repair()
        self.assertEqual(posts, [f"@copilot Fix the must-fix items in the factory review: {url}\n\n"
                                 f"<!-- factory-review-fix:v1:{HEAD} -->"])
        runs[:] = [job("ci-core", "completed", "success"), job("ci-ios-test", "completed", "failure")]
        # No verdict yet: a red head waits for its pending critic, then nudges alone.
        asked = {"user": {"id": 41898282}, "body": f"<!-- factory-review-requested:v1:{HEAD} -->"}
        comments[:], posts[:] = [asked | {"created_at": ago(10), "updated_at": ago(10)}], []
        repair()
        self.assertEqual(posts, [])
        comments[:] = [asked | {"created_at": ago(31), "updated_at": ago(31)}]
        repair()
        self.assertEqual(len(posts), 1)
        self.assertIn("<!-- factory-watchdog:nudge:v1:", posts[0])
        # A verdict older than the hold goes alone rather than wait on starved CI.
        comments[:], posts[:] = [verdict | {"created_at": ago(46), "updated_at": ago(46)}], []
        runs[:] = [job("ci-core", "queued")]
        repair()
        self.assertEqual(posts, [f"@copilot Fix the must-fix items in the factory review: {url}\n\n"
                                 f"<!-- factory-review-fix:v1:{HEAD} -->"])

    def test_diagnosis_gets_one_linked_copilot_round_and_replaces_the_generic_nudge(self):
        from scripts.factory import diagnose
        url = f"https://github.com/{REPO}/pull/7#issuecomment-77"
        text = (f"Factory diagnosis (v1) {HEAD}\n\nRoot cause:\n\n- `cannot find 'commit' in scope`: "
                "App/QuickLogStore+Commit.swift is not in CoreAppTests.\n\nFix:\n\n- project.yml:100: add "
                "`- App/QuickLogStore+Commit.swift`\n\nCheck:\n\n- ci-ios CoreAppTests build")
        found = {"user": {"id": 41898282}, "created_at": "t", "updated_at": "t", "html_url": url, "body": text}
        asked = {"user": {"id": 41898282}, "created_at": "t", "updated_at": "t", "body": diagnose.REQUEST.format(HEAD)}
        comments, posts = [asked], []
        def api(path, **_):
            return comments if "/comments?" in path else [] if "/timeline?" in path else PR | {"mergeable_state": "clean"}
        def post(path, token, body):
            posts.append(body)
            comments.append({"user": OWNER | {"id": 17}, "body": body, "created_at": "t", "updated_at": "t"})
            return comments[-1]
        red = [{"check_runs": [{"id": 5, "name": "ci-ios-test", "app": {"id": 15368}, "head_sha": HEAD,
                                "status": "completed", "conclusion": "failure"}]}]
        self.worker.update(api=api, credential=post, queue=lambda *_: "clear", api_pages=lambda _: red,
                           detail=lambda *_: "\n\nFailed: ci-ios-test.")
        self.worker["repair"](PR | {"mergeable_state": "clean"}, REPO, [], 17, "synthetic")
        self.assertEqual(posts, [])  # Diagnosed head waits; no generic red-CI nudge.
        comments.append(found)
        for _ in range(2):
            self.worker["repair"](PR | {"mergeable_state": "clean"}, REPO, [], 17, "synthetic")
        self.assertEqual(posts, [f"@copilot Apply the root cause and fix in the factory diagnosis: {url}\n\nWhere it says "
                                 "`unknown`, find the cause in the code and the failure artifact.\n\nFailed: ci-ios-test."
                                 f"\n\n<!-- factory-diagnose-fix:v1:{HEAD} -->"])
        self.assertTrue(diagnose.valid(text + "\n", HEAD))
        # Review of #712: GitHub refused a restarted PR's branch update; the same head's new diagnosis gets its own round.
        restart = asked | {"body": "Restarted.\n\n" + diagnose.RESTART.format(HEAD)}
        comments[:], before = [*comments, restart, asked, found], len(posts)
        for _ in range(2):
            self.worker["repair"](PR | {"mergeable_state": "clean"}, REPO, [], 17, "synthetic")
        self.assertEqual(posts[before:], posts[:1])
        # #679: a round for an older head doesn't spend this head's; this head's own does.
        older = {"user": OWNER | {"id": 17}, "created_at": "t", "updated_at": "t", "body": posts[0].replace(HEAD, "b" * 40)}
        labelled = found | {"body": text.replace("Fix:", "Fix (all in `project.yml`):")}  # #631
        self.assertEqual(self.worker["diagnosis_fix"]([labelled], REPO, 7, HEAD, 17), posts[0])
        self.assertEqual(self.worker["diagnosis_fix"]([older, found], REPO, 7, HEAD, 17), posts[0])
        self.assertIsNone(self.worker["diagnosis_fix"]([older, found, older | {"body": posts[0]}], REPO, 7, HEAD, 17))
        for forged in ({"user": {"id": 5}}, {"updated_at": "later"},
                       {"body": text.replace("Fix:", "Notes:")}, {"body": text.replace(HEAD, "b" * 40)}):
            self.assertIsNone(self.worker["diagnosis_fix"]([found | forged], REPO, 7, HEAD, 17), forged)

    def test_starved_merge_group_is_never_a_copilot_failure(self):
        # #249, #252: merge groups starved twice ("not acquired by Runner"); Copilot cannot fix runners.
        group = "c" * 40
        event = {"__typename": "RemovedFromMergeQueueEvent", "reason": "FAILED_CHECKS",
                 "actor": {"login": "github-merge-queue", "databaseId": 1},
                 "beforeCommit": {"oid": group, "parents": {"nodes": [{"oid": BASE}, {"oid": HEAD}]}}}
        removed = {"data": {"repository": {"pullRequest": {"headRefOid": HEAD, "mergeQueueEntry": None,
                   "autoMergeRequest": None, "timelineItems": {"nodes": [event]}}}}}
        def check(name, conclusion):
            return {"name": name, "conclusion": conclusion, "app": {"id": 15368}}
        paths = []
        gate = check("ci-ios", "failure")  # Mirrors a starved or failed shard.
        for runs, state in (([check("ci-core", "success"), check("ci-ios-test", "cancelled"), gate], "wait"),
                            ([check("ci-core", "success"), check("ci-ios-test", "failure"), gate], "failed"),
                            ([check("ci-core", "success"), check("ci-ios-screens", "failure"), gate], "failed"),
                            ([check("ci-core", "success"), check("ci-ios-test", "cancelled") | {"app": {"id": 9}}, gate],
                             "failed")):
            self.worker.update(run=lambda *_: json.dumps(removed),
                               api_pages=lambda path, runs=runs: paths.append(path) or [{"check_runs": runs}])
            self.assertEqual(self.worker["queue"](REPO, 7, HEAD), state)
        self.assertTrue(all(f"/commits/{group}/check-runs" in path for path in paths))
        # #472 (coordinator 2026-12-23): admission judges a fresh removal first and may re-queue CI infra once.
        failed = [check("ci-core", "success"), check("ci-ios-test", "failure"), gate]
        marker = {"user": {"id": 41898282}, "body": f"Re-queued.\n\n<!-- factory-requeue-infra:v1:{HEAD}:2026-01-01T10:00:00Z -->"}
        recent = (datetime.now(timezone.utc) - timedelta(minutes=3)).strftime("%Y-%m-%dT%H:%M:%SZ")
        for when, notes, state in ((recent, [], "wait"), ("2026-01-01T10:00:00Z", [marker], "wait"),
                                   ("2026-01-01T10:00:00Z", [], "failed")):
            event["createdAt"] = when
            self.worker.update(run=lambda *_: json.dumps(removed), api=lambda *_, notes=notes, **__: notes,
                               api_pages=lambda path: [{"check_runs": failed}])
            self.assertEqual(self.worker["queue"](REPO, 7, HEAD), state, when)

    def test_only_red_required_ci_queue_failure_or_conflict_authorizes_nudge(self):
        problem = self.worker["problem"]
        clean = PR | {"mergeable_state": "clean"}
        core = {"id": 1, "name": "ci-core", "head_sha": HEAD, "app": {"id": 15368}, "status": "completed", "conclusion": "failure"}
        self.assertEqual(problem(clean, [core], "clear"), self.worker["CHECKS"])
        self.assertEqual(problem(PR, [core], "clear"), self.worker["CONFLICT"])
        self.assertEqual(problem(PR, [], "failed"), self.worker["CONFLICT"])
        self.assertEqual(problem(clean, [], "failed"), self.worker["QUEUE"])
        # #598: a real optional ci-ios-timer red gets the round too; unacquired (cancelled, #588) never does.
        timer = core | {"name": "ci-ios-timer"}
        self.assertEqual(problem(clean, [timer], "clear"), self.worker["CHECKS"])
        for runs, state in (([core | {"conclusion": "success"}], "clear"), ([core | {"app": {"id": 99}}], "clear"),
                            ([core | {"head_sha": BASE}], "clear"), ([core], "wait"),
                            ([timer | {"conclusion": "cancelled"}], "clear")):
            self.assertIsNone(problem(clean, runs, state))
        notes = [{"annotation_level": "failure", "path": "QATour/FeedTimerTour.swift", "start_line": 91,
                  "message": "XCTAssertTrue failed - Expected suspension after Home."}]
        url = {"details_url": f"https://github.com/{REPO}/actions/runs/77/job/5"}
        self.worker.update(api_pages=lambda _: [{"check_runs": [timer | url]}], api=lambda *_, **__: notes)
        self.assertEqual(self.worker["detail"](REPO, HEAD, set()), "\n\nFailed: ci-ios-timer.\n- ci-ios-timer "
                         "QATour/FeedTimerTour.swift:91: XCTAssertTrue failed - Expected suspension after Home.")


class StopTests(unittest.TestCase):
    """#213 sat red 8 h: the red-round PR comment got 403, so `checked` stayed empty and repair never ran."""
    RED = {"event": "pull_request", "path": ".github/workflows/ci.yml", "head_branch": "copilot/x", "id": 5,
           "head_repository": REPOSITORY, "head_sha": HEAD, "run_attempt": 1, "status": "completed", "created_at": RECENT,
           "conclusion": "failure", "pull_requests": [{"number": 7, "base": {"repo": {"id": 1}, "ref": "main"}}]}
    # The required ci-ios gate (ubuntu) fails whenever a shard does, starved or not (coordinator 2026-12-16).
    GATE = {"name": "ci-ios", "conclusion": "failure", "runner_name": "r3", "steps": [{}]}
    FAILED = [{"name": "ci-core", "conclusion": "success", "runner_name": "r1", "steps": [{}]},
              {"id": 2, "name": "ci-ios-test", "conclusion": "failure", "runner_name": "r2",
               "steps": [{"name": "Build and test simulator", "conclusion": "failure"}]}, GATE]
    # #241: ci-ios "not acquired by Runner of type hosted": cancelled, no runner, no steps; run conclusion failure.
    STARVED = [{"name": "ci-core", "conclusion": "success", "runner_name": "r1", "steps": [{}]},
               {"name": "ci-ios-test", "conclusion": "cancelled", "runner_name": "", "steps": []},
               {"name": "testflight", "conclusion": "skipped", "runner_name": None, "steps": []}, GATE]

    notes = ()
    existing = ()
    status = ()
    events = ()
    infra_issues = ()
    infra_notes = ()
    unblockers = ()
    log = ""
    red_checks = ()

    def run_stop(self, post, runs=None, jobs=None, main=(), head=HEAD, labels=(), state="blocked", full=(), allowed=("lead",), **change):
        from scripts.factory import diagnose, repair
        pr = PR | {"labels": [{"name": label} for label in labels], "created_at": "2026-01-01T00:00:00Z", "user": {"id": 198982749, "login": "Copilot"},
                   "mergeable_state": state,
                   "head": {"sha": head, "ref": "copilot/x", "repo": REPOSITORY},
                   "base": {"sha": BASE, "ref": "main", "repo": REPOSITORY | {"id": 1}}} | change
        pr["head"] = pr.pop("branch", pr["head"])
        runs = runs or [self.RED]
        jobs = jobs or self.FAILED
        def api(path, paginate=False):
            if "/pulls?state=open" in path:
                return [pr]
            if "labels=factory%3Aparked" in path or "labels=factory%3Astalled" in path:
                return []
            if "labels=factory%3Aci-infra" in path:
                return list(self.infra_issues)
            if "labels=factory%3Aunblocker" in path:
                return list(self.unblockers)
            if "/actions/runs/88/jobs?" in path:
                return {"total_count": 1, "jobs": [{"id": 9, "name": "ci-ios-screens", "conclusion": "failure"}]}
            if "/issues/300/comments?" in path:
                return list(self.infra_notes)
            if "/actions/workflows/ci.yml/runs?" in path:
                return {"workflow_runs": list(full if "event=workflow_dispatch" in path else main)}
            if "/actions/runs?" in path:
                return {"workflow_runs": runs}
            if "/jobs?" in path:
                found = jobs.get(int(path.split("/actions/runs/")[1].split("/")[0]), []) if isinstance(jobs, dict) else jobs
                return {"total_count": len(found), "jobs": found}
            if "/check-runs/" in path and "/annotations" in path:
                if isinstance(self.notes, dict):  # Per check run id.
                    return list(self.notes.get(int(path.split("/check-runs/")[1].split("/")[0]), ()))
                return list(self.notes)
            if "/actions/runs/5/attempts/" in path:
                return self.RED | {"run_attempt": int(path.rsplit("/", 1)[1])}
            if "/issues/7/comments?" in path:
                return list(self.existing)
            if "/issues/7/events?" in path:
                return list(self.events) if "page=1&" in path else []
            if "/issues/84/comments?" in path:
                return list(self.status)
            if path.endswith("/pulls/7"):
                return pr
            raise AssertionError(path)
        with tempfile.TemporaryDirectory() as directory, \
                patch.dict(os.environ, GITHUB_REF="refs/heads/main", GITHUB_RUN_ATTEMPT="1", GITHUB_REPOSITORY=REPO,
                           GITHUB_EVENT_NAME="issue_comment", FACTORY_ALLOWED_AUTHORS=json.dumps(allowed), FACTORY_OWNER_LOGIN="lead",
                           CHECK_REPAIR_HEALTH="true", GITHUB_OUTPUT=str(Path(directory, "out"))), \
                patch.object(repair, "api", api), patch.object(repair, "write_json", post), \
                patch.object(repair, "read", lambda *args: self.log), \
                patch.object(diagnose, "failures", lambda _, sha: list(
                    self.red_checks(sha) if callable(self.red_checks) else self.red_checks)), \
                contextlib.redirect_stdout(io.StringIO()) as printed:
            repair.main("stop")
            out = Path(directory, "out")
            return (out.read_text() if out.exists() else ""), printed.getvalue().splitlines()

    def test_red_copilot_pr_records_round_and_feeds_repair(self):
        posts = []
        out, _ = self.run_stop(lambda path, method, body: posts.append((path, body["body"])))
        self.assertEqual(posts, [(f"repos/{REPO}/issues/7/comments", f"<!-- factory-ci-round:v1:7:{HEAD}:1 -->")])
        self.assertEqual(out, f'checked=[[7,"{HEAD}"]]\n')
        failed = Mock(side_effect=RuntimeError("HTTP 403"))
        out, printed = self.run_stop(failed)
        self.assertEqual((out, printed), ("", ["::warning::Skipping unverifiable #7 (RuntimeError)."]))
        stop = load_workflow(WORKFLOWS / "factory-controller.yml")["jobs"]["stop"]
        self.assertEqual(stop["permissions"]["pull-requests"], "write")
        self.assertEqual(stop["permissions"]["actions"], "write")

    def test_stop_hands_the_mac_builders_pull_requests_to_repair(self):
        app, head = {"id": 368122559, "type": "Bot", "login": "app"}, {"sha": HEAD, "ref": "mac-builder/70-900", "repo": REPOSITORY}
        for change, passed in (({}, True), ({"ref": "fix/privacy-revert-1"}, False), ({"repo": {"full_name": "someone/repo"}}, False)):
            with self.subTest(change=change):
                # `run_stop` takes `head` as a SHA: the rest of it comes from `branch`.
                out, _ = self.run_stop(lambda *_: None, allowed=("kivarsha",), user=app, branch=head | change)
                self.assertEqual(out, f'checked=[[7,"{HEAD}"]]\n' if passed else "")
        jobs = load_workflow(WORKFLOWS / "factory-controller.yml")["jobs"]
        self.assertEqual(jobs["repair"]["steps"][0]["env"]["CHECKED"], "${{ needs.stop.outputs.checked }}")
        self.assertEqual(jobs["stop"]["outputs"]["checked"], "${{ steps.stop.outputs.checked }}")
        self.assertEqual(jobs["repair"]["steps"][0]["env"]["CONFLICTS"], "${{ needs.stop.outputs.conflicts }}")
        self.assertEqual(jobs["stop"]["outputs"]["conflicts"], "${{ steps.stop.outputs.conflicts }}")
        # One start per pass: what `repair` started, `builder-restart` doesn't add to.
        self.assertEqual(jobs["repair"]["outputs"]["started"], "${{ steps.repair.outputs.started }}")
        self.assertIn("needs.repair.outputs.started != 'true'", jobs["builder-restart"]["if"])

    def test_a_conflict_in_app_source_goes_to_the_mac_builder(self):
        # 105 conflicts to 2026-12-26, all merged by Copilot: 24 of 48 rounds after one in app source were red, 11 of 37 with tests only.
        from scripts.factory import repair
        pull = PR | {"user": {"id": 368122559, "type": "Bot", "login": "app"}, "head": {"sha": HEAD, "ref": "mac-builder/70-900", "repo": REPOSITORY}}
        def for_mac(files, wrong=(), state="dirty", **change):
            request = lambda _, path: {"sha": BASE} if path == "commits/main" else {"mergeable_state": state}
            with patch.object(repair.mac_builder, "history"), patch.object(repair.mac_builder, "merge", return_value=("t", files, ["CONFLICT"], list(wrong))):
                return repair.for_mac(request, pull | change, REPO)
        for files, options, solver in ((["docs/PRODUCT.md", "App/TodayScreen.swift"], {}, True), (["Packages/Core/Sources/Core/Summary.swift"], {}, True),
                                       (["AppTests/A.swift", "QuickLogUITests/A.swift", "scripts/screenshot-sets/today.json"], {}, False),
                                       (["App/A.swift"], {"wrong": [".github/workflows/ci.yml"]}, False)):  # The builder refuses that merge.
            self.assertEqual(for_mac(files, **options), [7, HEAD, BASE, solver], files)
        for options in ({"state": "clean"}, {"head": pull["head"] | {"ref": "copilot/x"}}):
            self.assertIsNone(for_mac(["App/A.swift"], **options))

    def test_infra_red_reruns_once_then_one_issue_line_and_never_a_round_or_copilot(self):
        # Retro 2026-12-19: #428 spent 3 Copilot rounds on CI plumbing (simctl launch race, "Incompatible device",
        # 70-min timeout in a capture step). Copilot cannot fix a setup step or a lost runner.
        jobs = [{"id": 2, "name": "ci-ios-test", "conclusion": "failure", "runner_name": "r2", "steps": [
                     {"name": "Run actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1", "conclusion": "success"},
                     {"name": "Require Xcode 27.2", "conclusion": "failure"}]},
                {"id": 3, "name": "ci-ios-screens", "conclusion": "failure", "runner_name": "r3", "steps": [
                     {"name": "Build and test simulator", "conclusion": "failure"}]}, self.GATE]
        self.notes = [{"annotation_level": "failure", "message": "The runner has received a shutdown signal."}]
        posts = []
        def post(path, method, body):
            posts.append((path, body))
            return {"number": 300}
        out, _ = self.run_stop(post, jobs=jobs)
        self.assertEqual([p[0] for p in posts], [f"repos/{REPO}/actions/runs/5/rerun-failed-jobs",
                                                 f"repos/{REPO}/issues/7/comments"])
        held = f"<!-- factory-ci-held:v1:7:{HEAD}:1 -->"
        self.assertIn("CI infra (ci-ios-test `Require Xcode 27.2`, ci-ios-screens `Build and test simulator`)",
                      posts[1][1]["body"])
        self.assertTrue(posts[1][1]["body"].endswith(held))
        self.assertEqual(out, f'checked=[[7,"{HEAD}","infra"]]\n')
        self.existing = [{"user": {"id": 41898282}, "body": posts[1][1]["body"], "created_at": "t", "updated_at": "t"}]
        posts.clear()
        self.run_stop(post, jobs=jobs)
        self.assertEqual(posts, [])  # One re-run per head.
        # Still infra after its re-run: open the factory issue once, one line there, no round (#147 retired).
        second = self.RED | {"run_attempt": 2}
        out, _ = self.run_stop(post, runs=[second], jobs=jobs)
        self.assertEqual([p[0] for p in posts], [f"repos/{REPO}/issues", f"repos/{REPO}/issues/300/comments"])
        self.assertEqual(posts[0][1]["labels"], ["factory:ci-infra"])
        marker = f"<!-- factory-ci-infra:v1:7:{HEAD} -->"
        self.assertTrue(posts[1][1]["body"].endswith(marker))
        self.assertEqual(out, f'checked=[[7,"{HEAD}","infra"]]\n')
        self.infra_issues = [{"number": 300, "user": {"id": 41898282}}]
        self.infra_notes = self.status = [{"user": {"id": 41898282}, "body": f"x\n\n{marker}", "created_at": "t",
                                           "updated_at": "t"}]
        posts.clear()
        self.run_stop(post, runs=[second], jobs=jobs)
        self.assertEqual(posts, [])
        # A real test failure on the re-run is a round; the held attempt 1 never is.
        self.notes = []
        out, _ = self.run_stop(post, runs=[second], jobs=self.FAILED)
        self.assertEqual(posts, [(f"repos/{REPO}/issues/7/comments",
                                  {"body": f"<!-- factory-ci-round:v1:7:{HEAD}:2 -->"})])
        self.assertEqual(out, f'checked=[[7,"{HEAD}"]]\n')

    def test_main_failure_holds_without_rerun_or_round_until_its_fix_merges(self):
        # #552, #553 2026-12-22 (coordinator 2026-12-23): both stalled on `main`'s own failure; Copilot can't fix it.
        from scripts.factory import canary
        sha = "d" * 40
        idea = {"number": 640, "user": {"id": canary.APP_ID, "login": canary.APP_LOGIN, "type": "Bot"},
                "labels": [{"name": canary.UNBLOCKER}], "title": canary.red_title(sha, ["ci-ios-screens"]),
                "body": canary.red_body(sha, 88, ["ci-ios-screens"])}
        title = "QuickLogScreenshotTests.testSyntheticWidgets"
        def note(t, message="XCTAssertTrue failed"):
            return {"annotation_level": "failure", "title": t, "message": message}
        fast = {"annotation_level": "failure", "message": "Fast fail: ci-ios-test failed first; this shard stopped."}
        jobs = [{"id": 2, "name": "ci-ios-test", "conclusion": "failure", "runner_name": "r2",
                 "steps": [{"name": "Build and test simulator", "conclusion": "failure"}]},
                {"id": 3, "name": "ci-ios-screens", "conclusion": "failure", "runner_name": "r3",
                 "steps": [{"name": "Build and test simulator", "conclusion": "failure"}]}, self.GATE]
        self.unblockers = [idea]
        posts = []
        def post(path, method, body):
            posts.append((path, body["body"]))
        self.notes = {2: [note(title)], 3: [fast], 9: [note(title), note("Other.test")]}
        out, _ = self.run_stop(post, jobs=jobs)
        self.assertEqual(out, f'checked=[[7,"{HEAD}","shared"]]\n')
        marker = f"<!-- factory-ci-shared:v1:7:{HEAD}:640 -->"
        self.assertEqual([p[0] for p in posts], [f"repos/{REPO}/issues/7/comments"])  # No re-run, no round.
        self.assertTrue(posts[0][1].startswith("CI red with the same failure as `main` (fix idea #640)"))
        self.assertTrue(posts[0][1].endswith(marker))
        self.existing = [{"user": {"id": 41898282}, "body": posts[0][1], "created_at": "t", "updated_at": "t"}]
        posts.clear()
        self.run_stop(post, jobs=jobs)
        self.assertEqual(posts, [])  # One note per head.
        # Its own failure too, or an untitled one, or no open fix idea → a normal red round.
        for notes, ideas in (({2: [note(title), note("Mine.test")], 3: [fast], 9: [note(title)]}, [idea]),
                             ({2: [note(title), note("", f"Tests failed: {title}, Mine.test.")], 3: [fast], 9: [note(title)]}, [idea]),
                             ({2: [{"annotation_level": "failure", "message": "exit code 65"}], 3: [fast], 9: []}, [idea]),
                             ({2: [note(title)], 3: [fast], 9: [note(title)]}, [])):
            self.notes, self.unblockers, self.existing = notes, ideas, []
            posts.clear()
            out, _ = self.run_stop(post, jobs=jobs)
            self.assertEqual(out, f'checked=[[7,"{HEAD}"]]\n')
            self.assertEqual(posts, [(f"repos/{REPO}/issues/7/comments", f"<!-- factory-ci-round:v1:7:{HEAD}:1 -->")])

    def test_known_flake_reruns_once_instead_of_copilot_and_unknown_test_failure_is_a_round(self):
        # #414 line: TodayLayoutEvidence.swift:131 failed 7 first attempts (40 min) in 24 h.
        self.status = [{"user": {"id": 41898282}, "created_at": "t", "updated_at": "t", "body": (
            "First-attempt XCTest failures, 24 h: 71 in 118 ci-ios shard jobs, 515 test-min. Costliest: "
            "`TodayLayoutEvidence.swift:131` testSyntheticQuickLog ×7, 40 min.\n\n<!-- factory-flakes:v1:2026-12-19 -->")}]
        failed = ("/Users/runner/work/c/c/QuickLogUITests/TodayLayoutEvidence.swift:131: error: "
                  "-[QuickLogUITests.QuickLogScreenshotTests testSyntheticQuickLog] : timed out\n"
                  "Test Case '-[QuickLogUITests.QuickLogScreenshotTests testSyntheticQuickLog]' failed (60.0 seconds).\n")
        posts = []
        for log, expected in ((failed * 2, "flake"), (failed.replace(":131:", ":187:"), None)):
            self.log = log
            posts.clear()
            out, _ = self.run_stop(lambda path, method, body: posts.append((path, body)))
            if expected:
                self.assertEqual(posts[0], (f"repos/{REPO}/actions/runs/5/rerun-failed-jobs", {}))
                self.assertIn("CI flake (`TodayLayoutEvidence.swift:131`)", posts[1][1]["body"])
                self.assertEqual(out, f'checked=[[7,"{HEAD}","flake"]]\n')
            else:
                self.assertEqual(posts, [(f"repos/{REPO}/issues/7/comments",
                                          {"body": f"<!-- factory-ci-round:v1:7:{HEAD}:1 -->"})])
                self.assertEqual(out, f'checked=[[7,"{HEAD}"]]\n')

    def test_runner_starved_ci_reruns_every_5_min_without_a_limit_and_is_never_a_round(self):
        # #253: PR CI 49582008126 starved on attempts 1 and 2; one re-run per head left it red for hours.
        posts = []
        out, _ = self.run_stop(lambda path, method, body: posts.append((path, body)), jobs=self.STARVED)
        self.assertEqual(posts[0], (f"repos/{REPO}/actions/runs/5/rerun-failed-jobs", {}))
        self.assertEqual(posts[1][0], f"repos/{REPO}/issues/7/comments")  # PR note restarts the 4 h stall clock.
        self.assertIn("(retry 1)", posts[1][1]["body"])
        self.assertEqual(len(posts), 2)  # No #147 line (retired 2026-12-22).
        self.assertEqual(out, f'checked=[[7,"{HEAD}"]]\n')
        posts.clear()  # #651 03:50Z: conflicting, re-run, closed 13 min later. Repair still sees it for the conflict.
        out, _ = self.run_stop(lambda path, method, body: posts.append((path, body)), jobs=self.STARVED, state="dirty")
        self.assertEqual((posts, out), ([], f'checked=[[7,"{HEAD}"]]\n'))
        now = datetime.now(timezone.utc)
        # No limit on tries or time (coordinator 2026-12-25: #719 stopped 6 h after its run began, all else green). PR
        # notes on retries 1, 4, 7, … keep the 4 h stall clock fresh.
        for attempt, started, reruns, notes in ((2, now - timedelta(minutes=3), 0, 0), (2, now - timedelta(minutes=6), 1, 0),
                                                (3, now - timedelta(minutes=40), 1, 0), (4, now - timedelta(hours=2), 1, 1),
                                                (9, now - timedelta(minutes=6), 1, 0), (40, now - timedelta(minutes=6), 1, 1),
                                                (50, now - timedelta(minutes=6), 1, 0), (51, now - timedelta(minutes=6), 0, 0)):
            posts.clear()
            again = self.RED | {"run_attempt": attempt, "created_at": LONG_AGO, "run_started_at": started.strftime("%Y-%m-%dT%H:%M:%SZ")}
            self.run_stop(lambda path, method, body: posts.append((path, body)), runs=[again], jobs=self.STARVED)
            self.assertEqual(len([p for p in posts if p[0].endswith("/rerun-failed-jobs")]), reruns, attempt)
            self.assertEqual(len([p for p in posts if "/comments" in p[0]]), notes, attempt)
            self.assertFalse([p for p in posts if "factory-ci-round" in str(p)])
        # A job that got a runner and died there is not starved, however long the run has waited.
        died = [j | {"runner_name": "r"} if j["conclusion"] == "cancelled" else j for j in self.STARVED]
        self.assertNotEqual(died, self.STARVED)
        posts.clear()
        self.run_stop(lambda path, method, body: posts.append((path, body)), runs=[again], jobs=died)
        self.assertFalse([p for p in posts if p[0].endswith("/rerun-failed-jobs")])

    def test_a_run_without_a_job_is_never_a_round_and_a_green_head_never_stalls(self):
        # #909 2026-12-30: the builder's push of 4b8b54e8 left an empty red run (52763452961, 13:49:51Z), the App's reopen
        # started the real one (52763491871, 13:50:05Z): no Mac on attempts 1 to 3, green on the 4th at 15:20Z. A diagnosis
        # was asked at 13:50Z, 14:27Z and 15:11Z, and at 15:46Z the pull request stalled.
        from scripts.factory import diagnose
        def note(body):
            return {"user": {"id": 41898282}, "created_at": "2026-12-30T13:50:36Z", "updated_at": "2026-12-30T13:50:36Z", "body": body}
        first = self.RED | {"id": 3, "head_sha": "c" * 40, "run_started_at": "2026-12-30T12:53:24Z"}
        empty = self.RED | {"id": 4, "run_started_at": "2026-12-30T13:49:51Z"}
        real = self.RED | {"run_started_at": "2026-12-30T13:50:05Z"}
        green = real | {"run_attempt": 4, "run_started_at": "2026-12-30T14:42:58Z", "conclusion": "success"}
        asked = [note(f"<!-- factory-ci-round:v1:7:{'c' * 40}:1 -->"), *[note(diagnose.REQUEST.format(HEAD))] * 3]
        ROUND, STALL = f"<!-- factory-ci-round:v1:7:{HEAD}:", "stopped after two red CI rounds"
        def stop(*runs, jobs=self.STARVED, comments=asked):
            self.existing, posts = comments, []
            out, _ = self.run_stop(lambda path, method, body: posts.append(str(body)), runs=[*runs, first], jobs={3: self.FAILED, 4: [], 5: jobs})
            return json.loads(out.removeprefix("checked="))[0][2:], posts
        self.assertEqual(stop(real | {"status": "in_progress", "conclusion": None}, empty, comments=asked[:1]), (["running"], []))
        _, posts = stop(real, empty, comments=asked[:1])
        self.assertEqual((posts[0], len(posts)), ("{}", 2))  # Re-run and its note only.
        self.assertIn("CI never got a runner. Re-ran failed jobs (retry 1).", posts[1])
        self.assertEqual(stop(green, empty), ([], []))
        self.assertEqual(stop(empty), ([], []))
        # A real red run beside the empty one, or an older run that went red again after the green one, stops as before.
        for runs in ((real, empty), (self.RED | {"id": 6, "conclusion": "success", "run_started_at": "2026-12-30T13:50:00Z"}, real)):
            _, posts = stop(*runs, jobs=self.FAILED)
            self.assertIn(ROUND, posts[0])
            self.assertIn("factory:stalled", posts[1])
            self.assertIn(STALL, posts[2])
        # A test failed on the first try and passed on the second: nothing to stop.
        self.assertEqual(stop(green | {"run_attempt": 2}, jobs=self.FAILED), ([], []))

    def test_starved_optional_timer_alone_is_neither_a_rerun_nor_a_round(self):
        # Coordinator 2026-12-22: #580's ci-ios-timer never got an xcode-27 runner 3× (13:26-15:25Z) while the
        # required shards passed; each re-run took a Mac request from required shards.
        timer = {"name": "ci-ios-timer", "conclusion": "cancelled", "runner_name": "", "steps": []}
        green = [{"name": n, "conclusion": "success", "runner_name": "r", "steps": [{}]}
                 for n in ("ci-core", "ci-ios-test", "ci-ios-screens", "ci-ios")]
        posts = []
        out, _ = self.run_stop(lambda path, method, body: posts.append((path, body)), jobs=[*green, timer])
        self.assertEqual((posts, out), ([], f'checked=[[7,"{HEAD}"]]\n'))
        # A required shard starved beside it still re-runs.
        self.run_stop(lambda path, method, body: posts.append((path, body)), jobs=[*self.STARVED, timer])
        self.assertEqual(posts[0], (f"repos/{REPO}/actions/runs/5/rerun-failed-jobs", {}))

    def test_starved_full_suite_dispatch_reruns_its_unacquired_shard_like_a_push(self):
        # Coordinator 2026-12-23: full suite 51289394163 at 9df0b46e, screens green, ci-ios-test never got a runner;
        # nothing re-ran it and dispatch_full kept it as the baseline. Re-run it; never a fresh suite.
        full = self.RED | {"id": 9, "event": "workflow_dispatch", "head_branch": "main", "pull_requests": [],
                           "display_title": "CI full suite"}
        green = self.RED | {"conclusion": "success"}
        starved = [{"name": "ci-ios-screens", "conclusion": "success", "runner_name": "r", "steps": [{}]},
                   {"name": "ci-ios-test", "conclusion": "cancelled", "runner_name": "", "steps": []},
                   {"name": "ci-ios", "conclusion": "failure", "runner_name": "r", "steps": [{}]}]
        posts = []
        def stop(**kw):
            posts.clear()
            self.run_stop(lambda path, method, body: posts.append((path, body)), runs=[green], **kw)
            return posts
        self.assertEqual(stop(jobs=starved, full=[full])[0], (f"repos/{REPO}/actions/runs/9/rerun-failed-jobs", {}))
        self.assertIn(f"<!-- factory-ci-rerun:v1:main-full:{HEAD}:1 -->", posts[1][1]["body"])
        self.assertTrue(posts[1][1]["body"].startswith("Re-ran main full suite CI at"))
        recent = (datetime.now(timezone.utc) - timedelta(minutes=3)).strftime("%Y-%m-%dT%H:%M:%SZ")
        for change in ({"jobs": self.FAILED, "full": [full]},                                  # Real failure.
                       {"jobs": starved, "full": [full | {"status": "in_progress"}]},          # Still running.
                       {"jobs": starved, "full": [full | {"run_attempt": 2, "run_started_at": recent}]},  # Retried.
                       {"jobs": starved, "full": [full | {"display_title": "CI"}]}):          # Nightly, not full.
            with self.subTest(change=change):
                self.assertFalse([p for p in stop(**change) if "rerun" in p[0] or "/84/" in p[0]])
        # A newer full suite supersedes: only the newest is ever re-run.
        newer = full | {"id": 10, "status": "in_progress"}
        self.assertFalse([p for p in stop(jobs=starved, full=[newer, full]) if "rerun" in p[0]])
        old = full | {"run_attempt": 14, "created_at": LONG_AGO, "run_started_at": RECENT}  # No limit.
        self.assertEqual([p[0] for p in stop(jobs=starved, full=[old])], [f"repos/{REPO}/actions/runs/9/rerun-failed-jobs"])

    def test_parked_recovery_head_still_gets_its_starved_jobs_rerun(self):
        # Coordinator 2026-12-23: #605 parked at a546caa9; recovery push 6bcf8288's screens shard never got a
        # runner, parked PRs were never re-run, so it could never go green and unpark.
        parked = {"event": "labeled", "label": {"name": "factory:parked"}, "created_at": LONG_AGO, "actor": {"id": 41898282}}
        posts = []
        def stop(labels=("factory:parked",), jobs=None, events=(parked,), state="blocked"):
            posts.clear()
            self.events = events
            self.run_stop(lambda path, method, body: posts.append((path, body)), jobs=jobs or self.STARVED,
                          labels=labels, state=state)
            return posts
        self.assertEqual([p[0] for p in stop()], [f"repos/{REPO}/actions/runs/5/rerun-failed-jobs",
                                                  f"repos/{REPO}/issues/7/comments"])
        self.assertEqual(posts[1][1]["body"], "CI never got a runner. Re-ran failed jobs (retry 1).")
        later = parked | {"created_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}
        for change in ({"events": (later,)},                                    # Run predates the park.
                       {"events": (parked | {"actor": {"id": 17}},)},           # Hand park: green can't lift it (#598).
                       {"state": "dirty"},                                      # Conflicting: needs a new head anyway.
                       {"labels": ("factory:parked", "factory:halt")},          # Halted.
                       {"jobs": self.FAILED},                                   # Real failure: no round.
                       {"events": ()}):                                         # No park event found.
            with self.subTest(change=change):
                self.assertEqual(stop(**change), [])

    def test_starved_main_push_reruns_without_a_limit_and_never_a_real_failure(self):
        # Main runs 49552932325, 49555048635: macOS jobs never acquired a runner, testflight skipped.
        main = self.RED | {"id": 9, "event": "push", "head_branch": "main", "pull_requests": []}
        green = self.RED | {"conclusion": "success"}
        posts = []
        self.run_stop(lambda path, method, body: posts.append((path, body)), runs=[green], jobs=self.STARVED, main=[main])
        self.assertEqual(posts[0], (f"repos/{REPO}/actions/runs/9/rerun-failed-jobs", {}))
        self.assertEqual(posts[1][0], f"repos/{REPO}/issues/84/comments")  # Main has no item: the bot log.
        self.assertIn(f"<!-- factory-ci-rerun:v1:main:{HEAD}:1 -->", posts[1][1]["body"])
        recent = (datetime.now(timezone.utc) - timedelta(minutes=3)).strftime("%Y-%m-%dT%H:%M:%SZ")
        posts.clear()
        self.run_stop(lambda path, method, body: posts.append((path, body)), runs=[green], jobs=self.STARVED,
                      main=[main | {"run_attempt": 4, "run_started_at": "2026-01-01T00:00:00Z"}])
        self.assertIn(f"<!-- factory-ci-rerun:v1:main:{HEAD}:4 -->", posts[1][1]["body"])
        # A red qa-tour beside a starved testflight still re-runs: TestFlight must not wait for the next merge.
        release = [{"name": "ci-core", "conclusion": "success", "runner_name": "r1", "steps": [{}]},
                   {"name": "qa-tour", "conclusion": "failure", "runner_name": "r2", "steps": [{}]},
                   {"name": "testflight", "conclusion": "cancelled", "runner_name": "", "steps": []}]
        for later in (main | {"run_attempt": 2, "run_started_at": "2026-01-01T00:00:00Z"},
                      main | {"conclusion": "cancelled", "run_attempt": 2, "run_started_at": "2026-01-01T00:00:00Z"}):
            posts.clear()
            self.run_stop(lambda path, method, body: posts.append((path, body)), runs=[green], jobs=release, main=[later])
            self.assertEqual(posts[0], (f"repos/{REPO}/actions/runs/9/rerun-failed-jobs", {}))
        for later, jobs in ((main | {"run_attempt": 2, "run_started_at": recent}, self.STARVED),
                            (main, self.FAILED)):
            posts.clear()
            self.run_stop(lambda path, method, body: posts.append((path, body)), runs=[green], jobs=jobs, main=[later])
            self.assertFalse([p for p in posts if "rerun" in p[0] or "/84/" in p[0]])
        old = main | {"run_attempt": 14, "created_at": LONG_AGO, "run_started_at": RECENT}
        posts.clear()
        self.run_stop(lambda path, method, body: posts.append((path, body)), runs=[green], jobs=self.STARVED, main=[old])
        self.assertEqual([p[0] for p in posts], [f"repos/{REPO}/actions/runs/9/rerun-failed-jobs"])
        # GitHub refuses a 51st re-run: never asked for, and the full suite behind it still gets its own.
        suite = old | {"id": 10, "event": "workflow_dispatch", "display_title": "CI full suite"}
        posts.clear()
        self.run_stop(lambda path, method, body: posts.append((path, body)), runs=[green], jobs=self.STARVED,
                      main=[old | {"run_attempt": 51}], full=[suite])
        self.assertEqual([p[0] for p in posts], [f"repos/{REPO}/actions/runs/10/rerun-failed-jobs"])

    def test_starved_testflight_behind_quiet_pushes_reruns_until_a_later_upload_or_failure(self):
        # Coordinator 2026-12-24: run 51469384639 (aea92cb0, #605 + #602): testflight never got a runner. #642's
        # push 51471041038 went green with testflight skipped, and only the newest push was read.
        green = self.RED | {"conclusion": "success"}
        app = self.RED | {"id": 11, "event": "push", "head_branch": "main", "pull_requests": [], "head_sha": "c" * 40}
        script = app | {"id": 12, "conclusion": "success", "head_sha": "d" * 40}
        proof = {"name": "proof", "conclusion": "success", "runner_name": "r1", "steps": [{}]}
        flight = {"name": "testflight", "conclusion": "skipped", "runner_name": None, "steps": []}
        starved = [proof, flight | {"conclusion": "cancelled", "runner_name": ""}]
        uploaded = [proof, flight | {"conclusion": "success", "runner_name": "r2", "steps": [{}]}]
        archive = [proof, flight | {"conclusion": "failure", "runner_name": "r2", "steps": [{}]}]
        posts = []
        def stop(main, **jobs):
            posts.clear()
            jobs = {11: starved, 12: [proof, flight], 13: [proof, flight]} | {int(k[1:]): v for k, v in jobs.items()}
            self.run_stop(lambda path, method, body: posts.append((path, body)), runs=[green], jobs=jobs, main=main)
            return [p[0] for p in posts if "rerun" in p[0] or "/84/" in p[0]]
        self.assertEqual(stop([script, app]), [f"repos/{REPO}/actions/runs/11/rerun-failed-jobs",
                                               f"repos/{REPO}/issues/84/comments"])
        self.assertIn(f"<!-- factory-ci-rerun:v1:main:{'c' * 40}:1 -->", posts[1][1]["body"])
        newer = script | {"id": 13, "head_sha": "e" * 40}
        self.assertEqual(stop([newer, script, app])[0], f"repos/{REPO}/actions/runs/11/rerun-failed-jobs")
        for main, jobs in (([script, app], {"j12": uploaded}),                     # A later push uploaded.
                           ([newer, script, app], {"j12": uploaded}),
                           ([script, app], {"j11": archive}),                      # Real archive failure.
                           ([script | {"status": "in_progress", "conclusion": None}, app], {}),
                           ([script | {"conclusion": "failure"}, app], {})):       # Newer push really red.
            with self.subTest(main=[r["id"] for r in main], jobs=jobs):
                self.assertEqual(stop(main, **jobs), [])
        self.assertEqual(stop([script, app | {"created_at": LONG_AGO}])[0], f"repos/{REPO}/actions/runs/11/rerun-failed-jobs")

    def test_job_timeout_is_a_red_round_but_a_superseded_cancel_is_not(self):
        # #301 49700580230, #296 49707660584, #300 49713613093: ci-ios hit 30 min, conclusion cancelled, 12 steps.
        timeout = {"annotation_level": "failure", "message": "The job has exceeded the maximum execution time of 30m0s"}
        jobs = [{"id": 8, "name": "ci-core", "conclusion": "success", "runner_name": "r1", "steps": [{}]},
                {"id": 9, "name": "ci-ios-test", "conclusion": "cancelled", "runner_name": "r2", "steps": [{}] * 12},
                self.GATE | {"id": 10}]
        run = self.RED | {"conclusion": "cancelled", "run_started_at": "2026-12-16T03:52:52Z",
                          "updated_at": "2026-12-16T04:23:28Z"}
        for notes, minutes, rounds in (([timeout], "04:23:28", 1), ([{"annotation_level": "failure",
                                       "message": "The operation was canceled."}], "04:23:28", 0), ([timeout], "03:58:00", 0)):
            with self.subTest(notes=notes, minutes=minutes):
                self.notes, posts = notes, []
                self.run_stop(lambda path, method, body: posts.append(body["body"]),
                              runs=[run | {"updated_at": f"2026-12-16T{minutes}Z"}], jobs=jobs)
                self.assertEqual(sum("factory-ci-round:v1" in p for p in posts), rounds)

    def test_cap_after_passing_tests_is_infra_and_a_fast_failed_sibling_follows_the_first_failure(self):
        # #549 run 50961821102: screens passed its area tests (one retried), then a slow runner hit the 80-min cap in
        # the widget pass; counted a red round and parked the PR.
        self.notes = [{"annotation_level": "failure", "message": "The job has exceeded the maximum execution time of 1h20m0s"}]
        jobs = [{"id": 8, "name": "ci-core", "conclusion": "success", "runner_name": "r1", "steps": [{}]},
                {"id": 9, "name": "ci-ios-test", "conclusion": "success", "runner_name": "r2", "steps": [{}]},
                {"id": 10, "name": "ci-ios-screens", "conclusion": "cancelled", "runner_name": "r3",
                 "steps": [{"name": "Build and test simulator", "conclusion": "cancelled"}]}, self.GATE | {"id": 11}]
        run = self.RED | {"conclusion": "cancelled", "run_started_at": "2026-12-22T03:31:52Z",
                          "updated_at": "2026-12-22T04:59:56Z"}
        case = "Test Case '-[QuickLogUITests.QuickLogScreenshotTests {}]' {}"
        def log(*cases):
            return "\n".join(case.format(*c) for c in cases)
        retried = [("testSettingsLight", "started."), ("testSettingsLight", "failed (60.0 seconds)."),
                   ("testSettingsLight", "started."), ("testSettingsLight", "passed (50.0 seconds).")]
        cut = ("testSyntheticWidgets", "started.")
        for self.log, held in ((log(*retried, cut), True),
                               (log(*retried[:2], cut), False),  # Last attempt failed: Copilot's round.
                               ("", False)):  # Cap before any test (build): Copilot's round.
            with self.subTest(log=self.log[-60:], held=held):
                posts = []
                out, _ = self.run_stop(lambda path, method, body: posts.append((path, body)), runs=[run], jobs=jobs)
                self.assertEqual(f"repos/{REPO}/actions/runs/5/rerun-failed-jobs" in [p for p, _ in posts], held)
                self.assertEqual(any("factory-ci-round:v1" in str(b) for _, b in posts), not held)
                if held:
                    self.assertIn("CI infra (ci-ios-screens `Build and test simulator` cap after passing tests)",
                                  posts[1][1]["body"])
                    self.assertEqual(out, f'checked=[[7,"{HEAD}","infra"]]\n')
        # #552 run 50920640483: ci-ios-test lost its runner, screens fast-failed on it; a red round, then a stall.
        lost = {"annotation_level": "failure", "message": "The hosted runner lost communication with the server."}
        fast = {"annotation_level": "failure", "message": "Fast fail: ci-ios-test failed first; this shard stopped."}
        jobs = [{"id": 2, "name": "ci-ios-test", "conclusion": "failure", "runner_name": "r2",
                 "steps": [{"name": "Build and test simulator", "conclusion": None}]},
                {"id": 3, "name": "ci-ios-screens", "conclusion": "failure", "runner_name": "r3",
                 "steps": [{"name": "Build and test simulator", "conclusion": "failure"}]}, self.GATE]
        self.log = ""
        for self.notes, held in (({2: [lost], 3: [fast]}, True), ({3: [fast]}, False)):  # Sibling's real failure.
            with self.subTest(notes=self.notes):
                posts = []
                out, _ = self.run_stop(lambda path, method, body: posts.append((path, body)), jobs=jobs)
                self.assertEqual(f"repos/{REPO}/actions/runs/5/rerun-failed-jobs" in [p for p, _ in posts], held)
                if held:
                    self.assertIn("CI infra (ci-ios-test `lost runner`)", posts[1][1]["body"])

    def test_stop_tells_repair_when_the_heads_ci_run_is_still_open(self):
        posts = []
        done = self.RED | {"conclusion": "success"}
        for run, checked in ((self.RED | {"status": "in_progress", "conclusion": None}, [7, HEAD, "running"]), (done, [7, HEAD])):
            with self.subTest(status=run["status"]):
                out, _ = self.run_stop(lambda path, method, body: posts.append(path), runs=[run])
                self.assertEqual((out, posts), ("checked=" + json.dumps([checked], separators=(",", ":")) + "\n", []))

    def test_app_the_simulator_never_started_is_infra(self):
        # #679 at 8686a98e: both attempts of the first test after the widgets; not Copilot's.
        for message in ("Failed to get background assertion for target app with pid 23477: No failure details provided",
                        "Application 'com.kivarsha.changelog' does not have a process ID Visible: Changelog"):
            with self.subTest(message):
                posts, self.notes = [], [{"annotation_level": "failure", "message": message}]
                out, _ = self.run_stop(lambda path, method, body: posts.append((path, body)))
                self.assertEqual(out, f'checked=[[7,"{HEAD}","infra"]]\n')
                self.assertEqual(posts[0][0], f"repos/{REPO}/actions/runs/5/rerun-failed-jobs")
        # In a full list a real failure beside it makes the round Copilot's.
        posts, self.notes = [], [{"annotation_level": "failure", "title": t, "message": m} for t, m in (
            ("A.testA", message), ("A.testB", "XCTAssertTrue failed"))]
        for listed in (None, "Tests failed: A.testA, B.testCrash."):  # Named without an assertion: not known to be the host's.
            posts.clear()
            if listed:
                self.notes = [self.notes[0], {"annotation_level": "failure", "message": listed}]
            out, _ = self.run_stop(lambda path, method, body: posts.append((path, body)))
            self.assertEqual((out, len(posts)), (f'checked=[[7,"{HEAD}"]]\n', 1))
            self.assertIn("factory-ci-round:v1", posts[0][1]["body"])

    def test_restarted_pr_waits_for_its_updated_branch_then_starts_over(self):
        from scripts.factory import diagnose, guardrail_report
        now = datetime.now(timezone.utc)
        def bot(body, at=now.strftime("%Y-%m-%dT%H:%M:%SZ")):
            return {"user": {"id": 41898282}, "body": body, "created_at": at, "updated_at": at}
        spent = [bot(diagnose.REQUEST.format("c" * 40))] * 3 + [
            bot(f"{guardrail_report.STALL}\n#7 stopped after two red CI rounds. Please review the failed checks."),
            bot("Restarted.\n\n" + diagnose.RESTART.format(HEAD))]
        old, new = self.RED, self.RED | {"id": 9, "head_sha": "e" * 40}
        for head, runs, checked, asked in ((HEAD, [old], ["running"], False), ("e" * 40, [new, old], [], True)):
            with self.subTest(head=head[0]):
                self.existing, posts = spent, []
                out, _ = self.run_stop(lambda path, method, body: posts.append(str(body)), runs=runs, head=head)
                self.assertEqual(out, "checked=" + json.dumps([[7, head, *checked]], separators=(",", ":")) + "\n")
                self.assertEqual(diagnose.REQUEST.format(head) in " ".join(posts), asked)  # Diagnosed with the full list.
                self.assertNotIn("factory:stalled", str(posts))
        # Review of #712: GitHub refuses to update a branch that has all of `main`. After an hour the PR goes on as it is.
        hour_ago = (now - timedelta(minutes=61)).strftime("%Y-%m-%dT%H:%M:%SZ")
        older = self.RED | {"id": 4, "head_sha": "c" * 40}
        self.existing, posts = [*spent[:-1], bot(spent[-1]["body"], hour_ago)], []
        out, _ = self.run_stop(lambda path, method, body: posts.append(str(body)), runs=[old, older])
        self.assertEqual(out, f'checked=[[7,"{HEAD}"]]\n')
        self.assertIn(diagnose.REQUEST.format(HEAD), " ".join(posts))
        # An attempt held before the restart is still no red round.
        held = bot(f"CI infra\n\n<!-- factory-ci-held:v1:7:{HEAD}:1 -->", hour_ago)
        self.existing, posts = [held, *self.existing], []
        self.run_stop(lambda path, method, body: posts.append(str(body)), runs=[old])
        self.assertEqual(posts, [])
        self.existing = ()

    def test_second_red_round_requests_one_diagnosis_then_third_round_or_failure_stalls(self):
        # #291: Linux Copilot split QuickLogStore for SwiftLint, missed the explicit CoreAppTests list, stalled; ~8 hand
        # nudges on 12-15. Coordinator 2026-12-16: diagnose before stall.
        from scripts.factory import diagnose
        def bot(body, at="2026-01-01T06:00:00Z"):
            return {"user": {"id": 41898282, "login": "github-actions[bot]"}, "body": body, "created_at": at,
                    "updated_at": at, "html_url": f"https://github.com/{REPO}/pull/7#issuecomment-1"}
        rounds = [bot(f"<!-- factory-ci-round:v1:7:{sha}:1 -->") for sha in ("c" * 40, HEAD)]
        asked = bot(diagnose.REQUEST.format(HEAD))
        older = self.RED | {"id": 4, "head_sha": "c" * 40}
        posts = []
        self.run_stop(lambda path, method, body: posts.append((path, body)), runs=[self.RED, older])
        self.assertEqual([p for p, _ in posts][-2:], [f"repos/{REPO}/issues/7/comments",
                                                      f"repos/{REPO}/actions/workflows/factory-diagnose.lock.yml/dispatches"])
        self.assertEqual(posts[-2][1]["body"], diagnose.REQUEST.format(HEAD))
        self.assertEqual(json.loads(posts[-1][1]["inputs"]["aw_context"])["actor"], "lead")
        self.assertNotIn("factory:stalled", str(posts))
        fresh = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        for existing, stalls in (([*rounds, asked | {"created_at": fresh, "updated_at": fresh}], False),  # pending
                                 ([*rounds, asked, asked, asked], True),  # no verdict within 30 min, three times
                                 ([*rounds, asked, asked, asked, bot("x\n\n<!-- factory-diagnose-failed:v1:" + "d" * 40 + " -->")], True)):
            with self.subTest(existing=len(existing), stalls=stalls):
                self.existing, posts = existing, []
                self.run_stop(lambda path, method, body: posts.append((path, body)), runs=[self.RED, older])
                self.assertEqual((f"repos/{REPO}/issues/7/labels", {"labels": ["factory:stalled"]}) in posts, stalls)
                self.assertNotIn("factory-diagnose.lock.yml", str(posts))
        self.existing, posts = [*rounds, asked | {"created_at": fresh, "updated_at": fresh}], []
        third = self.RED | {"id": 6, "head_sha": "e" * 40}
        self.run_stop(lambda path, method, body: posts.append((path, body)), runs=[third, self.RED, older], head="e" * 40)
        self.assertIn(f"<!-- factory-ci-round:v1:7:{'e' * 40}:1 -->", str(posts))
        self.assertIn((f"repos/{REPO}/issues/7/labels", {"labels": ["factory:stalled"]}), posts)
        # #679: that diagnosis worked and another test is red now. It gets its own, also when the PR already stalled.
        told = bot(f"Factory diagnosis (v1) {HEAD}\n\nRoot cause:\n\n- x\n\nFix:\n\n- y\n\nCheck:\n\n- z\n")
        def red(test):
            return [({"id": 2, "name": "ci-ios-screens", "conclusion": "failure"}, [{"message": f"Fast fail: T.{test} failed"}])]
        notice = bot("<!-- factory-ci-stall:v1 -->\n#7 stopped after two red CI rounds. Please review the failed checks.")
        for test, asks in (("testB", True), ("testA", False)):
            self.existing, posts = [*rounds, asked, told, notice], []
            with self.subTest(test), patch.object(self, "red_checks", lambda sha: red("testA" if sha == HEAD else test)):
                self.run_stop(lambda path, method, body: posts.append((path, body)), runs=[third, self.RED, older], head="e" * 40)
                self.assertEqual(diagnose.REQUEST.format("e" * 40) in str(posts), asks)
                self.assertNotIn("factory:stalled", str(posts))
        self.existing = ()

    def test_attempt_started_before_a_repair_park_does_not_stall_it_again(self):
        # #602 bff07eea (coordinator 2026-12-24): run 51221720242 started 01:47Z; repair parked 03:10Z; diagnosis asked
        # 03:12Z; the run finished red 03:14Z; unparked 04:21Z and stalled 04:22Z. One failure, two stops.
        from scripts.factory import diagnose
        def bot(body, at):
            return {"user": {"id": 41898282, "login": "github-actions[bot]"}, "body": body, "created_at": at,
                    "updated_at": at, "html_url": f"https://github.com/{REPO}/pull/7#issuecomment-1"}
        park = bot(f"Parked: two repair requests did not fix this PR.\n\n<!-- factory-repair:parked:v1:{HEAD} -->",
                   "2026-12-23T03:10:07Z")
        asked = bot(diagnose.REQUEST.format(HEAD), "2026-12-23T03:12:28Z")
        rounds = [bot(f"<!-- factory-ci-round:v1:7:{'c' * 40}:1 -->", "2026-12-22T21:00:00Z")]
        red = self.RED | {"run_started_at": "2026-12-23T01:47:17Z"}
        older = self.RED | {"id": 4, "head_sha": "c" * 40, "run_started_at": "2026-12-22T20:00:00Z"}
        rounds += [bot(asked["body"], f"2026-12-22T{hour}:00:00Z") for hour in (22, 23)]  # Its retries are spent.
        def stalls(existing=(*rounds, park, asked), runs=(red, older)):
            self.existing, posts = list(existing), []
            self.run_stop(lambda path, method, body: posts.append((path, body)), runs=list(runs))
            return (f"repos/{REPO}/issues/7/labels", {"labels": ["factory:stalled"]}) in posts
        self.assertFalse(stalls())
        for case in ({"runs": (red | {"run_attempt": 2, "run_started_at": "2026-12-23T03:20:00Z"}, older)},  # New try.
                     {"existing": (*rounds, park | {"updated_at": "2026-12-23T03:11:00Z"}, asked)},  # Edited park.
                     {"existing": (*rounds, bot(park["body"].replace(HEAD, "d" * 40), park["created_at"]), asked)},
                     {"existing": (*rounds, bot(asked["body"], "2026-12-23T03:00:00Z"), park)},  # Asked first.
                     # Astra on #668: a second red run after the park, or an older green run read after it.
                     {"runs": (red | {"id": 6, "run_started_at": "2026-12-23T03:20:00Z"}, red, older)},
                     {"runs": (red | {"id": 6, "run_started_at": "2026-12-23T03:20:00Z"},
                               red | {"conclusion": "success"}, older)}):
            with self.subTest(case):
                self.assertTrue(stalls(**case))
        self.existing = ()

    def test_conflicting_red_head_gets_conflict_repair_before_diagnosis_or_stall(self):
        # #409 02ea1af: unparked 19:18:23 for conflict repair, stalled 19:18:42 on the stale red; no nudge went out.
        from scripts.factory import diagnose
        def bot(body):
            return {"user": {"id": 41898282, "login": "github-actions[bot]"}, "body": body,
                    "created_at": "2026-01-01T06:00:00Z", "updated_at": "2026-01-01T06:00:00Z"}
        rounds = [bot(f"<!-- factory-ci-round:v1:7:{sha}:1 -->") for sha in ("c" * 40, HEAD)]
        failed = [*rounds, *[bot(diagnose.REQUEST.format(HEAD)), bot(f"x\n\n<!-- factory-diagnose-failed:v1:{HEAD} -->")] * 2]
        nudge = bot(f"<!-- factory-watchdog:conflict:v1:{HEAD}:{BASE} -->")
        older = self.RED | {"id": 4, "head_sha": "c" * 40}
        for existing, state, acts in ((rounds, "dirty", False), (failed, "dirty", False),
                                      (failed + [nudge] * 3, "dirty", True), (failed, "blocked", True)):
            with self.subTest(comments=len(existing), state=state):
                self.existing, posts = existing, []
                self.run_stop(lambda path, method, body: posts.append(path), runs=[self.RED, older], state=state)
                acted = {f"repos/{REPO}/issues/7/labels", f"repos/{REPO}/actions/workflows/factory-diagnose.lock.yml/dispatches"}
                self.assertEqual(bool(acted & set(posts)), acts, posts)
        self.existing = ()

    def test_stall_from_before_diagnosis_gets_one_diagnosis_and_one_more_round(self):
        # #300: stalled 05:27Z, before #311; its stall notice kept it off the diagnose path (coordinator 2026-12-16).
        from scripts.factory import diagnose
        def bot(body, at):
            return {"user": {"id": 41898282, "login": "github-actions[bot]"}, "body": body, "created_at": at,
                    "updated_at": at, "html_url": f"https://github.com/{REPO}/pull/7#issuecomment-1"}
        old = "2026-01-01T05:27:00Z"
        stall = bot(f"{'<!-- factory-ci-stall:v1 -->'}\n#7 stopped after two red CI rounds. Please review the failed checks.", old)
        rounds = [bot(f"<!-- factory-ci-round:v1:7:{sha}:1 -->", old) for sha in ("b" * 40, "c" * 40)]
        posts = []
        self.existing = [*rounds, stall]
        self.run_stop(lambda path, method, body: posts.append((method, path, body)), labels=["factory:stalled"])
        self.assertEqual([(m, p.split(f"repos/{REPO}/")[1]) for m, p, _ in posts], [
            ("DELETE", "issues/7/labels/factory%3Astalled"), ("POST", "issues/7/comments"),
            ("POST", "actions/workflows/factory-diagnose.lock.yml/dispatches")])
        self.assertEqual(posts[1][2]["body"], diagnose.REQUEST.format(HEAD))
        fresh = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        asked = bot(diagnose.REQUEST.format(HEAD), fresh)
        head_round = bot(f"<!-- factory-ci-round:v1:7:{HEAD}:1 -->", fresh)
        self.existing, posts = [*rounds, stall, head_round, asked], []
        self.run_stop(lambda path, method, body: posts.append((method, path, body)))
        self.assertEqual(posts, [])  # The diagnosed head's own red round never counts as the extra round.
        older = self.RED | {"id": 3, "head_sha": "9" * 40}
        self.existing = [*rounds, stall, asked]  # Older heads' rounds get recorded after the request (#300 08:41Z).
        self.run_stop(lambda path, method, body: posts.append((method, path, body)), runs=[self.RED, older])
        self.assertNotIn("factory:stalled", str(posts))
        self.assertNotIn("factory-ci-stall", str(posts))
        self.existing, posts = [*rounds, stall, head_round, asked], []
        later = self.RED | {"id": 8, "head_sha": "e" * 40}
        self.run_stop(lambda path, method, body: posts.append((method, path, body)), runs=[later, self.RED], head="e" * 40)
        self.assertIn(("POST", f"repos/{REPO}/issues/7/labels", {"labels": ["factory:stalled"]}), posts)
        self.existing, posts = [*rounds, stall, head_round, asked, bot(stall["body"], fresh)], []
        self.run_stop(lambda path, method, body: posts.append((method, path, body)), runs=[later, self.RED], head="e" * 40)
        self.assertEqual(posts, [])  # A stall after the diagnosis is final.
        self.existing = ()

    def test_pr_stalled_by_a_failed_diagnosis_gets_its_retry(self):
        # #679: failed 08:49Z, stalled 08:50Z. #684: failed 12:03Z, stalled 12:05Z, then `main` moved and it conflicted;
        # conflict repair skips a stalled PR.
        from scripts.factory import diagnose, guardrail_report
        def bot(body, at):
            return {"user": {"id": 41898282, "login": "github-actions[bot]"}, "body": body, "created_at": at, "updated_at": at}
        rounds = [bot(f"<!-- factory-ci-round:v1:7:{sha}:1 -->", "2026-12-24T08:39:49Z") for sha in ("c" * 40, HEAD)]
        failed = [bot(diagnose.REQUEST.format(HEAD), "2026-12-24T08:39:51Z"),
                  bot(f"x\n\n<!-- factory-diagnose-failed:v1:{HEAD} -->", "2026-12-24T08:49:14Z")]
        stall = bot(f"{guardrail_report.STALL}\n#7 stopped after two red CI rounds. Please review the failed checks.",
                    "2026-12-24T08:50:56Z")
        drop = ("DELETE", f"repos/{REPO}/issues/7/labels/factory%3Astalled")
        ask = [("POST", f"repos/{REPO}/issues/7/comments"),
               ("POST", f"repos/{REPO}/actions/workflows/factory-diagnose.lock.yml/dispatches")]
        self.red_checks = [({"id": 5, "name": "ci-ios-test"}, [])]
        for existing, labels, state, want in (
                ([*rounds, *failed, stall], ["factory:stalled"], "blocked", [drop, *ask]),
                ([*rounds, *failed, stall], ["factory:stalled"], "dirty", [drop]),
                ([*rounds, *failed], [], "blocked", ask),  # Not stalled yet: asked again at once.
                ([*rounds, *failed, stall, *failed, stall], ["factory:stalled"], "blocked", [drop, *ask]),  # #631 01:54Z.
                ([*rounds, *[*failed, stall] * 3], ["factory:stalled"], "blocked", [])):  # Spent: final.
            for self.log in ("", "** TEST BUILD FAILED **\n"):  # A stalled compile failure recovers the same way.
                if self.log and not labels:
                    continue
                with self.subTest(labels=labels, state=state, comments=len(existing), log=self.log):
                    self.existing, posts = existing, []
                    self.run_stop(lambda path, method, body: posts.append((method, path)), labels=labels, state=state)
                    self.assertEqual(posts, want)

    def test_compile_failure_is_no_red_round(self):
        # #679 and #684: four of six red Mac runs were compile errors, which Linux Copilot can't see.
        posts = []
        build = "2026-12-24T07:00:40.1Z ** TEST BUILD FAILED **\n"
        fast = [{"message": "Fast fail: ci-ios-test failed first; this shard stopped."}]
        test, screens, core = ({"id": n, "name": name} for n, name in ((5, "ci-ios-test"), (6, "ci-ios-screens"), (7, "ci-core")))
        for checks, log, compiled in (([(test, [])], build, True), ([(test, []), (screens, fast)], build, True),
                                      ([(test, []), (core, [])], build, False), ([(screens, fast)], build, False),
                                      ([(test, [])], "** TEST BUILD SUCCEEDED **\n** TEST EXECUTE FAILED **\n", False), ([], build, False)):
            with self.subTest(checks=checks, log=log):
                self.red_checks, self.log, posts[:] = checks, log, []
                out, _ = self.run_stop(lambda path, method, body: posts.append(body["body"]))
                self.assertEqual(out, "checked=" + json.dumps([[7, HEAD] + ["compile"] * compiled], separators=(",", ":")) + "\n")
                self.assertEqual(posts, [] if compiled else [f"<!-- factory-ci-round:v1:7:{HEAD}:1 -->"])

    def test_two_red_rounds_label_stalled_not_needs_decision(self):
        from scripts.factory import diagnose
        failed = {"user": {"id": 41898282}, "created_at": "t", "updated_at": "t",
                  "body": "x\n\n<!-- factory-diagnose-failed:v1:" + "d" * 40 + " -->"}
        self.existing = [{"user": {"id": 41898282}, "created_at": "2026-12-16T06:00:00Z",
                          "updated_at": "2026-12-16T06:00:00Z", "body": diagnose.REQUEST.format("d" * 40)}, failed] * 3
        posts = []
        older = self.RED | {"id": 4, "head_sha": "c" * 40}
        self.run_stop(lambda path, method, body: posts.append((path, body)), runs=[self.RED, older])
        self.existing = ()
        self.assertIn((f"repos/{REPO}/issues/7/labels", {"labels": ["factory:stalled"]}), posts)
        self.assertNotIn("needs:decision", str(posts))
        # Owner is pinged only through #79 cards: the stall notice mentions nobody.
        [notice] = [body["body"] for path, body in posts if "factory-ci-stall" in str(body)]
        self.assertNotIn("@", notice)
        self.assertIn("stopped after two red CI rounds", posts[-1][1]["body"])
