from contextlib import redirect_stdout
from datetime import datetime, timedelta, timezone
from io import StringIO
import json
import unittest
from unittest.mock import patch

from scripts.factory import parking, watchdog


NOW = datetime(2026, 12, 11, 12, tzinfo=timezone.utc)


def ago(hours):
    return (NOW - timedelta(hours=hours)).isoformat()


class ParkingTests(unittest.TestCase):
    def test_daily_check_requires_live_completed_dependency(self):
        repo = "org/repo"
        issue = {"number": 4, "state": "open", "updated_at": ago(1), "user": {"login": "owner"},
                 "labels": [{"name": "factory:parked"}]}
        event = {"event": "labeled", "id": 33, "actor": {"id": watchdog.COPILOT_ID},
                 "created_at": ago(1), "label": issue["labels"][0]}
        notice = {"user": event["actor"], "created_at": ago(1), "updated_at": ago(1),
                  "body": "Parked: Waiting for storage.\nResume when: issue #7 is completed.\n"
                          "<!-- factory-parked:v1:33 -->"}
        completed = {"state": "closed", "state_reason": "completed", "number": 7,
                     "repository_url": "https://api.github.com/repos/org/repo"}
        halted = issue | {"labels": issue["labels"] + [{"name": "factory:halt"}]}
        for dependency, live, remove in (
            (completed, issue, True), (completed, halted, False),
            (completed | {"state_reason": "not_planned"}, issue, False),
            (completed | {"state": "open"}, issue, False),
            (completed | {"pull_request": {}}, issue, False),
            (completed | {"repository_url": "https://api.github.com/repos/org/elsewhere"}, issue, False),
        ):
            with self.subTest(dependency=dependency, live=live), \
                 patch.object(parking, "api", side_effect=[[notice], [event], dependency, live]) as api, \
                 patch.object(parking, "run") as run:
                parking.resume(repo, issue, {"owner"})
                self.assertEqual(api.call_args_list[2].args, ("repos/org/repo/issues/7",))
                if remove:
                    run.assert_called_once_with("api", "--method", "DELETE", "repos/org/repo/issues/4/labels/factory%3Aparked")
                else:
                    run.assert_not_called()

    def test_decision_condition_requires_one_current_trusted_notice(self):
        event = {"event": "labeled", "id": 33, "actor": {"id": watchdog.BOT_ID},
                 "created_at": ago(1), "label": {"name": "factory:parked"}}
        notice = {"user": event["actor"], "created_at": ago(1), "updated_at": ago(1),
                  "body": "Parked: Waiting for a decision.\nResume when: the owner answers plan comment 42.\n"
                          "<!-- factory-parked:v1:33 -->"}
        with patch.object(parking, "api", return_value=[event]):
            self.assertTrue(parking.decision_matches("org/repo", 4, [notice], 42))
            self.assertTrue(parking.decision_matches("org/repo", 4, [notice], 42, event_id=33))
            self.assertFalse(parking.decision_matches("org/repo", 4, [notice], 42, event_id=32))
            self.assertFalse(parking.decision_matches("org/repo", 4, [notice], 43))
            for notices in ([], [notice, notice], [notice | {"user": {"id": 123}}], [notice | {"user": None}],
                            [notice | {"created_at": ago(2), "updated_at": ago(2)}],
                            [notice | {"updated_at": ago(0)}],
                            [notice | {"body": notice["body"].replace(":33", ":32")}],
                            [notice | {"body": notice["body"].replace("comment 42", "comment 42 or 43")}]):
                with self.subTest(notices=notices):
                    self.assertFalse(parking.decision_matches("org/repo", 4, notices, 42))

    def test_repair_parked_pr_unparks_itself_once_green_and_clean(self):
        # #296, #291: parked 02:01Z/02:04Z, unparked by hand at 03:08Z. Coordinator 2026-12-16: no owner in the loop.
        repo, head = "org/repo", "a" * 40
        item = {"number": 9, "pull_request": {}, "labels": [{"name": "factory:parked"}]}
        event = {"event": "labeled", "id": 40, "actor": {"id": watchdog.BOT_ID}, "created_at": ago(2),
                 "label": {"name": "factory:parked"}}
        notice = {"user": {"id": watchdog.BOT_ID}, "created_at": ago(2), "updated_at": ago(2),
                  "body": f"Parked: two repair requests did not fix this PR.\n\n<!-- factory-repair:parked:v1:{'b' * 40} -->"}
        pr = {"state": "open", "draft": False, "base": {"ref": "main"}, "mergeable_state": "clean", "mergeable": True,
              "head": {"sha": head, "repo": {"full_name": repo}}, "labels": item["labels"]}
        owner = event | {"actor": {"id": 17}}
        nudges = [{"user": {"id": 17}, "created_at": ago(1), "updated_at": ago(1),
                   "body": f"@copilot x\n\n<!-- factory-watchdog:conflict:v1:{head}:{k * 40} -->"} for k in "cde"]
        same = notice | {"body": f"Parked: two repair requests did not fix this PR.\n\n<!-- factory-repair:parked:v1:{head} -->"}
        draft = pr | {"draft": True, "mergeable_state": "blocked"}
        for events, comments, live, unpark, green in (
            ([event], [notice], pr, True, False),  # "clean" alone suffices.
            ([event], [notice], draft, True, True),  # #296 11:35-11:44Z: green draft, REST not "clean" yet.
            ([event], [notice], draft | {"mergeable_state": "unstable"}, True, True),
            ([event], [notice], draft | {"mergeable": None}, False, True),  # Mergeability still computing.
            ([event], [notice], draft, False, False),  # Blocked by red or pending CI.
            ([event], [same], pr, False, False),  # #301: parked on this green head (merge group failed); wait for a push.
            ([event], [notice | {"body": notice["body"].replace(".\n\n", ". Owner review needed.\n\n")}], pr, True, False),
            ([event], [notice], pr | {"mergeable_state": "blocked"}, False, False),
            ([event], [notice], pr | {"mergeable_state": "dirty"}, True, False),  # #291: parked 03:16Z while only DIRTY.
            ([event], [notice, *nudges[:2]], pr | {"mergeable_state": "dirty"}, True, False),
            ([event], [notice, *nudges], pr | {"mergeable_state": "dirty"}, False, False),  # Conflict budget spent.
            ([event], [notice, *(c | {"body": c["body"].replace(head, "f" * 40)} for c in nudges)],
             pr | {"mergeable_state": "dirty"}, True, False),  # #328: spent on older heads; Copilot resolved those.
            ([event], [notice], pr | {"draft": True}, True, False),  # #296: Copilot PRs are drafts until admission.
            ([event], [notice], pr | {"labels": item["labels"] + [{"name": "factory:halt"}]}, False, False),
            ([event, owner | {"created_at": ago(1), "id": 41}], [notice], pr, False, False),  # Owner re-parked: stays.
            ([event], [notice | {"updated_at": ago(1)}], pr, False, False),
            ([event], [], pr, False, False),
            # A critic hold on a sensitive PR is final, green or not (owner 2026-12-24).
            ([event], [notice, notice | {"body": f"Held.\n\n<!-- factory-review-hold:v1:{head}:failed -->"}], pr, False, True),
        ):
            with self.subTest(events=len(events), live=live, notice=comments), \
                 patch.object(parking, "api", side_effect=[events, comments, live]), \
                 patch.object(parking.diagnose, "failures", return_value=[]), \
                 patch.object(parking.diagnose, "green", return_value=green), \
                 patch.object(parking, "run") as run, patch.object(parking, "write_json") as write:
                self.assertEqual(parking.resume_pr(repo, item), "unparked" if unpark else None)
                if unpark:
                    run.assert_called_once_with("api", "--method", "DELETE", "repos/org/repo/issues/9/labels/factory%3Aparked")
                    why = ("only conflicts with `main`; conflict repair applies" if live["mergeable_state"] == "dirty"
                           else "is green and clean")
                    self.assertEqual(write.call_args_list[0].args[2]["body"],
                                     f"Unparked: head {head} {why}.\n\n<!-- factory-repair:unparked:v1:{head} -->")
                    self.assertEqual(write.call_count, 1)  # PR note only (#147 retired 2026-12-22).
                else:
                    run.assert_not_called()
                    write.assert_not_called()
        self.assertIsNone(parking.resume_pr(repo, {"number": 3, "labels": item["labels"]}))  # Issue parks: parking.resume.

    def test_bot_holds_clear_at_the_first_green_head(self):
        # Coordinator 2026-12-18 (lead-time lever 2), replaying leadtime.csv hold histories: #366 stalled 15:53Z on
        # 55e6c4f, its next head bac9341 went green at 20:22Z (cleared by hand 18:51Z); #313 stalled 12-16 10:57Z,
        # first green head fd7d66b at 12-17 09:45Z (cleared by hand 19:37Z under an owner park).
        repo, bot, owner = "org/repo", watchdog.BOT_ID, 17

        def checks(core, ios, at):
            return json.dumps([{"check_runs": [
                {"app": {"id": parking.diagnose.CI_APP}, "name": name, "status": "completed" if done else "in_progress",
                 "conclusion": done, "completed_at": at if done else None}
                for name, done in (("ci-core", core), ("ci-ios", ios))]}])

        def label(name, at, actor=bot, event="labeled", id=1):
            return {"event": event, "id": id, "created_at": at, "actor": {"id": actor}, "label": {"name": name}}

        def note(body, at="2026-12-17T15:50:00Z", user=bot):
            return {"user": {"id": user}, "body": body, "created_at": at, "updated_at": at}

        def stalled(events, head, runs, extra=(), comments=None, cut=False):
            item = {"number": 366, "pull_request": {}, "labels": [{"name": "factory:stalled"}, *extra]}
            pr = {"state": "open", "base": {"ref": "main"}, "head": {"sha": head, "repo": {"full_name": repo}},
                  "labels": item["labels"]}
            if comments is None:  # The live head is one the factory judged red: only green clears it.
                comments = [note(f"<!-- factory-ci-round:v1:366:{head}:1 -->")]
            with patch.object(parking, "api", side_effect=[events, pr, comments]), \
                    patch.object(parking.diagnose, "read", return_value=runs), \
                    patch.object(parking.diagnose, "cut", return_value=cut), \
                    patch.object(parking, "run") as run, patch.object(parking, "write_json") as write:
                return parking.resume_stalled(repo, item), run.call_args_list, write.call_args_list

        stall = label("factory:stalled", "2026-12-17T15:53:17Z")
        bac = "bac9341" + "0" * 33
        self.assertIsNone(stalled([stall], "55e6c4f" + "0" * 33, checks("success", "failure", "2026-12-17T15:40:00Z"))[0])
        self.assertIsNone(stalled([stall], bac, checks("success", None, "2026-12-17T20:05:00Z"))[0])  # ci-ios running.
        result, runs, writes = stalled([stall], bac, checks("success", "success", "2026-12-17T20:22:00Z"))
        self.assertEqual(result, "unstalled")
        self.assertEqual(runs[0].args, ("api", "--method", "DELETE", "repos/org/repo/issues/366/labels/factory%3Astalled"))
        self.assertEqual([w.args[:2] for w in writes], [("repos/org/repo/issues/366/comments", "POST")])
        self.assertEqual(writes[0].args[2]["body"], "Unstalled: head bac9341 went green after the stall.")
        # Green before the stall is old news; owner stalls, owner parks and halts stay the owner's call.
        self.assertIsNone(stalled([stall], bac, checks("success", "success", "2026-12-17T15:50:00Z"))[0])
        self.assertIsNone(stalled([stall | {"actor": {"id": owner}}], bac, checks("success", "success", "2026-12-17T20:22:00Z"))[0])
        self.assertIsNone(stalled([stall], bac, checks("success", "success", "2026-12-17T20:22:00Z"),
                                  [{"name": "factory:halt"}])[0])
        old = label("factory:stalled", "2026-12-16T10:57:37Z")
        park = label("factory:parked", "2026-12-16T16:14:16Z", owner, id=2)
        green = checks("success", "success", "2026-12-17T09:45:18Z")
        self.assertIsNone(stalled([old, park], "fd7d66b" + "0" * 33, green)[0])
        unpark = park | {"event": "unlabeled", "created_at": "2026-12-16T19:37:09Z", "id": 3}
        self.assertIsNone(stalled([old, park, unpark], "3755bd2" + "0" * 33,
                                  checks("success", "failure", "2026-12-17T02:30:00Z"))[0])
        self.assertEqual(stalled([old, park, unpark], "fd7d66b" + "0" * 33, green)[0], "unstalled")

        # #602 2026-12-23: diagnosis failed on bff07ee, stall 04:22Z, Copilot pushed c70b7ff 04:23Z (CI queued).
        bff, c70 = "bff07ee" + "0" * 33, "c70b7ff" + "0" * 33
        history = [note(f"<!-- factory-ci-round:v1:366:{sha}:1 -->") for sha in ("aaa1111" + "0" * 33, bff)]
        history.append(note(f"<!-- factory-diagnose-requested:v1:{bff} -->"))
        queued = checks(None, None, None)
        self.assertIsNone(stalled([stall], bff, queued, comments=history)[0])  # Judged head: green only.
        result, runs, writes = stalled([stall], c70, queued, comments=history)
        self.assertEqual(result, "unstalled")
        self.assertEqual(writes[0].args[2]["body"], "Unstalled: head c70b7ff is new since the stall.")
        forged = [note(f"<!-- factory-ci-round:v1:366:{bff}:1 -->", user=owner)]
        self.assertIsNone(stalled([stall], c70, queued, comments=forged)[0])  # Rounds count from the bot only.

        # #679 2026-12-25: stalled on its fourth failure, each round stopped at the first. One restart, with the full list.
        red = checks("success", "failure", "2026-12-17T15:40:00Z")
        result, runs, writes = stalled([stall], bff, red, comments=history, cut=True)
        self.assertEqual((result, len(runs), len(writes)), ("restarted", 1, 1))
        restart = writes[0].args[2]["body"]
        self.assertTrue(restart.endswith(parking.diagnose.RESTART.format(bff)))
        self.assertEqual(runs[0].args[-1], "repos/org/repo/issues/366/labels/factory%3Astalled")
        after = note(restart, "2026-12-17T16:00:00Z")
        result, runs, writes = stalled([stall], bff, red, comments=[*history, after], cut=True)  # Label write lost.
        self.assertEqual((result, len(runs), writes), ("restarted", 1, []))
        again = stall | {"created_at": "2026-12-17T18:00:00Z", "id": 9}
        self.assertIsNone(stalled([stall, again], bff, red, comments=[*history, after], cut=True)[0])  # A new stall stays.
        later = [*history, note(restart), note(f"<!-- factory-ci-round:v1:366:{c70}:1 -->")]
        self.assertIsNone(stalled([stall], c70, red, comments=later, cut=True)[0])  # Once per PR.
        self.assertIsNone(stalled([stall | {"actor": {"id": owner}}], c70, queued, comments=history)[0])

        # #366's repair park at 19:53Z sat on bac9341 itself; its infra-red ci-core re-ran green at 20:22Z.
        item = {"number": 366, "pull_request": {}, "labels": [{"name": "factory:parked"}]}
        parked = label("factory:parked", "2026-12-17T19:53:51Z", id=40)
        notice = {"user": {"id": bot}, "created_at": "2026-12-17T19:53:51Z", "updated_at": "2026-12-17T19:53:51Z",
                  "body": f"Parked: two repair requests did not fix this PR.\n\n<!-- factory-repair:parked:v1:{bac} -->"}
        pr = {"state": "open", "draft": False, "base": {"ref": "main"}, "mergeable_state": "clean", "mergeable": True,
              "head": {"sha": bac, "repo": {"full_name": repo}}, "labels": item["labels"]}
        for at, result in (("2026-12-17T20:22:00Z", "unparked"), ("2026-12-17T19:40:00Z", None)):  # None: #301 loop.
            with self.subTest(green_at=at), patch.object(parking, "api", side_effect=[[parked], [notice], pr]), \
                    patch.object(parking.diagnose, "read", return_value=checks("success", "success", at)), \
                    patch.object(parking.diagnose, "failures", return_value=[]), \
                    patch.object(parking, "run"), patch.object(parking, "write_json"):
                self.assertEqual(parking.resume_pr(repo, item), result)

    def test_red_pre_311_park_gets_one_diagnosis_then_unparks_for_its_fix_round(self):
        # #296, #300, #301: parked before #311; the diagnose path never reached them (coordinator 2026-12-16).
        from scripts.factory import diagnose
        repo, head = "org/repo", "a" * 40
        item = {"number": 9, "pull_request": {}, "labels": [{"name": "factory:parked"}]}
        event = {"event": "labeled", "id": 40, "actor": {"id": watchdog.BOT_ID}, "created_at": ago(2),
                 "label": {"name": "factory:parked"}}
        bot = {"user": {"id": watchdog.BOT_ID}, "created_at": ago(2), "updated_at": ago(2),
               "html_url": "https://github.com/org/repo/pull/9#issuecomment-5"}
        notice = bot | {"body": "Parked: two repair requests did not fix this PR. Owner review needed.\n\n"
                                f"<!-- factory-repair:parked:v1:{head} -->"}
        asked = bot | {"body": diagnose.REQUEST.format(head), "created_at": ago(1), "updated_at": ago(1)}
        now = datetime.now(timezone.utc).isoformat()
        pending = asked | {"created_at": now, "updated_at": now}
        ready = bot | {"body": f"Factory diagnosis (v1) {head}\n\nRoot cause:\n\n- x\n\nFix:\n\n- App/A.swift:1: y\n\n"
                               "Check:\n\n- z\n"}
        fixed = {"user": {"id": 17}, "created_at": ago(1), "updated_at": ago(1),
                 "body": f"@copilot go\n\n<!-- factory-diagnose-fix:v1:{head} -->"}
        pr = {"state": "open", "draft": True, "base": {"ref": "main"}, "mergeable_state": "blocked",
              "head": {"sha": head, "repo": {"full_name": repo}}, "labels": item["labels"]}  # Draft, like #296.
        for comments, red, result, unparked, writes in (
            ([notice], [("ci-ios", [])], "diagnosing", False, 2),  # Request marker + dispatch; stays parked.
            ([notice], [], None, False, 0),  # Not red (still running): wait.
            ([notice, pending], [("ci-ios", [])], None, False, 0),  # Asked: wait.
            ([notice, asked], [("ci-ios", [])], "diagnosing", False, 2),  # #684: failed on an older head, parked on a new one.
            ([notice, asked, asked, asked], [("ci-ios", [])], None, False, 0),  # Three in all.
            ([notice, asked, ready], [("ci-ios", [])], "unparked", True, 1),  # PR note.
            ([notice, asked, ready, fixed], [("ci-ios", [])], None, False, 0),  # Its round is spent: final.
            # A round for an older head doesn't spend this head's (#679's second diagnosis).
            ([notice, asked, ready, fixed | {"body": fixed["body"].replace(head, "b" * 40)}], [("ci-ios", [])], "unparked", True, 1),
        ):
            with self.subTest(comments=len(comments), red=bool(red)), \
                 patch.object(parking, "api", side_effect=[[event], comments, pr]), \
                 patch.object(parking.diagnose, "failures", return_value=red), \
                 patch.object(parking, "run") as run, patch.object(parking, "write_json") as write, \
                 patch.dict("os.environ", FACTORY_OWNER_LOGIN="lead"):
                self.assertEqual(parking.resume_pr(repo, item), result)
                self.assertEqual(run.called, unparked)
                self.assertEqual(write.call_count, writes)
                if result == "diagnosing":
                    self.assertEqual(write.call_args_list[0].args[2]["body"], diagnose.REQUEST.format(head))
                    self.assertTrue(write.call_args_list[1].args[0].endswith("/factory-diagnose.lock.yml/dispatches"))
                if unparked:
                    self.assertIn("has a factory diagnosis; one fix round", write.call_args.args[2]["body"])


FORM = ("### Problem\nx\n### Desired outcome\nx\n### Acceptance criteria\nx\n### Sensitive areas\n"
        "- [ ] Data or privacy\n- [ ] Money or billing\n- [ ] Authentication or authorization\n")


class ShelvingTests(unittest.TestCase):
    """Owner 2026-12-22: shelved = closed not planned + `shelved`; the owner reopening it re-plans from scratch."""

    def setUp(self):
        bot, self.owner = {"id": watchdog.BOT_ID}, {"id": 5, "login": "Owner"}
        self.issue = {"number": 9, "state": "open", "title": "Synthetic idea", "body": FORM, "user": self.owner,
                      "assignees": [], "created_at": ago(400),
                      "labels": [{"name": n} for n in ("plan:posted", "factory:parked", "shelved", "factory:qa")]}

        def note(i, body, user=bot):
            return {"id": i, "user": user, "created_at": ago(300 - i), "updated_at": ago(300 - i), "body": body}
        self.comments = [
            note(1, "Factory plan (v1): Synthetic idea\n\nSteps.\n\n<!-- factory-decision:v3:1:abc -->"),
            note(2, "<!-- factory-input:v2:" + "a" * 64 + ":" + "b" * 64 + " -->"),
            note(3, "<!-- factory-plan-retry:v1:2:" + "a" * 64 + ":" + "b" * 64 + " -->"),
            note(4, "Parked: Waiting.\nResume when: issue #7 is completed.\n<!-- factory-parked:v1:33 -->"),
            note(5, "Shelved (owner): not planned now. Revive: reopen this issue.", user=self.owner),
        ]
        self.events = [{"event": "closed", "id": 60, "created_at": ago(2), "actor": self.owner},
                       {"event": "reopened", "id": 70, "created_at": ago(1), "actor": self.owner}]
        self.writes, self.stuck = [], False

    def api(self, path, paginate=False):
        if path == "repos/org/repo/issues/9/events?per_page=100":
            return self.events
        if path == "repos/org/repo/issues/9/comments?per_page=100":
            return [dict(c) for c in self.comments]
        if path == "repos/org/repo/issues/9/dependencies/blocked_by?per_page=100":
            return []
        if path == "repos/org/repo/actions/workflows/factory-planner.lock.yml/runs?per_page=100":
            return {"workflow_runs": []}
        raise AssertionError(path)

    def write(self, path, method, body):
        self.writes.append((method, path, body))
        if method == "PATCH":
            row = next(c for c in self.comments if path.endswith(f"/comments/{c['id']}"))
            row.update(body=body["body"], updated_at=ago(0))
        if path.endswith("/assignees") and not self.stuck:
            self.issue["assignees"] = [u for u in self.issue["assignees"] if u["login"] not in body["assignees"]]
        return json.dumps({"assignees": self.issue["assignees"]})

    def gh_run(self, *args, allowed=(0,)):
        self.assertEqual((args[:3], allowed), (("api", "--method", "DELETE"), (0, 1)))
        self.writes.append(("DELETE", args[3], None))
        name = args[3].rsplit("/", 1)[1].replace("%3A", ":")
        self.issue["labels"] = [x for x in self.issue["labels"] if x["name"] != name]
        return ""

    def revive(self, allowed=frozenset({"owner"})):
        with patch.object(parking, "api", self.api), patch.object(parking, "write_json", self.write), \
             patch.object(parking, "run", self.gh_run):
            parking.revive("org/repo", self.issue, allowed)

    def test_reopened_shelved_idea_retires_old_factory_comments_and_replans_from_scratch(self):
        from scripts.factory import planner_recovery
        self.assertFalse(planner_recovery.eligible(self.issue, frozenset({"Owner"})))  # Shelved: untouched.
        self.revive()
        self.assertEqual([p for m, p, _ in self.writes if m == "DELETE"],
                         [f"repos/org/repo/issues/9/labels/{x}" for x in ("factory%3Aparked", "plan%3Aposted", "shelved")])
        self.assertEqual({x["name"] for x in self.issue["labels"]}, {"factory:qa"})
        for c in self.comments[:4]:
            self.assertTrue(c["body"].startswith("Retired: this idea was shelved and reopened"))
            self.assertNotIn("Factory plan (v1)", c["body"])
            self.assertEqual(c["body"].count("<!-- factory-"), 1)  # Only the retired marker.
            self.assertTrue(c["body"].endswith(parking.RETIRED))
        self.assertEqual(self.comments[4]["body"], "Shelved (owner): not planned now. Revive: reopen this issue.")
        self.writes.clear()
        with patch.dict("os.environ", GITHUB_REPOSITORY="org/repo"):
            planner_recovery.reconcile("org/repo", self.issue, NOW, frozenset({"Owner"}), self.api, self.write)
        retry, dispatch = self.writes
        self.assertTrue(retry[2]["body"].startswith("<!-- factory-plan-retry:v1:1:"))  # Full budget again.
        self.assertEqual((dispatch[1], dispatch[2]["inputs"]["issue_number"], dispatch[2]["inputs"]["reason"]),
                         (f"repos/org/repo/{planner_recovery.WORKFLOW}/dispatches", "9", "missing_plan"))
        self.writes.clear()
        self.revive()  # Revived: nothing left to do.
        self.assertEqual(self.writes, [])

    def test_revived_idea_loses_the_factorys_assignees_so_it_is_planned(self):
        # #596 (2026-12-24): reopened 21:02Z still assigned to Copilot and the owner from 12-23, never planned.
        from scripts.factory import planner_recovery
        copilot, friend = {"id": watchdog.COPILOT_ID, "login": "Copilot"}, {"id": 8, "login": "friend"}
        def assigned(user, minutes):
            return {"event": "assigned", "id": 1, "created_at": ago(minutes), "actor": self.owner, "assignee": user}
        reopened = list(self.events)
        for events, stay in (([assigned(copilot, 200), assigned(self.owner, 200), assigned(friend, 200)], ["friend"]),
                             ([assigned(copilot, 200), assigned(self.owner, 90)], ["Owner"]),  # His own, later.
                             ([assigned(self.owner, 90)], ["Owner"])):
            with self.subTest(stay=stay), patch.dict("os.environ", FACTORY_OWNER_LOGIN="owner"):
                self.issue["labels"] = [{"name": "shelved"}]
                self.issue["assignees"] = [e["assignee"] for e in events]
                self.events = events + reopened
                self.revive()
                self.assertEqual([u["login"] for u in self.issue["assignees"]], stay)
        self.stuck, self.writes = True, []
        self.issue.update(labels=[{"name": "shelved"}], assignees=[copilot])
        self.events = [assigned(copilot, 200), *reopened]
        self.revive()
        [note] = [b["body"] for m, p, b in self.writes if m == "POST"]
        self.assertTrue(note.startswith("Planning waits: the factory couldn't unassign Copilot"))  # Never silent.
        self.stuck = False
        self.issue["assignees"] = []
        self.assertTrue(planner_recovery.eligible(self.issue, frozenset({"Owner"})))

    def test_only_an_allowlisted_reopen_of_an_open_shelved_idea_revives(self):
        self.events[-1]["actor"] = {"id": 6, "login": "someone"}
        with redirect_stdout(StringIO()) as out:
            self.revive()
        self.assertIn("left shelved", out.getvalue())
        self.events.pop()
        with redirect_stdout(StringIO()):
            self.revive()
        self.issue["state"] = "closed"
        self.revive()
        self.assertEqual(self.writes, [])
        self.assertIn("shelved", {x["name"] for x in self.issue["labels"]})
